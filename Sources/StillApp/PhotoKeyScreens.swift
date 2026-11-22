#if os(iOS)
import SwiftUI
import StillCore

// The photo key's screens (docs/PHOTO-KEY.md): pairing from 3 angles, testing, and unlocking. Every
// rule is in StillCore (PhotoKey.swift) and PhysicalUnlockCoordinator; a match only hands the key's
// token to `handle(url:)`, the same door the NFC tag and the QR use. Offered only where
// PhotoKeyAvailability says so.

enum PhotoKeyCopy {
    static func miss(_ miss: PhotoKeyMiss) -> String {
        switch miss {
        case .flat: return "that looks flat, like a screen or a print. it has to be the thing itself."
        case .depthUnreadable: return "the depth couldn't be read. step back a little, with more light, and try again."
        case .notTheSameThing: return "that doesn't look like your key. stand about where you paired it and try again."
        case .notEnoughFrames: return "the camera didn't keep up. hold still a moment and try again."
        case .noDepthSupport: return "this device can't sense depth, so it can't use a photo key."
        case .incomparable: return "this photo key can't be checked since an iOS update. use your other key or key recovery, then pair it again."
        case .invalidPolicy: return "this build can't check photo keys. use your other key or key recovery."
        }
    }

    static func refusal(_ refusal: PhotoKeyEnrolmentRefusal) -> String {
        switch refusal {
        case .flat: return "that looks flat. choose a thing with depth, like a plant or a lamp, not a picture or a wall."
        case .depthUnreadable: return "the depth couldn't be read. step back a little and try again."
        case .anglesTooAlike: return "those look too alike. take each one from a step to the side."
        case .notTheSameThing: return "those don't look like the same thing. keep it in the middle each time."
        case .needsMoreViews, .incomparable, .invalidPolicy: return "something changed while pairing. start again."
        case .noDepthSupport: return "this device can't sense depth, so it can't use a photo key."
        }
    }

    static let denied = "openbrick can't use the camera. allow it in settings › openbrick."
    static let unavailable = "this device's camera can't check a photo key. use your tag or QR."

    /// Why a try came back with no frames.
    static func noFrames(_ state: PhotoKeyCamera.State?) -> String {
        switch state {
        case .denied: return denied
        case .unavailable: return unavailable
        default: return "the camera didn't give a picture. try again."
        }
    }
    static let kept = "no photo is kept. openbrick keeps a few numbers about it, on this device only."
}

/// Pairing a photo key: the coordinator makes the key's token as for any key; this takes the 3
/// views, makes the template, and on a good test stores both and hands the token over.
@MainActor final class PhotoKeyPairingModel: ObservableObject {
    enum Purpose: Identifiable { case main, spare; var id: Self { self } }
    enum Step: Equatable { case views(taken: Int), test }

    @Published private(set) var active = false
    @Published private(set) var step: Step = .views(taken: 0)
    @Published private(set) var busy = false
    @Published var message: String?
    /// Numbers from the last try, shown in test builds only (PhotoKeyReadout).
    @Published private(set) var readout: String?
    let sensor: PhotoKeyCamera?
    private let policy = PhotoKeyPolicy.standard
    private var captures: [PhotoKeyCapture] = []
    private var template: PhotoKeyTemplate?
    private var token: String?
    private var verification: Task<Bool, Never>?

    /// No camera at all where the photo key isn't built (Release, Crossed): nothing to set up.
    init() { sensor = PhotoKeyAvailability.built ? PhotoKeyCamera() : nil }

    /// A drawn state for screenshots: no sensor.
    init(fixture step: Step) {
        sensor = nil
        active = true
        self.step = step
    }

    func begin(_ purpose: Purpose, key: PhysicalUnlockCoordinator) async {
        message = nil
        // The chooser only offers it where allowed; this holds even if something else calls begin.
        guard sensor != nil, PhotoKeyAvailability.offered(for: purpose) else { return }
        switch purpose {
        case .main: await key.beginPairing()
        case .spare: await key.beginSparePairing()
        }
        guard key.pairingPending, let url = key.pairingURL, let token = PhysicalUnlockURL.token(from: url) else { return }
        self.token = token
        captures = []
        template = nil
        step = .views(taken: 0)
        active = true
        sensor?.start()
    }

    func takeView(key: PhysicalUnlockCoordinator) async {
        guard let sensor, case let .views(taken) = step, !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        guard let frame = await sensor.capture(1).first else {
            guard key.pairingPending else { end(); return }
            message = cameraMessage
            return
        }
        guard key.pairingPending else { end(); return }
        readout = PhotoKeyFrameReading.readout([frame], templates: captures.isEmpty ? [] : [PhotoKeyTemplate(views: captures.map(\.feature))])
        // Each view is checked for depth as it's taken, so a flat one is caught at once.
        guard frame.depth == .solid else { message = PhotoKeyCopy.refusal(frame.depth == .flat ? .flat : .depthUnreadable); return }
        captures.append(PhotoKeyCapture(feature: frame.feature, depth: frame.depth))
        message = nil
        guard captures.count >= policy.enrolmentViews else { step = .views(taken: taken + 1); return }
        switch PhotoKeyEnrolment.template(from: captures, policy: policy, support: PhotoKeyCamera.support) {
        case let .success(made):
            template = made
            step = .test
            verification = Task { await key.verifyPairing() }
        case let .failure(refusal):
            captures = []
            step = .views(taken: 0)
            message = PhotoKeyCopy.refusal(refusal)
        }
    }

    /// Photographs it again. A match stores the photo key first, then hands its token to the
    /// coordinator, which checks the pairing's rules again and saves the key. If that's refused the
    /// stored photo key is removed, so nothing is left that the key set doesn't hold.
    func test(key: PhysicalUnlockCoordinator) async {
        guard let sensor, step == .test, let template, let token, !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        let frames = await sensor.capture(policy.framesPerAttempt)
        guard key.pairingPending else { end(); return }
        readout = PhotoKeyFrameReading.readout(frames, templates: [template])
        let result = PhotoKeyUnlock.match(frames, templates: [template], policy: policy, support: PhotoKeyCamera.support)
        guard result.index != nil else {
            if case let .miss(miss) = result.decision { message = frames.isEmpty ? cameraMessage : PhotoKeyCopy.miss(miss) }
            return
        }
        guard let account = PhotoKeyVault.add(PhotoKeyItem(token: token, template: template)) else {
            message = key.configured ? "openbrick couldn't save the photo key. your other key still works." : "openbrick couldn't save the photo key. try again."
            return
        }
        key.handle(url: PhysicalUnlockURL.makeURL(token: token), from: .photoKey)
        // Still pending means the coordinator stopped before finishing (the Keychain wasn't
        // available, say) and won't answer; say so rather than wait out the pairing's time limit.
        if key.pairingPending {
            // Nothing was committed, so the stored copy goes; the next try stores it again.
            PhotoKeyVault.remove(account)
            message = key.message ?? "openbrick couldn't finish pairing. try again."
            return
        }
        let verified = await verification?.value ?? false
        // Forget the stored photo key only when the key set reads cleanly and its token is in no
        // slot. If the keys were partly saved (a new main key saved, its spare not), the token may
        // be paired after all; PhotoKeyVault.paired tidies up later either way.
        if !verified, let isPaired = key.pairedTokenCheck(), !isPaired(token) { PhotoKeyVault.remove(account) }
        end()
    }

    func cancel(key: PhysicalUnlockCoordinator) {
        guard sensor != nil else { return }
        key.finishPairingDisplay()
        end()
    }

    /// The coordinator ended the pairing (its own timeout, or another screen cancelled it).
    func pairingEnded() {
        guard !busy else { return }
        end()
    }

    private func end() {
        // Not cancelled: cancelling it would make the coordinator cancel whatever it waits for next.
        // Every way a pairing ends resumes it anyway.
        verification = nil
        sensor?.stop()
        captures = []
        template = nil
        token = nil
        readout = nil
        active = false
        step = .views(taken: 0)
    }

    private var cameraMessage: String { PhotoKeyCopy.noFrames(sensor?.state) }
}

/// The camera, square on, with the step drawn over it.
struct PhotoKeyViewfinder: View {
    let camera: PhotoKeyCamera?
    let caption: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        PhotoKeyPreview(session: camera?.session)
            .frame(maxWidth: .infinity)
            .frame(height: typeSize.isAccessibilitySize ? 220 : 320)
            .overlay {
                // The simulator has no camera; screenshots draw a stand-in.
                if camera == nil {
                    Image(systemName: "camera.viewfinder").font(.system(.largeTitle, weight: .light)).foregroundStyle(StillDesign.Colour.faint)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(caption)
                    .font(StillDesign.Typeface.label)
                    .foregroundStyle(StillDesign.Colour.ink)
                    .padding(.horizontal, StillDesign.Space.unit)
                    .padding(.vertical, StillDesign.Space.unit / 2)
                    .background(StillDesign.Colour.paper)
                    .padding(StillDesign.Space.unit)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("camera")
            .accessibilityValue(caption)
    }
}

/// The body of the key screen while a photo key is being paired.
struct PhotoKeyPairingView: View {
    @ObservedObject var model: PhotoKeyPairingModel
    @ObservedObject var key: PhysicalUnlockCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            PhotoKeyViewfinder(camera: model.sensor, caption: caption)
                .padding(.top, StillDesign.Space.unit)
            Text(instruction).font(StillDesign.Typeface.statement).foregroundStyle(StillDesign.Colour.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let message = model.message {
                Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            EmptyView().stillAnnounces(model.message)
            Text(PhotoKeyCopy.kept).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                .fixedSize(horizontal: false, vertical: true)
            PhotoKeyReadout(text: model.readout)
        }
        .onChange(of: key.pairingPending) { _, pending in if !pending { model.pairingEnded() } }
    }

    private var caption: String {
        switch model.step {
        case let .views(taken): return "\(taken + 1) of 3"
        case .test: return "test"
        }
    }

    private var instruction: String {
        switch model.step {
        case .views(taken: 0): return "something that stays put. hold it in the middle, straight on."
        case .views(taken: 1): return "now a step to the left."
        case .views: return "now a step to the right."
        case .test: return "now walk away, come back, and photograph it again."
        }
    }
}

/// The pinned actions under the pairing body.
struct PhotoKeyPairingActions: View {
    @ObservedObject var model: PhotoKeyPairingModel
    @ObservedObject var key: PhysicalUnlockCoordinator

    var body: some View {
        switch model.step {
        case let .views(taken):
            Button("take photo \(taken + 1) of 3") { Task { await model.takeView(key: key) } }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(model.busy)
                .accessibilityIdentifier("photo-key.take")
        case .test:
            Button("test it") { Task { await model.test(key: key) } }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(model.busy)
                .accessibilityIdentifier("photo-key.test")
        }
        Button("cancel") { model.cancel(key: key) }.buttonStyle(StillLinkButtonStyle())
    }
}

/// Unlocking with a photo key, from the key prompt.
struct PhotoKeyUnlockSheet: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    var fixture = false
    @StateObject private var camera = PhotoKeyCamera()
    @State private var message: String?
    @State private var readout: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        StillSheetPage {
            PhotoKeyViewfinder(camera: fixture ? nil : camera, caption: busy ? "looking" : "your photo key")
            Text("photograph your key").stillDisplay()
            Text("the thing you paired, from about where you stood. move a little while it looks.")
                .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.attention).fixedSize(horizontal: false, vertical: true)
            }
            EmptyView().stillAnnounces(message)
            Text("Face ID can't stand in for it. point the camera at the thing itself.")
                .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
            PhotoKeyReadout(text: readout)
        } actions: {
            Button("check") { Task { await check() } }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(busy)
                .accessibilityIdentifier("photo-key.check")
            Button("cancel") { dismiss() }.buttonStyle(StillLinkButtonStyle())
        }
        .presentationDetents([.large])
        .onAppear { if !fixture { camera.start() } }
        .onDisappear { camera.stop() }
    }

    private func check() async {
        guard !fixture, !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        guard let items = PhotoKeyVault.paired(key.pairedTokenCheck()) else {
            message = "openbrick can't read its keys just now. try again, or use your tag or QR."
            return
        }
        guard !items.isEmpty else {
            message = "no photo key is paired with this device."
            return
        }
        let policy = PhotoKeyPolicy.standard
        let frames = await camera.capture(policy.framesPerAttempt)
        guard !frames.isEmpty else { message = PhotoKeyCopy.noFrames(camera.state); return }
        readout = PhotoKeyFrameReading.readout(frames, templates: items.map(\.template))
        let result = PhotoKeyUnlock.match(frames, templates: items.map(\.template), policy: policy, support: PhotoKeyCamera.support)
        if let index = result.index {
            key.handle(url: PhysicalUnlockURL.makeURL(token: items[index].token), from: .photoKey)
            dismiss()
        } else if case let .miss(miss) = result.decision {
            message = PhotoKeyCopy.miss(miss)
        }
    }
}

/// The numbers behind the last try, for the phone session (docs/PHOTO-KEY.md, "Device checks").
/// Test builds only; never in Release.
struct PhotoKeyReadout: View {
    let text: String?
    var body: some View {
        #if STILL_DEVELOPER_TOOLS
        if let text {
            Text(text).font(StillDesign.Typeface.readout).foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        #endif
    }
}

/// The key prompt's way in to the photo key, shown only when one is paired.
struct PhotoKeyUnlockButton: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    @State private var paired = false
    @State private var showing = false

    var body: some View {
        Group {
            // Not while a new tag or QR is being tested: a photo key can't be the new key.
            if paired && !key.pairingPending {
                Button { showing = true } label: { Label("photograph your key", systemImage: "camera") }
                    .buttonStyle(StillSecondaryButtonStyle())
                    .accessibilityIdentifier("photo-key.open")
            }
        }
        .onAppear {
            guard PhotoKeyAvailability.offered else { return }
            paired = !(PhotoKeyVault.paired(key.pairedTokenCheck()) ?? []).isEmpty
        }
        .sheet(isPresented: $showing) { PhotoKeyUnlockSheet(key: key) }
    }
}

extension View {
    /// Asks which kind of key to make, when the photo key is offered: a tag or QR, or a photo.
    func photoKeyKindChoice(_ purpose: Binding<PhotoKeyPairingModel.Purpose?>, tagOrQR: @escaping (PhotoKeyPairingModel.Purpose) -> Void,
                            photo: @escaping (PhotoKeyPairingModel.Purpose) -> Void) -> some View {
        confirmationDialog("which kind of key?", isPresented: Binding(get: { purpose.wrappedValue != nil }, set: { if !$0 { purpose.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: purpose.wrappedValue) { chosen in
            Button("a tag or a QR") { tagOrQR(chosen) }
            Button("a photo of a thing") { photo(chosen) }
            Button("cancel", role: .cancel) {}
        } message: { _ in
            Text("only as the spare for now: your tag or QR stays the main key. it's a thing in your home you photograph to unlock.")
        }
    }
}
#endif
