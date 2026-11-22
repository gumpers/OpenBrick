#if os(iOS)
import SwiftUI
import StillCore

// F1, the moment-of-choice shield (docs/PRODUCT-ROADMAP.md): where the person writes the reason the
// shield shows them. It sits in setup (Keep it on) and in Settings (Key and tools). Editing needs no
// key: the reason only changes the words on the shield, never what is blocked. The rules for the
// text and the shared storage are in StillCore's MomentOfChoiceShield.swift. Strings are in
// docs/COPY.md.

extension UserDefaults: ShieldDefaults {}

/// The App Group defaults the shield extension reads. Builds without the App Group keep the reason
/// in their own defaults, where no shield will read it.
enum CommitmentReasonStorage {
    static var defaults: UserDefaults {
        if let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
           let shared = UserDefaults(suiteName: group) { return shared }
        return .standard
    }
}

/// A row that shows whether a reason is written and opens the editor.
struct CommitmentReasonRow: View {
    @State private var reason = CommitmentReason.load(from: CommitmentReasonStorage.defaults)
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            StillRow(label: "Your reason", value: reason == nil ? "Not written yet" : "Written", accessory: "chevron.right")
        }
        .buttonStyle(StillRowButtonStyle())
        .accessibilityIdentifier("shield.reason.row")
        .onAppear { reason = CommitmentReason.load(from: CommitmentReasonStorage.defaults) }
        .sheet(isPresented: $editing, onDismiss: { reason = CommitmentReason.load(from: CommitmentReasonStorage.defaults) }) {
            CommitmentReasonEditor(initial: reason?.text ?? "")
        }
    }
}

/// Write or change the reason. One primary action, Save; Cancel leaves it as it was.
struct CommitmentReasonEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(initial: String) {
        _draft = State(initialValue: initial)
    }

    private var remaining: Int { CommitmentReason.remaining(for: draft) }

    private var countLine: String {
        let count = abs(remaining)
        let characters = count == 1 ? "character" : "characters"
        return remaining >= 0 ? "\(count) \(characters) left" : "\(count) \(characters) over. Shorten it to save."
    }

    var body: some View {
        NavigationStack {
            MediaPage {
                Text("Your reason").stillDisplay()
                MediaProse("Write a line to yourself, in your own words. When a blocked app or website is opened, OpenBrick shows it to you there.")
                TextField("For example: I want my evenings back.", text: $draft, axis: .vertical)
                    .font(StillDesign.Typeface.body)
                    .foregroundStyle(StillDesign.Colour.ink)
                    .lineLimit(3...8)
                    .padding(.vertical, StillDesign.Space.unit * 1.5)
                    .padding(.top, StillDesign.Space.unit * 3)
                    .accessibilityIdentifier("shield.reason.field")
                StillHairline()
                Text(countLine)
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(remaining >= 0 ? StillDesign.Colour.quiet : StillDesign.Colour.attention)
                    .padding(.top, StillDesign.Space.unit)
                MediaProse("Leave it empty and the shield says \u{201C}\(ShieldContent.fallbackTitle)\u{201D} instead.", quiet: true)
                MediaProse("Changing it doesn't need your key. It only changes the words on the shield, not what's blocked.", quiet: true)
            } actions: {
                Button("Save") {
                    CommitmentReason.save(draft, to: CommitmentReasonStorage.defaults)
                    dismiss()
                }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(remaining < 0)
                .accessibilityIdentifier("shield.reason.save")
                Button("Cancel") { dismiss() }
                    .buttonStyle(StillLinkButtonStyle())
            }
        }
    }
}
#endif
