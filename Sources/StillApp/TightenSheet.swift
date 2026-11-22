import SwiftUI
import StillCore

// Tighten now, open sky (docs/design/DIRECTION.md, mockup A2): one sheet instead of a menu of menus.
// Choose what should wait and for how long, then "tighten". It's always free. Ending early needs the
// key. The rules are TightenController and TightenPolicy, unchanged; this is only the picker.

/// Short words for the home, all lowercase except proper nouns.
enum HomeCopy {
    /// "6 am" on the hour, "10:41 am" otherwise; the phone's locale decides 12- or 24-hour.
    static func time(_ date: Date) -> String {
        let minute = Calendar.current.component(.minute, from: date)
        let style = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .abbreviated))
        return (minute == 0 ? date.formatted(style) : date.formatted(date: .omitted, time: .shortened)).lowercased()
    }

    static func scope(_ scope: TightenScope) -> String {
        switch scope.label {
        case .media: return "X and Instagram"
        case .browsers: return "browsers"
        case .allApps: return "all but essentials"
        case .callsOnly: return "calls only"
        }
    }

    /// "10 pm–6 am".
    static func window(_ strict: StrictHours) -> String {
        "\(clock(strict.startMinute))–\(clock(strict.endMinute))"
    }

    static func clock(_ minute: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(hour: minute / 60, minute: minute % 60)) ?? Date()
        let style = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .abbreviated))
        return (minute % 60 == 0 ? date.formatted(style) : date.formatted(date: .omitted, time: .shortened)).lowercased()
    }

    static func keys(paired: Bool, spare: Bool) -> String { paired ? (spare ? "tag + spare" : "paired") : "not paired" }

    /// The next end of strict hours after `now`.
    static func end(of strict: StrictHours, after now: Date, calendar: Calendar) -> Date {
        let parts = DateComponents(hour: strict.endMinute / 60, minute: strict.endMinute % 60)
        return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime) ?? now
    }
}

extension TightenCopy {
    /// The lowercase names on the sheet and in strict hours.
    static func choice(_ preset: TightenPreset) -> String {
        switch preset {
        case .media: return "X and Instagram"
        case .browsers: return "browsers"
        case .allApps: return "all but essentials"
        case .callsOnly: return "calls only"
        }
    }

    /// A few words on what a set does besides shielding apps. Blocking X's and Instagram's sites
    /// needs Apple's `.auto` web policy, which turns its adult-site filter on too, so it says so.
    /// On the Mac (sites only), what each set blocks there instead.
    static func stays(_ preset: TightenPreset, sitesOnly: Bool) -> String {
        guard sitesOnly else { return stays(preset) }
        switch preset {
        case .media: return "their websites, in every app"
        case .browsers: return "every website, in every browser"
        case .allApps: return "other apps close; X and Instagram, and every site in browsers"
        case .callsOnly: return ""
        }
    }

    static func stays(_ preset: TightenPreset) -> String {
        switch preset {
        case .media: return "their websites too, and Apple’s adult-site filter"
        case .browsers: return ""
        case .allApps: return "phone stays, Apple’s adult-site filter on"
        case .callsOnly: return "phone stays, Siri off"
        }
    }

    static func shortLength(_ length: TightenLength) -> String {
        switch length {
        case .oneHour: return "1 h"
        case .fourHours: return "4 h"
        case .untilMorning: return "till \(HomeCopy.clock(6 * 60))"
        }
    }
}

#if os(iOS)
struct TightenSheet: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var key: PhysicalUnlockCoordinator
    /// A fixture launch: draw the sheet, change nothing. `running` stands in for a tighten in place.
    var preview: Bool = false
    var previewRunning: TightenSession? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var preset: TightenPreset = .media
    @State private var length: TightenLength = .oneHour
    @State private var pending: TightenStep?
    @State private var confirmEnd = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let running = preview ? previewRunning : tighten.active()
        StillSheetPage {
            HStack(alignment: .firstTextBaseline) {
                Text(running == nil ? "tighten now" : "tightened").font(StillDesign.Typeface.title.weight(.semibold))
                    .foregroundStyle(StillDesign.Colour.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let running {
                    Text("till \(HomeCopy.time(running.endsAt))").font(StillDesign.Typeface.title).monospacedDigit()
                        .foregroundStyle(StillDesign.Colour.quiet)
                } else {
                    StillStatusChip(kind: .on, text: "free")
                }
            }
            if let running {
                Text(HomeCopy.scope(running.scope) + ".").font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                StillSectionLabel("add more").padding(.top, StillDesign.Space.unit)
            }
            ForEach(TightenPreset.allCases, id: \.self) { option in
                StillChoiceRow(title: TightenCopy.choice(option), note: TightenCopy.stays(option), selected: preset == option) { preset = option }
                    .accessibilityIdentifier("tighten.preset.\(option.rawValue)")
            }
            // Side by side, or stacked when the text is too large for three across.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: StillDesign.Space.unit) { lengthChips }
                VStack(spacing: StillDesign.Space.unit) { lengthChips }
            }
            .padding(.top, StillDesign.Space.unit)
            if let message = tighten.message, !preview {
                Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            Button { start() } label: { Label(running == nil ? "tighten" : "tighten more", systemImage: "bolt") }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(!preview && (!tighten.available || tighten.busy || key.isAwaitingKey))
                .accessibilityIdentifier("tighten.go")
            if running != nil {
                Button { if !preview { confirmEnd = true } } label: {
                    HStack(spacing: StillDesign.Space.unit) { Text("end early"); StillKeyGlyph() }
                }
                .buttonStyle(StillLinkButtonStyle())
                .disabled(!preview && key.isAwaitingKey)
                .accessibilityIdentifier("tighten.end")
                if !preview, let running { LoosenCooldownNote(action: .endTightenEarly, sessionStart: running.startedAt) }
            } else {
                Text("openbrick also asks iOS to block new installs until it ends. ending early needs your key, then a 10-minute wait.").font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                    .multilineTextAlignment(.center)
            }
        }
        .presentationDetents([.large])
        .confirmationDialog("end it early?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("end early", role: .destructive) { Task { await tighten.endEarly(using: key); if tighten.active() == nil { dismiss() } } }
            Button("keep it on", role: .cancel) {}
        } message: { Text(LoosenCooldownStore.dialogLine(.endTightenEarly, sessionStart: tighten.active()?.startedAt)) }
        .modifier(OpenBrickEscapePrompt(tighten: tighten, pending: $pending))
    }

    @ViewBuilder private var lengthChips: some View {
        ForEach(TightenLength.allCases, id: \.self) { option in
            StillChoiceChip(title: TightenCopy.shortLength(option), selected: length == option) { length = option }
                .fixedSize(horizontal: typeSize.isAccessibilitySize ? false : true, vertical: false)
                .accessibilityIdentifier("tighten.length.\(option.rawValue)")
        }
    }

    /// Free and immediate. All but essentials and Calls only first ask to leave OpenBrick open.
    private func start() {
        guard !preview else { return }
        let chosenPreset = preset, chosenLength = length
        let step = TightenStep {
            let before = tighten.file.session
            tighten.tighten(chosenPreset, for: chosenLength, key: key)
            // Close only when the tighten was written; a refusal stays on the sheet with its reason.
            if tighten.file.session != before, tighten.active() != nil { dismiss() }
        }
        if tighten.shouldAskAboutOpenBrick(for: chosenPreset) { pending = step } else { step.run() }
    }
}
#endif
