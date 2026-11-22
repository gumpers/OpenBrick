#if os(iOS) && STILL_DEVELOPER_TOOLS && !STILL_APP_STORE_V1
import SwiftUI
import StillCore

// The photo key's session log. Debug builds only. It runs today's
// matcher (Vision's feature print) and DINOv2-S on the subject crop side by side, on the device
// checks D2–D8, and writes scores only: distances, depth verdicts and off-surface shares, one JSON
// line per attempt. No image and no feature vector is written; the paired views' features stay in
// memory and go when the session ends or the app quits. It never touches a paired key.

@MainActor final class PhotoKeySessionModel: ObservableObject {
    struct PairedView { var vision: PhotoKeyFeature; var dino: [Float]? }

    let photoCamera = PhotoKeyCamera()
    @Published private(set) var views: [PhotoKeySessionViewSet: [PairedView]] = [:]
    @Published private(set) var attempts: [PhotoKeySessionCase: Int] = [:]
    @Published private(set) var last: PhotoKeySessionRecord?
    @Published private(set) var busy = false
    @Published var message: String?
    @Published var chosen: PhotoKeySessionCase = .realDay
    private(set) var logURL: URL?
    let dino: PhotoKeyDINOEmbedder?
    let dinoNote: String

    /// The side-loaded model: Documents/PhotoKeySession/DINOv2S.mlmodelc (scripts/photo-key-session-model.sh).
    static var folder: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("PhotoKeySession", isDirectory: true)
    }

    init() {
        let modelURL = Self.folder?.appendingPathComponent("DINOv2S.mlmodelc")
        if let modelURL, FileManager.default.fileExists(atPath: modelURL.path) {
            do {
                dino = try PhotoKeyDINOEmbedder(compiledModel: modelURL)
                dinoNote = "DINOv2-S loaded"
            } catch {
                dino = nil
                dinoNote = "DINOv2-S didn't load: \(error)"
            }
        } else {
            dino = nil
            dinoNote = "DINOv2-S isn't installed on this phone, so only today's matcher runs (runbook step 2)"
        }
        if let dino {
            photoCamera.secondMatcher = { buffer, orientation in try? dino.embed(buffer, orientation: orientation) }
        }
    }

    func taken(_ set: PhotoKeySessionViewSet) -> Int { views[set]?.count ?? 0 }
    /// Attempts wait until every pairing set is taken, so every logged attempt is scored against the
    /// same views (the header records how many).
    var paired: Bool { PhotoKeySessionViewSet.allCases.allSatisfy { taken($0) == $0.views } }
    var anyViews: Bool { !views.isEmpty }

    func takeView(_ set: PhotoKeySessionViewSet) async {
        guard !busy, taken(set) < set.views else { return }
        busy = true
        defer { busy = false }
        guard let frame = await photoCamera.captureFrames(1).first else { message = "the camera didn't give a frame. try again."; return }
        views[set, default: []].append(PairedView(vision: frame.reading.feature, dino: frame.second))
        message = nil
    }

    func logAttempt() async {
        guard !busy, paired else { return }
        busy = true
        defer { busy = false }
        let frames = await photoCamera.captureFrames(PhotoKeyPolicy.standard.framesPerAttempt)
        guard frames.count == PhotoKeyPolicy.standard.framesPerAttempt else { message = "the camera gave \(frames.count) frames. try again."; return }
        var scored: [PhotoKeySessionFrame] = []
        for frame in frames {
            var vision: [String: Float?] = [:], dinoScores: [String: Float?] = [:]
            for pairing in PhotoKeySessionPairing.allCases {
                let pool = pairing.sets.flatMap { views[$0] ?? [] }
                vision[pairing.rawValue] = PhotoKeySession.nearest(frame.reading.feature, among: pool.map(\.vision)) { $0.distance(to: $1) }
                if let second = frame.second {
                    dinoScores[pairing.rawValue] = PhotoKeySession.nearest(second, among: pool.compactMap(\.dino), distance: PhotoKeySession.cosineDistance)
                } else {
                    dinoScores[pairing.rawValue] = .some(nil)
                }
            }
            scored.append(PhotoKeySessionFrame(vision: vision, dino: dinoScores, depth: frame.reading.depth, offSurface: frame.reading.offSurface))
        }
        let number = attempts[chosen, default: 0] + 1
        let record = PhotoKeySessionRecord(at: Date(), case: chosen, attempt: number, frames: scored, thresholds: .standard)
        do {
            try append(record)
            attempts[chosen] = number
            last = record
            message = nil
        } catch {
            message = "the log couldn't be written: \(error.localizedDescription)"
        }
    }

    /// Appends one line, starting the file with its header the first time. Scores only.
    private func append(_ record: PhotoKeySessionRecord) throws {
        guard let folder = Self.folder else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if logURL == nil {
            let started = Date()
            let name = "session-" + ISO8601DateFormatter().string(from: started).replacingOccurrences(of: ":", with: "") + ".jsonl"
            let url = folder.appendingPathComponent(name)
            let header = PhotoKeySession.Header(started: started, depth: PhotoKeyCamera.support,
                                                visionRevision: views[.day]?.first?.vision.revision, dinoModel: dino?.modelName,
                                                thresholds: .standard, pairingViews: Dictionary(uniqueKeysWithValues: PhotoKeySessionViewSet.allCases.map { ($0.rawValue, taken($0)) }))
            try Data(PhotoKeySession.line(header).utf8).write(to: url, options: [.atomic, .completeFileProtection])
            // Scores only, but they're test data: keep them out of iCloud backups.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folderURL = folder
            try? folderURL.setResourceValues(values)
            logURL = url
        }
        guard let logURL else { return }
        let handle = try FileHandle(forWritingTo: logURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(PhotoKeySession.line(record).utf8))
    }

    /// Forgets the paired views and starts a new log next time. The written log stays.
    func endSession() {
        guard !busy else { return }
        views = [:]
        attempts = [:]
        last = nil
        logURL = nil
        message = "session ended. the paired views are gone; the log stays on this phone."
    }
}

struct PhotoKeySessionScreen: View {
    @StateObject private var model = PhotoKeySessionModel()
    @State private var confirmDone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("scores only: distances and depth, never a photo. it doesn't change your key.")
                    Text(model.dinoNote).foregroundStyle(StillDesign.Colour.quiet)
                    Text("depth: \(PhotoKeyCamera.support.rawValue)").foregroundStyle(StillDesign.Colour.quiet)
                }
                Section("camera") {
                    PhotoKeyViewfinder(camera: model.photoCamera, caption: model.busy ? "looking" : "session")
                        .listRowInsets(EdgeInsets())
                }
                Section("1. pair (D2): all four sets before any attempt") {
                    ForEach(PhotoKeySessionViewSet.allCases, id: \.self) { set in
                        Button("\(set.rawValue): view \(min(model.taken(set) + 1, set.views)) of \(set.views)") { Task { await model.takeView(set) } }
                            .disabled(model.busy || model.taken(set) >= set.views)
                    }
                }
                Section("2. attempts (D3–D8)") {
                    Picker("what's in front of the camera", selection: $model.chosen) {
                        ForEach(PhotoKeySessionCase.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button("log an attempt (5 frames)") { Task { await model.logAttempt() } }
                        .disabled(model.busy || !model.paired)
                    if let last = model.last {
                        Text(Self.summary(last)).font(StillDesign.Typeface.readout).textSelection(.enabled)
                    }
                    Text("logged: " + PhotoKeySessionCase.allCases.compactMap { c in model.attempts[c].map { "\(c.short) \($0)" } }.joined(separator: ", "))
                        .foregroundStyle(StillDesign.Colour.quiet)
                }
                if let message = model.message {
                    Section { Text(message).foregroundStyle(StillDesign.Colour.attention) }
                }
                Section {
                    if let url = model.logURL { ShareLink("share the log", item: url) }
                    Button("end the session", role: .destructive) { model.endSession() }
                        .disabled(model.busy)
                }
            }
            .navigationTitle("Photo key session")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { if model.anyViews { confirmDone = true } else { dismiss() } } } }
            .confirmationDialog("close the session?", isPresented: $confirmDone, titleVisibility: .visible) {
                Button("close and lose the paired views", role: .destructive) { dismiss() }
                Button("keep going", role: .cancel) {}
            } message: { Text("the log stays. the paired views are only in memory.") }
        }
        // A swipe down would lose the paired views too.
        .interactiveDismissDisabled(model.anyViews)
        .onAppear { model.photoCamera.start() }
        .onDisappear { model.photoCamera.stop() }
    }

    /// One line per matcher for the last attempt: the distances and whether it would have matched.
    static func summary(_ record: PhotoKeySessionRecord) -> String {
        func row(_ name: String, _ values: [Float?]) -> String {
            name + " " + values.map { $0.map { String(format: "%.3f", $0) } ?? "–" }.joined(separator: " ")
        }
        let lines = [
            row("vision day   ", record.frames.map { $0.vision["day"] ?? nil }),
            row("vision sweep3", record.frames.map { $0.vision["sweep3"] ?? nil }),
            row("dino day     ", record.frames.map { $0.dino["day"] ?? nil }),
            row("dino sweep3  ", record.frames.map { $0.dino["sweep3"] ?? nil }),
            "depth " + record.frames.map { "\($0.depth.rawValue) \(Int(($0.offSurface * 100).rounded()))%" }.joined(separator: " · "),
        ] + record.wouldMatch.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value ? "in" : "out")" }
        return lines.joined(separator: "\n")
    }
}
#endif
