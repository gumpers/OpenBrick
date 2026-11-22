#if os(iOS)
import AVFoundation
import CoreVideo
import ImageIO
import SwiftUI
import UIKit
import StillCore

// The photo key's camera (docs/PHOTO-KEY.md). The live rear camera only, with its depth sensor
// (LiDAR, or the dual camera's disparity), never the photo library. Each frame is read in memory
// for its feature print and depth reading, then dropped: nothing is written to disk.

/// Whether this build offers the photo key. Off in Release and in Crossed until the device checks
/// in docs/PHOTO-KEY.md show screens and prints read flat on a real iPhone.
enum PhotoKeyAvailability {
    static var built: Bool {
        #if STILL_DEVELOPER_TOOLS && !STILL_APP_STORE_V1
        return true
        #else
        return false
        #endif
    }

    /// Built, and this phone has rear depth. Phones without depth aren't offered a photo key.
    static var offered: Bool { built && PhotoKeyCamera.support.sensesDepth }

    /// Whether a photo key may be made for this purpose. While the photo key exists only in test
    /// builds it can only be the spare: the same app installed as a Release or Crossed build
    /// shares the Keychain but offers no photo key, so a photo key as the only key would lock its
    /// owner out there (Crossed has no key recovery). The main tag or QR keeps working everywhere.
    static func offered(for purpose: PhotoKeyPairingModel.Purpose) -> Bool { offered && purpose == .spare }
}

/// One captured frame: the reading the photo key uses, and the session log's second matcher output.
struct PhotoKeyCapturedFrame: @unchecked Sendable {
    var reading: PhotoKeyFrameReading
    var second: [Float]?
}

final class PhotoKeyCamera: NSObject, ObservableObject, AVCaptureDataOutputSynchronizerDelegate, @unchecked Sendable {
    enum State: Equatable { case idle, running, denied, unavailable }

    @Published private(set) var state: State = .idle
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "openbrick.photo-key.capture")
    private let video = AVCaptureVideoDataOutput()
    private let depth = AVCaptureDepthDataOutput()
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private var configured = false
    /// Queue-only: whether the screen still wants the camera, and why it can't run (denied, unavailable).
    private var wantRunning = false
    private var failure: State?
    /// How to turn this capture's frames upright, read from the device when the capture starts.
    private var orientation: CGImagePropertyOrientation = .right
    // Touched only on `queue`.
    private var wanted = 0
    private var spacing: CFTimeInterval = 0
    private var lastTaken: CFTimeInterval = 0
    private var collected: [PhotoKeyCapturedFrame] = []
    private var continuation: CheckedContinuation<[PhotoKeyCapturedFrame], Never>?
    /// Debug only, for the session log (PhotoKeySessionScreen): a second matcher run on each captured
    /// frame, in memory, beside the feature print. Nil everywhere else. Set it before capturing.
    /// Never touch it from the camera's own queue: it syncs onto that queue.
    var secondMatcher: (@Sendable (CVPixelBuffer, CGImagePropertyOrientation) -> [Float]?)? {
        get { dispatchPrecondition(condition: .notOnQueue(queue)); return queue.sync { second } }
        set { dispatchPrecondition(condition: .notOnQueue(queue)); queue.sync { second = newValue } }
    }
    private var second: (@Sendable (CVPixelBuffer, CGImagePropertyOrientation) -> [Float]?)?
    private var captureToken: UInt64 = 0
    private let features = VisionPhotoKeyFeatures()
    private let check = PhotoKeyDepthCheck()

    /// The rear camera that reports depth, best first: LiDAR, then the dual cameras.
    static func depthDevice() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInLiDARDepthCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInTripleCamera],
                                         mediaType: .video, position: .back)
            .devices.first { device in device.formats.contains { !$0.supportedDepthDataFormats.isEmpty } }
    }

    /// Which kind of depth this phone has. Test builds offer the photo key with either, so both can
    /// be checked; a release needs both to pass the device checks (docs/PHOTO-KEY.md).
    static let support: PhotoKeyDepthSupport = {
        guard let device = depthDevice() else { return .none }
        return device.deviceType == .builtInLiDARDepthCamera ? .lidar : .dualCamera
    }()

    func start() {
        queue.async { self.wantRunning = true }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: queue.async { self.run() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted { self.queue.async { self.run() } } else { self.fail(.denied) }
            }
        default: fail(.denied)
        }
    }

    func stop() {
        queue.async {
            self.wantRunning = false
            if self.session.isRunning { self.session.stopRunning() }
            self.finish()
            self.publish(.idle)
        }
    }

    /// Collects `count` frames at least `spacing` seconds apart, or what arrived within `timeout`.
    func capture(_ count: Int, spacing: TimeInterval = 0.2, timeout: TimeInterval = 6) async -> [PhotoKeyFrameReading] {
        await captureFrames(count, spacing: spacing, timeout: timeout).map(\.reading)
    }

    /// The same, with the second matcher's output for each frame (nil when none is set or it failed).
    func captureFrames(_ count: Int, spacing: TimeInterval = 0.2, timeout: TimeInterval = 6) async -> [PhotoKeyCapturedFrame] {
        let upright = await MainActor.run { Self.upright(UIDevice.current.orientation) }
        return await withCheckedContinuation { continuation in
            queue.async {
                if let upright { self.orientation = upright }
                // Denied or unavailable: no frames will come, so say so now rather than after the timeout.
                guard self.failure == nil else { continuation.resume(returning: []); return }
                self.finish()
                self.captureToken &+= 1
                let token = self.captureToken
                self.collected = []
                self.wanted = count
                self.spacing = spacing
                self.lastTaken = 0
                self.continuation = continuation
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    if self.captureToken == token { self.finish() }
                }
            }
        }
    }

    private func finish() {
        guard let continuation else { return }
        self.captureToken &+= 1
        self.continuation = nil
        wanted = 0
        let frames = collected
        collected = []
        continuation.resume(returning: frames)
    }

    /// The back camera's sensor is landscape; this turns its frames upright for how the phone is
    /// held, so a thing paired in portrait still matches in landscape. nil (face up or down,
    /// unknown) keeps the last one.
    static func upright(_ device: UIDeviceOrientation) -> CGImagePropertyOrientation? {
        switch device {
        case .portrait: return .right
        case .portraitUpsideDown: return .left
        case .landscapeLeft: return .up
        case .landscapeRight: return .down
        default: return nil
        }
    }

    private func publish(_ state: State) { DispatchQueue.main.async { self.state = state } }

    /// Records a failure on the queue (so `capture` returns at once) and publishes it.
    private func fail(_ state: State) {
        queue.async { self.failure = state }
        publish(state)
    }

    private func run() {
        // Permission can arrive after the screen has gone; then nothing should start.
        guard wantRunning else { return }
        if !configured {
            guard configure() else {
                // Leave the session empty, so a later try starts clean rather than failing on a half-added input.
                session.beginConfiguration()
                session.inputs.forEach { session.removeInput($0) }
                session.outputs.forEach { session.removeOutput($0) }
                session.commitConfiguration()
                failure = .unavailable
                publish(.unavailable)
                return
            }
            configured = true
        }
        // Permission granted later in Settings: it runs now, so it's no longer refused.
        failure = nil
        if !session.isRunning { session.startRunning() }
        // Not running now (a call, another app on the camera) is passing, not "can't": a try that
        // gets no frames says to try again.
        publish(session.isRunning ? .running : .idle)
    }

    private func configure() -> Bool {
        guard let device = Self.depthDevice(), let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        video.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(video), session.canAddOutput(depth) else { return false }
        session.addOutput(video)
        session.addOutput(depth)
        // Raw depth: Apple's filtering smooths holes in a way that could make a flat picture look less flat or more.
        depth.isFilteringEnabled = false
        depth.alwaysDiscardsLateDepthData = true
        depth.connection(with: .depthData)?.isEnabled = true
        // A modest format that carries depth, 4:3 like the 48 x 36 depth grid if there is one, the
        // largest such; then its largest float depth format. Chosen by size, not by list order.
        let formats = device.formats.filter { format in
            !format.supportedDepthDataFormats.isEmpty && CMVideoFormatDescriptionGetDimensions(format.formatDescription).width <= 1920
        }
        func rank(_ format: AVCaptureDevice.Format) -> (Int, Int32) {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return (size.width * 3 == size.height * 4 ? 1 : 0, size.width)
        }
        guard let format = formats.max(by: { rank($0) < rank($1) }) else { return false }
        let depthFormats = format.supportedDepthDataFormats.filter {
            let type = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return type == kCVPixelFormatType_DepthFloat32 || type == kCVPixelFormatType_DisparityFloat32
        }
        guard let depthFormat = depthFormats.max(by: {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width
        }) else { return false }
        // PhotoKeyDepthMap.downsampled needs at least 3 x 3 sensor pixels per cell (144 x 108 for
        // the 48 x 36 grid); below that every frame would be holes, so say the camera can't do it.
        let size = CMVideoFormatDescriptionGetDimensions(depthFormat.formatDescription)
        guard min(size.width, size.height) >= 108, max(size.width, size.height) >= 144 else { return false }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeDepthDataFormat = depthFormat
            device.unlockForConfiguration()
        } catch { return false }
        let synchronizer = AVCaptureDataOutputSynchronizer(dataOutputs: [video, depth])
        synchronizer.setDelegate(self, queue: queue)
        self.synchronizer = synchronizer
        return true
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer, didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard wanted > 0, continuation != nil else { return }
        let now = CACurrentMediaTime()
        guard now - lastTaken >= spacing else { return }
        guard let frame = collection.synchronizedData(for: video) as? AVCaptureSynchronizedSampleBufferData, !frame.sampleBufferWasDropped,
              let pixels = CMSampleBufferGetImageBuffer(frame.sampleBuffer),
              let feature = try? features.feature(for: pixels, orientation: orientation) else { return }
        var reading = PhotoKeyDepthReading(verdict: .unreadable, validShare: 0, offSurface: 0)
        if let synced = collection.synchronizedData(for: depth) as? AVCaptureSynchronizedDepthData, !synced.depthDataWasDropped {
            reading = check.read(Self.map(synced.depthData))
        }
        lastTaken = now
        collected.append(PhotoKeyCapturedFrame(reading: PhotoKeyFrameReading(feature: feature, depth: reading.verdict, offSurface: reading.offSurface),
                                               second: second?(pixels, orientation)))
        if collected.count >= wanted { finish() }
    }

    /// The depth map brought down to 48 by 36 cells by `PhotoKeyDepthMap.downsampled`: each cell
    /// the median of its readings, or a hole across a depth step, never an average (an average of a
    /// screen's edge and the room behind it would read as relief). Sensor orientation is kept: the
    /// check looks at the middle of the frame, which a rotation doesn't move.
    static func map(_ data: AVDepthData, width: Int = 48, height: Int = 36) -> PhotoKeyDepthMap {
        let converted = data.depthDataType == kCVPixelFormatType_DepthFloat32 ? data : data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let buffer = converted.depthDataMap
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return PhotoKeyDepthMap(width: width, height: height, depths: [Float](repeating: .nan, count: width * height))
        }
        return PhotoKeyDepthMap.downsampled(fromWidth: w, height: h, to: width, by: height) { x, y in
            (base + y * stride).assumingMemoryBound(to: Float32.self)[x]
        }
    }
}

/// The camera's live picture. In a fixture (the simulator has no camera) it draws a plain stand-in.
struct PhotoKeyPreview: UIViewRepresentable {
    let session: AVCaptureSession?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = UIColor(StillDesign.Colour.pill)
        if let session {
            view.preview.session = session
            view.preview.videoGravity = .resizeAspectFill
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
#endif
