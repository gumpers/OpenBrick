import SwiftUI
import StillCore
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
#endif

// Strict hours, open sky (docs/design/DIRECTION.md, mockup A2): a daily window when a tighter set
// applies by itself. Adding hours, making them longer or choosing a stronger set is free; removing,
// shortening or weakening them asks for the key. The rule is TightenPolicy.isLoosening, applied by
// TightenController.saveStrict, both unchanged. This file is only the editor.

/// The editor, used by the strict hours screen and by the older lock-down screen.
struct StrictHoursEditor: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var key: PhysicalUnlockCoordinator
    var showsMessage: Bool = true
    @State private var start = StrictHours.defaultStart
    @State private var end = StrictHours.defaultEnd
    @State private var preset = TightenPreset.media
    @State private var confirmRemove = false
    @State private var showBrowsers = false
    @State private var showAllowed = false
    @State private var showingCallsOnly = false
    @State private var pending: TightenStep?

    private var draft: StrictHours { tighten.draft(start: start, end: end, preset: preset) }
    private var saved: StrictHours? { tighten.file.strict }
    private var changed: Bool { saved.map { $0 != draft } ?? true }

    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            if tighten.available {
                StillCard {
                    timeRow("from", minute: $start, identifier: "strict.from")
                    StillInsetHairline(inset: StillDesign.Space.unit * 2)
                    timeRow("to", minute: $end, identifier: "strict.to")
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(saved == nil ? "every day, once you turn it on." : (tighten.strictOn(at: context.date) ? "on now. every day." : "every day."))
                        .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .accessibilityIdentifier("lockdown-strict-now")
                }
                StillSectionLabel("what waits").padding(.top, StillDesign.Space.unit)
                ForEach(tighten.presets, id: \.self) { option in
                    StillChoiceRow(title: TightenCopy.choice(option), note: TightenCopy.stays(option, sitesOnly: tighten.sitesOnlyHere), selected: preset == option) { preset = option }
                        .accessibilityIdentifier("strict.preset.\(option.rawValue)")
                }
                if tighten.presets.contains(.callsOnly) {
                    Button { showingCallsOnly = true } label: { Label("calls only, \(HomeCopy.clock(22 * 60)) – \(HomeCopy.clock(6 * 60))", systemImage: "phone") }
                        .buttonStyle(StillSecondaryButtonStyle())
                        .accessibilityIdentifier("lockdown-strict-calls-only")
                }
                if changed || saved == nil {
                    Button { save() } label: {
                        HStack(spacing: StillDesign.Space.unit) {
                            Text(saved == nil ? "turn on strict hours" : "save")
                            if tighten.strictChangeNeedsKey(draft) { StillKeyGlyph() }
                        }
                    }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .disabled(tighten.busy || key.isAwaitingKey)
                    .accessibilityIdentifier("lockdown-strict-save")
                }
                if saved != nil {
                    Button { confirmRemove = true } label: {
                        HStack(spacing: StillDesign.Space.unit) { Text("remove strict hours"); StillKeyGlyph() }
                    }
                    .buttonStyle(StillLinkButtonStyle())
                    .disabled(tighten.busy || key.isAwaitingKey)
                    .accessibilityIdentifier("lockdown-strict-remove")
                }
                if showsMessage, let message = tighten.message {
                    Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("adding hours, or making them longer or stricter, is free. moving, shortening, weakening or removing them needs your key.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                    .fixedSize(horizontal: false, vertical: true)
                Text(tighten.sitesOnlyHere
                     ? "on this mac, openbrick’s website filter blocks the sites, so it needs to be on. it follows this mac’s clock."
                     : "while strict hours are set, apps can't be deleted and the time stays set automatically, all day. during them, openbrick also asks iOS to block new installs.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                    .fixedSize(horizontal: false, vertical: true)
                defaults
            } else {
                #if os(macOS)
                Text("strict hours on a mac need openbrick’s mac filter build.").font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
                #else
                Text("strict hours run on iPhone.").font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
                #endif
            }
        }
        .onAppear(perform: syncDraft)
        .confirmationDialog("remove strict hours?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("remove strict hours", role: .destructive) { Task { await tighten.saveStrict(nil, using: key) } }
            Button("keep them", role: .cancel) {}
        } message: { Text("you'll need your key.") }
        .sheet(isPresented: $showingCallsOnly) {
            CallsOnlySheet { start = 22 * 60; end = 6 * 60; preset = .callsOnly }
        }
        .modifier(OpenBrickEscapePrompt(tighten: tighten, pending: $pending))
    }

    private func save() {
        // The draft is read when the step runs, after any change to the apps left open.
        let step = TightenStep { Task { await tighten.saveStrict(draft, using: key) } }
        if tighten.shouldAskAboutOpenBrick(for: preset) { pending = step } else { step.run() }
    }

    private func syncDraft() {
        guard let strict = tighten.file.strict else { return }
        start = strict.startMinute
        end = strict.endMinute
        preset = tighten.presets.contains(strict.scope.label) ? strict.scope.label : (tighten.presets.first ?? .media)
    }

    private func timeRow(_ label: String, minute: Binding<Int>, identifier: String) -> some View {
        DatePicker(label, selection: Binding(
            get: { Calendar.current.date(bySettingHour: minute.wrappedValue / 60, minute: minute.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: { let parts = Calendar.current.dateComponents([.hour, .minute], from: $0); minute.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0) }),
                   displayedComponents: .hourAndMinute)
            .font(StillDesign.Typeface.body)
            .foregroundStyle(StillDesign.Colour.ink)
            .padding(.horizontal, StillDesign.Space.unit * 2)
            .frame(maxWidth: .infinity, minHeight: StillDesign.Space.cardRow, alignment: .leading)
            .accessibilityIdentifier(identifier)
    }

    /// The defaults behind browsers, all but essentials and calls only. Free to change; they apply
    /// the next time something is tightened or saved.
    @ViewBuilder private var defaults: some View {
        #if canImport(FamilyControls) && os(iOS)
        StillSectionLabel("more").padding(.top, StillDesign.Space.unit * 2)
        StillCard {
            Button { showBrowsers = true } label: { StillCardRow(label: "other browsers", symbol: "safari", tint: .sky, opens: true) }
                .buttonStyle(StillRowButtonStyle())
                .disabled(tighten.busy)
                .accessibilityIdentifier("lockdown-strict-browsers")
            StillInsetHairline()
            Button { showAllowed = true } label: { StillCardRow(label: "apps left open", symbol: "app", tint: .mint, opens: true) }
                .buttonStyle(StillRowButtonStyle())
                .disabled(tighten.busy)
                .accessibilityIdentifier("lockdown-strict-allowed")
        }
        .familyActivityPicker(isPresented: $showBrowsers, selection: $tighten.browserSelection)
        .onChange(of: showBrowsers) { _, presented in if !presented { tighten.saveBrowsers() } }
        .familyActivityPicker(isPresented: $showAllowed, selection: $tighten.allowSelection)
        .onChange(of: showAllowed) { _, presented in if !presented { tighten.saveAllowed() } }
        Text(TightenCopy.alwaysAllowed).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
            .fixedSize(horizontal: false, vertical: true)
        #endif
    }
}

/// The Calls only preset, one tap from strict hours. It fills in the editor; saving is still the
/// editor's own button, so nothing changes until the person saves.
struct CallsOnlySheet: View {
    @Environment(\.dismiss) private var dismiss
    let use: () -> Void

    var body: some View {
        StillSheetPage {
            StillBadge(symbol: "phone", tint: .mint).scaleEffect(1.6).frame(maxWidth: .infinity).padding(.vertical, StillDesign.Space.unit * 2)
            Text("calls only").font(StillDesign.Typeface.title).foregroundStyle(StillDesign.Colour.ink)
                .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
            Text("\(HomeCopy.clock(22 * 60)) – \(HomeCopy.clock(6 * 60)). phone stays. everything else waits.")
                .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        } actions: {
            Button("use calls only") { use(); dismiss() }.buttonStyle(StillPrimaryButtonStyle()).accessibilityIdentifier("strict.calls-only.use")
            Button("cancel") { dismiss() }.buttonStyle(StillLinkButtonStyle())
        }
        .presentationDetents([.medium, .large])
    }
}

#if os(iOS)
/// Strict hours as its own page, from the home's "strict hours" row.
struct StrictHoursScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var key: PhysicalUnlockCoordinator
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                OpenBrickScene(mood: .night, wall: .complete, label: "the wall at night")
                    .frame(height: typeSize.isAccessibilitySize ? 100 : 140)
                    .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                    .padding(.bottom, StillDesign.Space.unit)
                Text("strict hours.").stillDisplay()
                StrictHoursEditor(tighten: model.tighten, key: key)
                #if !STILL_APP_STORE_V1
                NightTagSection(tighten: model.tighten)
                #endif
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.tighten.reconcile() }
    }
}
#endif
