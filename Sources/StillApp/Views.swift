import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import StillCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The older screens' names for the tokens in StillDesign.swift. An alias only: there is one
/// palette. It goes when the last of those screens is rewritten.
enum Palette {
    static let background = StillDesign.Colour.paper
    static let pine = StillDesign.Colour.ink
    static let muted = StillDesign.Colour.quiet
    static let line = StillDesign.Colour.rule
    static let amber = StillDesign.Colour.attention
}

extension Font {
    /// iPhone text follows Dynamic Type by mapping the design's point sizes to the nearest text style.
    /// The Mac layout keeps its fixed desktop sizes.
    static func still(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        #if os(iOS)
        let style: Font.TextStyle
        switch size {
        case ..<10.5: style = .caption2
        case ..<11.5: style = .caption
        case ..<12.5: style = .footnote
        case ..<14.5: style = .subheadline
        case ..<16.5: style = .callout
        case ..<18.5: style = .body
        case ..<21.5: style = .title3
        case ..<25: style = .title2
        case ..<31: style = .title
        default: style = .largeTitle
        }
        return .system(style, design: design, weight: weight)
        #else
        return .system(size: size, weight: weight, design: design)
        #endif
    }
}

/// Home-screen identity is set by the build; the in-app mark mirrors it so the two apps never look alike.
enum AppIdentity {
    #if os(iOS) && STILL_PROTECTION_BUILD
    static let isShield = true
    static let displayName = "OpenBrick"
    #else
    static let isShield = false
    static let displayName = "OpenBrick"
    #endif
}

/// The wordmark: the icon's single line, then the name in New York.
struct BrandMark: View {
    var size: CGFloat = 28
    var body: some View {
        HStack(spacing: size * 0.32) {
            OpenBrickMark().frame(width: size, height: size)
            Text(AppIdentity.displayName)
                .font(.system(size: size * 0.85, weight: .medium))
                .tracking(-0.5)
        }
        .foregroundStyle(StillDesign.Colour.ink)
        .accessibilityElement(children: .ignore).accessibilityLabel(AppIdentity.displayName).accessibilityAddTraits(.isHeader)
    }
}

/// Groups the existing screens into iPhone tabs. `model.screen` stays the single source of truth.
enum ScreenGroup: String, CaseIterable, Identifiable, Hashable {
    case home, browse, rules, protection, privacy
    var id: String { rawValue }
    init(_ screen: Screen) {
        switch screen {
        case .overview: self = .home
        case .browser: self = .browse
        case .categories, .exceptions, .schedule: self = .rules
        case .diagnostics, .coverage, .lab, .lockdown: self = .protection
        case .privacy: self = .privacy
        }
    }
    var title: String { switch self { case .home: return "Home"; case .browse: return "Browse"; case .rules: return "Rules"; case .protection: return "Protection"; case .privacy: return "Privacy" } }
    var symbol: String { switch self { case .home: return "leaf"; case .browse: return "safari"; case .rules: return "slider.horizontal.3"; case .protection: return "checkmark.shield"; case .privacy: return "lock" } }
    var screens: [Screen] {
        switch self {
        case .protection: return [.diagnostics, .coverage, .lab, .lockdown]
        default: return Screen.allCases.filter { ScreenGroup($0) == self }
        }
    }
}

extension Screen {
    var shortTitle: String { switch self { case .lab: return "Lab"; case .coverage: return "Coverage"; case .privacy: return "Privacy"; case .browser: return "Browser"; default: return rawValue } }
}

/// Read-only view of the URL-filter manifest bundled in Still Shield. Activation still runs its own exact checks.
struct PackagedURLDataset {
    let policyFingerprint: String?
    let expiresAt: Date?
    let serverURL: String?
    static let current: PackagedURLDataset? = {
        #if os(iOS) && STILL_PROTECTION_BUILD
        let url = Bundle.main.bundleURL.appendingPathComponent("Extensions/StillURLFilter.appex")
        guard let bundle = Bundle(url: url), let manifest = bundle.url(forResource: "url-prefilter", withExtension: "json"),
              let data = try? Data(contentsOf: manifest), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return PackagedURLDataset(policyFingerprint: json["policyFingerprint"] as? String,
                                  expiresAt: (json["expiresAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                                  serverURL: json["pirServerURL"] as? String)
        #else
        return nil
        #endif
    }()
    func matches(_ policy: Policy) -> Bool { policyFingerprint != nil && (try? PolicyFingerprint.value(policy)) == policyFingerprint }
}

func copyToClipboard(_ text: String) {
    #if canImport(UIKit)
    UIPasteboard.general.string = text
    #elseif canImport(AppKit)
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    #endif
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    var compactRender = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    var body: some View {
        layout
            .tint(Palette.pine).preferredColorScheme(.light)
            .alert(AppIdentity.displayName, isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) { Button("OK") { model.notice = nil } } message: { Text(model.notice ?? "") }
            #if os(macOS)
            .frame(minWidth: compactRender ? 0 : 940, minHeight: compactRender ? 0 : 720)
            #endif
    }
    @ViewBuilder var layout: some View {
        #if os(iOS)
        if sizeClass == .compact, #available(iOS 18, *) { CompactRootView() } else { wideLayout }
        #else
        wideLayout
        #endif
    }
    var wideLayout: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if geometry.size.width > 750 { sidebar }
                ScrollView {
                    VStack(alignment: .leading, spacing: StillDesign.Space.unit * 3) {
                        if geometry.size.width <= 750 { mobileNavigation }
                        VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                            Text(model.screen.rawValue).font(.still(size: geometry.size.width > 750 ? 34 : 30, design: .serif)).foregroundStyle(StillDesign.Colour.ink).accessibilityAddTraits(.isHeader)
                            Text(model.screen.subtitle).font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
                        }
                        RecoveryBanner()
                        ScreenContent(screen: model.screen)
                        AppFooter()
                    }.padding(geometry.size.width > 750 ? StillDesign.Space.section : StillDesign.Space.margin).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                }.background(StillDesign.Colour.paper)
            }.background(StillDesign.Colour.paper)
        }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandMark(size: 24).padding(.top, StillDesign.Space.section).padding(.bottom, StillDesign.Space.section)
            ForEach(Screen.allCases) { screen in
                Button { model.screen = screen } label: {
                    HStack(spacing: StillDesign.Space.unit * 1.5) {
                        Rectangle().fill(model.screen == screen ? StillDesign.Colour.ink : Color.clear).frame(width: 2, height: 16).accessibilityHidden(true)
                        Text(screen.rawValue).font(.still(size: 13, weight: model.screen == screen ? .medium : .regular))
                        Spacer()
                    }
                    .padding(.vertical, StillDesign.Space.unit).frame(minHeight: 44).foregroundStyle(model.screen == screen ? StillDesign.Colour.ink : StillDesign.Colour.quiet).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(model.screen == screen ? .isSelected : [])
            }
            Spacer(minLength: StillDesign.Space.section)
        }.padding(.horizontal, StillDesign.Space.margin).frame(width: 215).overlay(alignment: .trailing) { Rectangle().fill(StillDesign.Colour.rule).frame(width: 1) }
    }
    var mobileNavigation: some View {
        HStack {
            BrandMark(size: 24)
            Spacer()
            Menu { ForEach(Screen.allCases) { screen in Button(screen.rawValue) { model.screen = screen } } } label: { Image(systemName: "line.3.horizontal").font(.title2.weight(.light)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Sections").accessibilityValue(model.screen.rawValue)
        }.foregroundStyle(StillDesign.Colour.ink).padding(.bottom, StillDesign.Space.unit)
    }
}

#if os(iOS)
/// iPhone layout: a native tab bar instead of a hidden menu, with sub-sections as a segmented control.
@available(iOS 18, *)
struct CompactRootView: View {
    @EnvironmentObject var model: AppModel
    @State private var remembered: [ScreenGroup: Screen] = [:]
    var body: some View {
        TabView(selection: Binding(get: { ScreenGroup(model.screen) }, set: { group in
            model.screen = remembered[group] ?? group.screens[0]
        })) {
            ForEach(ScreenGroup.allCases) { group in
                Tab(group.title, systemImage: group.symbol, value: group) { CompactScreen(group: group) }
            }
        }
        .onChange(of: model.screen, initial: true) { _, screen in remembered[ScreenGroup(screen)] = screen }
    }
}

@available(iOS 18, *)
struct CompactScreen: View {
    @EnvironmentObject var model: AppModel
    let group: ScreenGroup
    var screen: Screen { group.screens.contains(model.screen) ? model.screen : (group.screens.first ?? .overview) }
    var body: some View {
        if screen == .browser {
            // The web view scrolls itself; nesting it in a ScrollView breaks scrolling and the keyboard.
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 2) {
                header
                StillBrowserView()
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8).background(Palette.background)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    RecoveryBanner()
                    ScreenContent(screen: screen)
                    AppFooter()
                }.padding(.horizontal, StillDesign.Space.margin).padding(.top, 8).padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background)
        }
    }
    var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            BrandMark(size: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(screen.rawValue).font(.still(size: 30, design: .serif)).foregroundStyle(Palette.pine).accessibilityAddTraits(.isHeader)
                Text(screen.subtitle).font(.still(size: 14)).foregroundStyle(Palette.muted)
            }
            if group.screens.count > 1 {
                Picker("Section", selection: Binding(get: { screen }, set: { model.screen = $0 })) {
                    ForEach(group.screens) { Text($0.shortTitle).tag($0) }
                }.pickerStyle(.segmented)
            }
        }
    }
}

#endif

struct ScreenContent: View {
    let screen: Screen
    var body: some View {
        switch screen {
        case .browser: StillBrowserView()
        case .overview: OverviewView()
        case .categories: CategoriesView()
        case .exceptions: ExceptionsView()
        case .schedule: ScheduleView()
        case .coverage: CoverageView()
        case .diagnostics: DiagnosticsView()
        case .lab: LabView()
        case .lockdown: LockdownView()
        case .privacy: PrivacyView()
        }
    }
}

struct RecoveryBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if model.recoveryActive {
            Banner(title: model.policy.recoveryUntil.map { "Local rules are paused until \($0.formatted(date: .omitted, time: .shortened))." } ?? "Local rules are paused.",
                   detail: "Everything is allowed until the pause ends. You can resume in Privacy & recovery.", color: StillDesign.Colour.attention)
        }
    }
}

struct AppFooter: View {
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    var body: some View {
        Text(version.isEmpty ? AppIdentity.displayName : "\(AppIdentity.displayName) \(version)")
            .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
            .padding(.top, StillDesign.Space.unit * 2)
    }
}

// MARK: - Primitives for the older screens, drawn from the tokens

/// A group under a hairline. No box: spacing and the rule do the grouping.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 2) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, StillDesign.Space.unit * 2)
            .overlay(alignment: .top) { StillHairline() }
    }
}
/// A sentence-case label. The name is historical; nothing is set in capitals.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(StillDesign.Typeface.label).tracking(0.4).foregroundStyle(StillDesign.Colour.quiet).accessibilityAddTraits(.isHeader) }
}
/// A note set off by a 2 pt rule in its colour. No fill and no icon.
struct Banner: View {
    let title: String, detail: String
    var color: Color = StillDesign.Colour.quiet
    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
            Text(title).font(StillDesign.Typeface.action).foregroundStyle(StillDesign.Colour.ink).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, StillDesign.Space.unit * 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2).accessibilityHidden(true) }
        .accessibilityElement(children: .combine)
    }
}
struct PrimaryButton: View {
    let title: String; var action: () -> Void
    var body: some View { Button(title, action: action).buttonStyle(StillPrimaryButtonStyle()) }
}
struct DetailRow: View {
    let title: String, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
            Text(title).font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.ink).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
/// A tappable row that moves to another part of the app.
struct NavigationRow: View {
    let title: String, detail: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit * 2) {
                DetailRow(title: title, detail: detail)
                Image(systemName: "chevron.right").font(StillDesign.Typeface.note.weight(.light)).foregroundStyle(StillDesign.Colour.quiet).accessibilityHidden(true)
            }
            .padding(.vertical, StillDesign.Space.unit * 1.5)
            .frame(maxWidth: .infinity, minHeight: StillDesign.Space.row, alignment: .leading)
            .overlay(alignment: .bottom) { StillHairline() }
            .contentShape(Rectangle())
        }.buttonStyle(StillRowButtonStyle())
    }
}

/// Shown on Still Shield's rule screens: its iPhone filter was prepared for one exact set of rules.
struct ShieldDatasetNotice: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let dataset = PackagedURLDataset.current {
            if dataset.matches(model.policy) {
                Banner(title: "Rules match OpenBrick’s prepared filter", detail: "Changes here need a rebuilt filter before activation.")
            } else {
                Banner(title: "Rules differ from OpenBrick’s prepared filter", detail: "They still apply in the private browser. Activation will stop at the policy check until the rules match or a rebuilt filter is installed.", color: Palette.amber)
            }
        }
    }
}

/// Where things stand, in one sentence, then a row for each part with its current value.
struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OverviewHeadline(rulesLoaded: model.rulesLoaded, native: model.nativeProtection)
            StillSection("Protection") {
                Button { model.screen = AppIdentity.isShield ? .diagnostics : .coverage } label: { NativeStatusSummary(native: model.nativeProtection) }
                    .buttonStyle(StillRowButtonStyle())
                if AppIdentity.isShield {
                    Button { model.screen = .lockdown } label: { LockdownStatusSummary(lockdown: model.lockdown) }
                        .buttonStyle(StillRowButtonStyle())
                }
            }
            StillSection("Rules") {
                link("Categories", "\(model.policy.blockedCategories.count) of \(StillCore.Category.allCases.count) on", .categories)
                link("Exceptions", model.policy.exceptions.isEmpty ? "None" : "\(model.policy.exceptions.count)", .exceptions)
                link("Schedule", model.policy.schedule.enabled ? "On" : "Off", .schedule)
                StillRow(label: "Category list", value: "\(model.packCount.formatted()) entries")
            }
            StillSection("Check") {
                StillActionRow(title: "Test your rules") { model.screen = .lab; model.runLab() }
                StillActionRow(title: "See what OpenBrick covers") { model.screen = .coverage }
            }
            StillNote("OpenBrick keeps no browsing history.")
        }
    }
    func link(_ label: String, _ value: String, _ screen: Screen) -> some View {
        Button { model.screen = screen } label: { StillRow(label: label, value: value, accessory: "chevron.right") }
            .buttonStyle(StillRowButtonStyle())
    }
}

/// The overview's opening. Your rules and Apple's filter are two things, so it says where
/// each stands. Loaded rules never pass for a filter that is on, and missing rules never pass
/// for a filter that is off: the filter's sentence and tone are always its own.
struct OverviewHeadline: View {
    let rulesLoaded: Bool
    @ObservedObject var native: NativeProtection
    var filter: String { NativeProtectionPanel.filterName }
    var tone: NativeProtectionPanel.Tone { NativeProtectionPanel.tone(native.status) }
    var filterSentence: String {
        switch tone {
        case .verified: return "The \(filter) passed its last check."
        case .running: return "The \(filter) is on but hasn’t been checked."
        case .off: return "The \(filter) is off."
        case .notStarted: return "The \(filter) is turned on but not running."
        case .needsYou: return "The \(filter) needs you."
        case .unknown: return "The \(filter) hasn’t been checked."
        }
    }
    var body: some View {
        if rulesLoaded {
            StillToneMark(colour: NativeProtectionPanel.colour(tone))
                .padding(.bottom, StillDesign.Space.unit * 2)
            Text("Your rules are loaded. " + filterSentence).stillDisplay()
            prose("Your rules are the categories, exceptions and schedule, matched on this device. The \(filter) is separate. Loaded rules don’t mean it’s on.")
        } else {
            // The mark above this sentence is about the rules. The filter keeps its own, below.
            StillToneMark(colour: StillDesign.Colour.off)
                .padding(.bottom, StillDesign.Space.unit * 2)
            Text("Your rules aren’t loaded.").stillDisplay()
            prose("The category list didn’t load, so OpenBrick can’t match sites against your rules on this device. Diagnostics shows the list’s state. The \(filter) is separate, and reports for itself.")
            StillState(tone: NativeProtectionPanel.colour(tone), headline: filterSentence)
                .padding(.top, StillDesign.Space.unit * 2)
        }
    }
    private func prose(_ text: String) -> some View {
        Text(text)
            .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
            .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
    }
}

struct CategoriesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 20) {
            ShieldDatasetNotice()
            Card {
                Eyebrow("Filter these")
                ForEach(StillCore.Category.allCases) { category in
                    Toggle(isOn: Binding(get: { model.policy.blockedCategories.contains(category) }, set: { model.setCategory(category, enabled: $0) })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(category.title).font(StillDesign.Typeface.body).foregroundStyle(Palette.pine)
                            Text("\((model.pack?.lists[category.rawValue]?.count ?? 0).formatted()) domains").font(StillDesign.Typeface.note).monospacedDigit().foregroundStyle(Palette.muted)
                        }
                    }.toggleStyle(.switch).padding(.vertical, 4)
                    if category != StillCore.Category.allCases.last { StillHairline() }
                }
                Text("Categories apply to domains and their subdomains. They cannot distinguish individual posts or images on a mixed-content site.").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            Card {
                Eyebrow("When a site is unfamiliar")
                Picker("Sensitivity", selection: $model.policy.unknownMode) { Text("Balanced").tag(UnknownMode.balanced); Text("Cautious").tag(UnknownMode.cautious); Text("Strict").tag(UnknownMode.strict) }.pickerStyle(.segmented).onChange(of: model.policy.unknownMode) { _, _ in model.save() }
                Text(unknownExplanation).font(StillDesign.Typeface.note).foregroundStyle(model.policy.unknownMode == .balanced ? Palette.muted : Palette.amber).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                StillHairline()
                Toggle("On-device AI advice", isOn: $model.policy.localModelEnabled).font(StillDesign.Typeface.body).onChange(of: model.policy.localModelEnabled) { _, _ in model.save() }
                Text("Domain spelling only. No cloud model, page content, screenshots or history. AI advice does not automatically block a site.\n\(LocalModel.availability)").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            Banner(title: "If a site is blocked by mistake", detail: "Allow it in Exceptions, or pause local rules in Privacy & recovery. A block you added yourself always wins.")
        }
    }
    var unknownExplanation: String { switch model.policy.unknownMode { case .balanced: return "Allows unfamiliar hosts when there is no reliable list match. A local spelling heuristic can report uncertainty, without blocking."; case .cautious: return "Also blocks unfamiliar hosts with strong adult or gambling words when that category is filtered. This can cause false positives."; case .strict: return "Blocks every unfamiliar host. Category lists are deny lists, so this will block many ordinary sites. Add allow exceptions before using it." } }
}

struct ExceptionsView: View {
    @EnvironmentObject var model: AppModel
    @State var host = ""
    @State var action = RuleAction.allow
    @State var temporary = true
    @State private var inputError: String?
    @State private var savedHost: String?
    @FocusState private var hostFocused: Bool
    var trimmed: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        VStack(spacing: 20) {
            ShieldDatasetNotice()
            Banner(title: "Exceptions are optional", detail: "The category lists do the work. Add a site here only if you want it always allowed or always blocked.")
            Card {
                Eyebrow("Add an exception")
                VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                    Text("Website").font(StillDesign.Typeface.label).foregroundStyle(Palette.pine)
                    TextField("example.com", text: $host)
                        .textFieldStyle(.roundedBorder).font(StillDesign.Typeface.body)
                        .focused($hostFocused).onSubmit(save).submitLabel(.done)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.URL)
                        #endif
                        .onChange(of: host) { _, _ in inputError = nil; if !host.isEmpty { savedHost = nil } }
                        .accessibilityLabel("Website")
                    if let inputError { Text(inputError).font(StillDesign.Typeface.note).foregroundStyle(Palette.amber) }
                }
                Picker("Action", selection: $action) { Text("Allow").tag(RuleAction.allow); Text("Block").tag(RuleAction.block) }.pickerStyle(.segmented)
                Toggle("Expire after 1 hour", isOn: $temporary).font(StillDesign.Typeface.body)
                Text("Includes subdomains. URL paths and queries are discarded. A block wins if two exceptions overlap.").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                PrimaryButton(title: "Save exception", action: save).disabled(trimmed.isEmpty)
                if let savedHost {
                    Text("Saved \(savedHost). A block wins over an allow.").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted)
                        .transition(.opacity)
                }
            }
            Card {
                HStack { Eyebrow("Saved on this device"); Spacer(); if !model.policy.exceptions.isEmpty { Text("\(model.policy.exceptions.count)").font(StillDesign.Typeface.note).monospacedDigit().foregroundStyle(Palette.muted) } }
                if model.policy.exceptions.isEmpty {
                    Text("None yet.").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted)
                } else {
                    ForEach(model.policy.exceptions) { rule in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.host).font(StillDesign.Typeface.body).foregroundStyle(Palette.pine)
                                Text("\(rule.action.rawValue.capitalized) · \(expiry(rule))").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted)
                            }.accessibilityElement(children: .combine)
                            Spacer()
                            Button(role: .destructive) { model.policy.exceptions.removeAll { $0.id == rule.id }; model.save() } label: { Text("Remove").font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.off).frame(minHeight: 44) }
                                .buttonStyle(.borderless).accessibilityLabel("Remove exception for \(rule.host)")
                        }
                        if rule.id != model.policy.exceptions.last?.id { StillHairline() }
                    }
                }
            }
        }
    }
    func expiry(_ rule: ExceptionRule) -> String {
        guard let date = rule.expiresAt else { return "Until removed" }
        return date <= model.clock ? "Expired" : "Until \(date.formatted(date: .omitted, time: .shortened))"
    }
    func save() {
        guard !trimmed.isEmpty else { return }
        guard (try? Domain.normalize(trimmed)) != nil else { inputError = "Enter a domain such as example.com."; return }
        guard let saved = model.addException(host: trimmed, action: action, temporary: temporary) else { return }
        withAnimation(StillDesign.Motion.standard) { savedHost = saved }
        AccessibilityNotification.Announcement("Saved \(saved)").post()
        host = ""; hostFocused = false
    }
}

struct ScheduleView: View {
    @EnvironmentObject var model: AppModel
    let days = [2, 3, 4, 5, 6, 7, 1] // Calendar weekdays, Monday first
    var zone: TimeZone { TimeZone(identifier: model.policy.schedule.timeZoneID) ?? .current }
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }
    var body: some View {
        VStack(spacing: 20) {
            ShieldDatasetNotice()
            Card {
                Toggle(isOn: $model.policy.schedule.enabled) {
                    VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) { Eyebrow("Wind-down"); Text("Filter more at set hours.").font(StillDesign.Typeface.statement).foregroundStyle(Palette.pine).fixedSize(horizontal: false, vertical: true) }
                }.toggleStyle(.switch).accessibilityLabel("Wind-down schedule")
                Text(statusText).font(StillDesign.Typeface.note).foregroundStyle(model.policy.schedule.enabled ? Palette.pine : Palette.muted)
                Group {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: StillDesign.Space.unit * 2) { timePicker("From", minute: $model.policy.schedule.startMinute); timePicker("Until", minute: $model.policy.schedule.endMinute) }
                        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) { timePicker("From", minute: $model.policy.schedule.startMinute); timePicker("Until", minute: $model.policy.schedule.endMinute) }
                    }
                    // Each day's target is its square plus the 4 pt around it, so targets touch and
                    // stay 44 pt wide on a 375 pt iPhone while the squares keep their 8 pt gaps.
                    // Narrower than 7 targets, the grid wraps to a second line instead of squeezing.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)], alignment: .leading, spacing: 0) {
                        ForEach(days, id: \.self) { day in
                            let selected = model.policy.schedule.weekdays.contains(day)
                            Button {
                                if selected { model.policy.schedule.weekdays.remove(day) } else { model.policy.schedule.weekdays.insert(day) }
                            } label: {
                                Text(calendar.veryShortStandaloneWeekdaySymbols[day - 1]).font(StillDesign.Typeface.label).frame(maxWidth: .infinity, minHeight: 44)
                                    .background(selected ? Palette.pine : Palette.background).foregroundStyle(selected ? Palette.background : Palette.pine).overlay { Rectangle().strokeBorder(selected ? Palette.pine : Palette.line, lineWidth: 1) }
                                    .padding(StillDesign.Space.unit / 2).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel(calendar.standaloneWeekdaySymbols[day - 1]).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(-StillDesign.Space.unit / 2)
                    if model.policy.schedule.weekdays.isEmpty { Text("Choose at least 1 day for the window to run.").font(StillDesign.Typeface.note).foregroundStyle(Palette.amber) }
                    StillHairline()
                    Text("Extra categories during this window").font(StillDesign.Typeface.label).foregroundStyle(Palette.pine)
                    ForEach(StillCore.Category.allCases) { category in Toggle(category.title, isOn: Binding(get: { model.policy.schedule.categories.contains(category) }, set: { if $0 { model.policy.schedule.categories.insert(category) } else { model.policy.schedule.categories.remove(category) } })).font(StillDesign.Typeface.body) }
                }.opacity(model.policy.schedule.enabled ? 1 : 0.55)
                Text("Time zone: \(model.policy.schedule.timeZoneID)\nOvernight windows belong to the day they start. End time is exclusive; equal times mean a full day.").font(StillDesign.Typeface.note).foregroundStyle(Palette.muted).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }.onChange(of: model.policy.schedule) { _, _ in model.save() }
            Banner(title: "Runs in the local policy engine", detail: "Applies to new proxy requests, shared Mac filter decisions, and OpenBrick browser navigation. Browser resource rules refresh while open. Apple URL-filter datasets have delayed refreshes, so precise iPhone schedules are not connected or claimed.")
        }
    }
    var statusText: String {
        let schedule = model.policy.schedule
        guard schedule.enabled else { return "Off · settings are kept for later" }
        if schedule.weekdays.isEmpty { return "On · no days selected" }
        return schedule.active(at: model.clock) ? "On · active now" : "On · next window starts at \(Self.clockText(schedule.startMinute))"
    }
    static func clockText(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
    func timePicker(_ title: String, minute: Binding<Int>) -> some View {
        let date = Binding<Date>(
            get: { calendar.date(bySettingHour: minute.wrappedValue / 60, minute: minute.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: { let parts = calendar.dateComponents([.hour, .minute], from: $0); minute.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0) })
        return VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
            Eyebrow(title)
            DatePicker(title, selection: date, displayedComponents: .hourAndMinute).labelsHidden().environment(\.timeZone, zone)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CoverageView: View {
    var body: some View {
        VStack(spacing: 20) {
            Banner(title: "Verify native protection in Diagnostics", detail: "The private browser blocks its own requests. The local proxy covers explicitly routed clients. Installing or enabling an Apple extension requires a separate approval step.", color: Palette.amber)
            Card {
                Eyebrow("What’s covered")
                coverage("Mac · explicit proxy clients", "Available", "HTTP and HTTPS destination host filtering. No HTTPS page or image inspection.", Palette.pine)
                StillHairline()
                coverage("Other Mac apps", "Activation required", "The native socket filter needs signing and activation. When enabled, it checks supplied hosts or visible TLS SNI/HTTP Host. ECH, QUIC and unavailable metadata remain gaps.", Palette.amber)
                StillHairline()
                coverage("iPhone · Apple URL filter", "Device proof pending", "Matching Bloom/PIR artifacts and real encrypted service tests are included. Requires signing, service/relay onboarding and physical-device validation. Supported networking stacks only.", Palette.amber)
                StillHairline()
                coverage("Managed per-app VPN", "Not configured", "Requires managed apps and device management. No management profile is generated or installed by OpenBrick.", Palette.muted)
            }
            Card {
                Eyebrow("What encryption means")
                DetailRow(title: "A VPN does not decrypt HTTPS", detail: "Destination-based filtering cannot read encrypted app feeds, messages or images. Certificate pinning and device restrictions are respected.")
                DetailRow(title: "Selective image blur is not implemented", detail: "It would require accessible page pixels or app content. OpenBrick does not claim system-wide image recognition.")
            }
        }
    }
    func coverage(_ title: String, _ status: String, _ detail: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
            Text(title).font(StillDesign.Typeface.body).foregroundStyle(Palette.pine).fixedSize(horizontal: false, vertical: true)
            Text(status).font(StillDesign.Typeface.label).tracking(0.4).foregroundStyle(color)
            Text(detail).font(StillDesign.Typeface.note).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject var model: AppModel
    var showsSimulationControls: Bool { CommandLine.arguments.contains("--fixture-ui") || CommandLine.arguments.contains("--screenshots") }
    /// The category list's tone. No list is off, a check under way isn't known yet, and an update
    /// that failed needs you. A list that is loaded and verified is ink: true of the list, and
    /// not proof that anything was filtered.
    static func listTone(loaded: Bool, updating: Bool, message: String) -> Color {
        if !loaded { return StillDesign.Colour.off }
        if updating { return StillDesign.Colour.quiet }
        let text = message.lowercased()
        if text.contains("failed") { return StillDesign.Colour.attention }
        return StillDesign.Colour.ink
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Each part reports its own state. Nothing here turns on by itself.")
                .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
            PhysicalKeyCard(key: model.physicalUnlock)
            KeyRecoveryCard(key: model.physicalUnlock)
            NativeProtectionPanel(native: model.nativeProtection)
            DNSProtectionPanel(probe: model.dnsProbe)
            StillSection("Local proxy") {
                StillState(tone: model.proxyRunning ? StillDesign.Colour.ink : StillDesign.Colour.quiet, headline: model.proxyStatus,
                           detail: "Only an app you point at 127.0.0.1:18765 goes through it. It never changes Wi-Fi, DNS or system proxy settings.")
                StillActionRow(title: model.proxyRunning ? "Stop local proxy" : "Start local proxy") { model.proxyRunning ? model.stopProxy() : model.startProxy() }
                StillRow(label: "Device VPN", value: "Not installed")
            }
            StillSection("Category list") {
                StillState(tone: Self.listTone(loaded: model.pack != nil, updating: model.updating, message: model.updateMessage), headline: model.updateMessage)
                StillRow(label: "Entries", value: model.packCount.formatted())
                StillRow(label: "Source", value: "ShadowWhisperer / BlockLists")
                StillRow(label: "Revision", value: String(model.pack?.revision.prefix(12) ?? "unavailable"))
                StillRow(label: "Licence", value: "Unlicense")
                StillToggleRow(label: "Check daily while OpenBrick is open", isOn: Binding(get: { model.automaticUpdates }, set: { model.automaticUpdates = $0; model.save() }))
                StillActionRow(title: model.updating ? "Checking…" : "Check for updates now") { Task { await model.refresh() } }
                    .disabled(model.updating || model.pack == nil)
                StillNote("Updates fetch public lists from GitHub over HTTPS, from one fixed repository. They aren’t signed by OpenBrick. If an update fails or looks wrong, the last good list stays.")
            }
            if showsSimulationControls {
                // Fixture-only UI simulation; it would otherwise contradict real native status above.
                StillSection("Simulation") {
                    StillRow(label: "Apple filtering permission", value: model.permissionState)
                    StillActionRow(title: "Preview the permission-denied state") { model.permissionState = "Denied (simulation)" }
                    StillNote("Fixture builds only. You stay online if permission is unavailable or denied.")
                }
            }
        }
    }
}

struct PhysicalUnlockRoot: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var key: PhysicalUnlockCoordinator
    @AppStorage("still.onboarding.completed") private var onboardingCompleted = false
    @State private var showOnboarding = false
    #if os(iOS) && !STILL_APP_STORE_V1
    @ObservedObject private var nightTag = NightTagEntry.shared
    #endif
    var body: some View {
        root
            .onOpenURL { key.handle(url: $0, from: .openedLink) }
            #if os(iOS) && !STILL_APP_STORE_V1
            // The night tag (build 8): StartNightIntent, run by a Shortcuts NFC automation, asks for
            // tonight's set. It only tightens, through Tighten now's own checks. No URL involved.
            // `initial`: a request made before the root appeared (a cold launch) is taken too; it's
            // read after it's stored, so consuming it really clears it.
            .onChange(of: nightTag.request, initial: true) { _, _ in
                // Read the shared value, not the closure's copy: a second scene's handler finds it taken.
                guard nightTag.request != nil else { return }
                nightTag.consume()
                model.tighten.startNight(key: key)
                // Said where it shows whatever screen is up: started until when, or why not.
                if let message = model.tighten.message { model.notice = message }
            }
            #endif
            .onAppear {
                if !usesMediaRoot && !onboardingCompleted && model.nativeProtection.packaged && !CommandLine.arguments.contains("--screenshots") && !CommandLine.arguments.contains("--fixture-ui") { showOnboarding = true }
            }
            .sheet(isPresented: $showOnboarding, onDismiss: { onboardingCompleted = true }) {
                OnboardingView { onboardingCompleted = true; showOnboarding = false }
                    .environmentObject(model)
            }
            .sheet(isPresented: Binding(get: { key.isAwaitingKey }, set: { if !$0 { key.cancelPending() } })) {
                unlockPrompt
            }
    }
    /// The iPhone Shield build opens on the media filter's home (MediaHome.swift). The existing
    /// screens stay reachable from Settings › Advanced. The Mac and the everyday Still app are unchanged.
    private var usesMediaRoot: Bool {
        #if os(iOS)
        return MediaSurface.isRoot
        #else
        return false
        #endif
    }
    /// The media root asks for the key in its own style; everything else keeps the Palette prompt.
    @ViewBuilder private var unlockPrompt: some View {
        #if os(iOS)
        if usesMediaRoot { MediaUnlockPrompt(key: key) } else { PhysicalUnlockPrompt(key: key).preferredColorScheme(.light) }
        #else
        PhysicalUnlockPrompt(key: key).preferredColorScheme(.light)
        #endif
    }
    @ViewBuilder private var root: some View {
        #if os(iOS) && STILL_APP_STORE_V1
        // The App Store v1 build opens on the Screen Time lock (LockHome.swift) and has no route to
        // the media filter, the URL filter or the browser.
        LockRoot()
        #elseif os(iOS)
        if usesMediaRoot { MediaRoot() } else { RootView() }
        #else
        RootView()
        #endif
    }
}

/// Asks for the paired key: on the Mac, in first run, and when a new key is being checked. The
/// media root has its own prompt in the same style (MediaKey.swift).
struct PhysicalUnlockPrompt: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    @State private var showScanner = false
    #if os(iOS) && canImport(CoreNFC)
    @StateObject private var reader = NFCKeyReader()
    #endif
    var body: some View {
        // The actions sit at the foot of the sheet while everything fits. At the largest type
        // sizes the text outgrows the sheet, and the whole prompt scrolls so they stay reachable.
        GeometryReader { sheet in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Image(systemName: "key")
                        .font(.system(.title2, weight: .light))
                        .foregroundStyle(StillDesign.Colour.quiet)
                        .accessibilityHidden(true)
                    Text(key.isVerifyingPairing ? "Check your new key" : "Tap your key").stillDisplay()
                        .padding(.top, StillDesign.Space.unit * 2)
                    Text(key.message == PhysicalUnlockCoordinator.waitingMessage ? fallback : (key.message ?? fallback))
                        .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.ink)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
                    StillNote(limit)
                    Spacer(minLength: StillDesign.Space.section)
                    #if os(iOS) && canImport(CoreNFC)
                    Button("Read the NFC tag") { reader.read { url, source in Task { @MainActor in key.handle(url: url, from: source) } } }
                        .buttonStyle(StillPrimaryButtonStyle())
                    if !reader.message.isEmpty { StillNote(reader.message) }
                    #endif
                    #if canImport(AVFoundation) && (os(iOS) || os(macOS))
                    // A Mac has no NFC reader, so there the QR is the one way in and takes the primary place.
                    Button("Scan the QR code") { showScanner = true }
                        #if os(macOS)
                        .buttonStyle(StillPrimaryButtonStyle())
                        #else
                        .buttonStyle(StillLinkButtonStyle())
                        #endif
                    #endif
                    Button("Cancel", role: .cancel) { key.cancelPending() }.buttonStyle(StillLinkButtonStyle())
                }
                .padding(StillDesign.Space.margin)
                .frame(maxWidth: 430, alignment: .topLeading)
                .frame(maxWidth: .infinity, minHeight: sheet.size.height, alignment: .topLeading)
            }
        }
        #if os(macOS)
        .frame(minWidth: 320, idealWidth: 430, minHeight: 440)
        #endif
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        #if canImport(AVFoundation) && (os(iOS) || os(macOS))
        .sheet(isPresented: $showScanner) {
            VStack(spacing: 0) {
                QRScannerView { value, source in showScanner = false; if let url = URL(string: value) { key.handle(url: url, from: source) } }.frame(minWidth: 300, minHeight: 300)
                Button("Cancel") { showScanner = false }.buttonStyle(StillLinkButtonStyle()).padding(StillDesign.Space.unit * 2)
            }
            .background(StillDesign.Colour.paper.ignoresSafeArea())
        }
        #endif
    }
    private var fallback: String {
        #if os(iOS)
        return "Tap Read the NFC tag, then hold your key near the top of your phone, or scan its QR here."
        #else
        return "Scan the printed QR with this Mac’s camera."
        #endif
    }
    private var limit: String {
        #if os(iOS)
        return "Face ID and your passcode can’t stand in for it. That’s the point."
        #else
        return "Touch ID and your password can’t stand in for it. That’s the point."
        #endif
    }
}

/// The physical key: whether one is paired, making or replacing it, and the copy to print or
/// write to a tag. Pairing, checking and cancelling live in `PhysicalUnlockCoordinator`; this
/// view only calls them.
struct PhysicalKeyCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var key: PhysicalUnlockCoordinator
    @State private var showScanner = false
    #if os(iOS) && canImport(CoreNFC)
    @StateObject private var nfcWriter = NFCKeyWriter()
    #endif

    var body: some View {
        StillSection("Your key") {
            StillState(tone: key.configured ? StillDesign.Colour.ink : StillDesign.Colour.attention,
                       headline: key.configured ? "A key is paired with this device." : "No key is paired yet.",
                       detail: key.message ?? "Turning protection off, pausing it, releasing the lock-down and replacing the key all ask for it.")
            StillActionRow(title: key.configured ? "Replace the key" : "Make a key", needsKey: key.configured) { Task { await key.beginPairing() } }
                .disabled(key.isAwaitingKey)
            if key.isAwaitingKey {
                Banner(title: "Waiting for your key", detail: "Tap the NFC tag or scan its QR. Nothing else on this device can stand in for it.", color: StillDesign.Colour.attention)
                    .padding(.vertical, StillDesign.Space.unit * 2)
                #if canImport(AVFoundation) && (os(iOS) || os(macOS))
                StillActionRow(title: "Scan the QR code") { showScanner = true }
                #endif
            }
            if let url = key.pairingURL { newKey(url) }
            StillNote("The key works on this device only. Lock-down is a separate step on iPhone. Use it if OpenBrick can still be deleted.")
        }
        #if canImport(AVFoundation) && (os(iOS) || os(macOS))
        .sheet(isPresented: $showScanner) {
            VStack(spacing: 0) {
                QRScannerView { value, source in showScanner = false; if let url = URL(string: value) { model.handleUnlockURL(url, from: source) } }.frame(minWidth: 300, minHeight: 300)
                Button("Cancel") { showScanner = false }.buttonStyle(StillLinkButtonStyle()).padding(StillDesign.Space.unit * 2)
            }
            .background(StillDesign.Colour.paper.ignoresSafeArea())
        }
        #endif
        .sheet(isPresented: Binding(get: { key.isVerifyingPairing }, set: { if !$0 { key.cancelPending() } })) {
            PhysicalUnlockPrompt(key: key)
        }
    }

    /// The new key's QR, on a white plate so it scans and prints the same in light and dark.
    @ViewBuilder private func newKey(_ url: URL) -> some View {
        QRCodeView(url: url)
            .frame(width: 180, height: 180)
            .padding(StillDesign.Space.unit)
            .background(Color.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, StillDesign.Space.unit * 3)
            .accessibilityLabel("QR code for your new key")
        StillNote("Print it and keep it away from this device. The key is stored in the Keychain and is never shown as text.")
            .padding(.bottom, StillDesign.Space.unit * 2)
        StillHairline()
        StillActionRow(title: "Print the QR code") { printCode(url) }
        #if os(iOS) && canImport(CoreNFC)
        StillActionRow(title: "Write it to an NFC tag") { nfcWriter.write(url: url) }
        if !nfcWriter.message.isEmpty { StillNote(nfcWriter.message) }
        #endif
        // Rows, not a primary button: this section sits above Review activation in Diagnostics
        // and above Continue in first run, and each of those screens keeps one primary action.
        if key.pairingPending {
            StillActionRow(title: "Check the new key") { Task { await key.verifyPairing() } }
            StillActionRow(title: "Cancel the new key") { key.finishPairingDisplay() }
        } else {
            StillActionRow(title: "Hide the QR code") { key.finishPairingDisplay() }
        }
    }

    private func printCode(_ url: URL) {
        guard let image = QRCodeView(url: url).makeCGImage() else { return }
        #if canImport(UIKit)
        let printer = UIPrintInteractionController.shared
        printer.printingItem = UIImage(cgImage: image)
        printer.present(animated: true)
        #elseif canImport(AppKit)
        let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        view.image = NSImage(cgImage: image, size: view.bounds.size)
        NSPrintOperation(view: view).run()
        #endif
    }
}

struct QRCodeView: View {
    let url: URL
    var body: some View {
        #if canImport(UIKit)
        Image(uiImage: makeImage() ?? UIImage()).interpolation(.none).resizable().scaledToFit()
        #elseif canImport(AppKit)
        Image(nsImage: makeImage() ?? NSImage()).interpolation(.none).resizable().scaledToFit()
        #else
        Text("QR unavailable on this build")
        #endif
    }
    #if canImport(UIKit)
    private func makeImage() -> UIImage? { guard let cgImage = makeCGImage() else { return nil }; return UIImage(cgImage: cgImage) }
    #elseif canImport(AppKit)
    private func makeImage() -> NSImage? { guard let cgImage = makeCGImage() else { return nil }; return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)) }
    #endif
    func makeCGImage() -> CGImage? {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(url.absoluteString.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

/// The DNS check: is DNS reaching the filter's resolver? Shows resolver addresses only, the two
/// lookup timings, the last sample time and the latest drop marker.
struct DNSProtectionPanel: View {
    @ObservedObject var probe: DNSProtectionProbe
    /// `on` is kept for a filter that has been seen working. A resolver answering is not that.
    var toneColor: Color {
        switch probe.verdict { case .active: return StillDesign.Colour.ink; case .resolverNotFilter, .tailnetUnreachable: return StillDesign.Colour.attention; case .unknown: return StillDesign.Colour.quiet }
    }
    static func timing(_ ok: Bool, _ ms: Double?) -> String {
        guard ok else { return "Failed" }
        return ms.map { "\(Int($0.rounded())) ms" } ?? "Resolved"
    }
    var body: some View {
        StillSection("DNS check") {
            StillState(tone: toneColor, headline: probe.status, detail: probe.statusDetail, identifier: "dns-status")
                .onChange(of: probe.status) { _, status in AccessibilityNotification.Announcement(status).post() }
            if let sample = probe.latest {
                StillReadout(label: "Resolvers", text: sample.resolvers.isEmpty ? "Unavailable" : sample.resolvers.joined(separator: "\n"))
                    .accessibilityIdentifier("dns-resolvers")
                StillRow(label: "Tailnet lookup", value: Self.timing(sample.tailnetOK, sample.tailnetMs) + " · " + FilterDNS.tailnetCanary)
                    .accessibilityIdentifier("dns-tailnet")
                StillRow(label: "Public lookup", value: Self.timing(sample.publicOK, sample.publicMs) + " · " + FilterDNS.publicCanary)
                    .accessibilityIdentifier("dns-public")
                StillRow(label: "Last sample", value: sample.at.formatted(date: .abbreviated, time: .shortened))
                    .accessibilityIdentifier("dns-sample-time")
            }
            if let drop = probe.lastDrop {
                StillReadout(label: "Last drop · " + drop.at.formatted(date: .abbreviated, time: .shortened), text: drop.detail)
                    .accessibilityIdentifier("dns-last-drop")
            }
            StillActionRow(title: probe.busy ? "Checking…" : "Check now") { Task { await probe.run() } }
                .disabled(probe.busy).accessibilityIdentifier("dns-check-now")
            StillNote("Every 5 minutes while OpenBrick is open, it reads the system resolver list and times 2 lookups. That shows which resolver answered. It doesn't prove a filter checked your traffic, so this stays unverified until an operator sets up a canary the filter owns. Nothing is changed, and no other names are logged.")
        }
        .onAppear { probe.reloadLastDrop() }
    }
}

/// Apple's native filter: its state, the checks, turning it on and turning it off. Disable and
/// remove request the paired physical key before they reach NetworkExtension.
struct NativeProtectionPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var native: NativeProtection
    @State private var approval = false
    @State private var confirmRemoval = false
    @State private var copied = false
    enum Field { case server, token }
    @FocusState private var focus: Field?
    /// What the status sentence says, read from its words (NativeProtection.swift writes them).
    /// `verified` is a check that passed. `running` is on but not checked. `off` is turned off, or
    /// not OpenBrick's. `notStarted` is turned on but not running, which is expected until first use:
    /// it isn't off, and nothing says it filters. `unknown` is not read yet.
    enum Tone { case verified, needsYou, off, notStarted, running, unknown }
    static func tone(_ status: String) -> Tone {
        let text = status.lowercased()
        if ["couldn’t", "can’t", "didn’t", "needs", "waiting"].contains(where: text.contains) { return .needsYou }
        if text.contains("passed its check") { return .verified }
        if text.contains("is off") { return .off }
        if text.contains("not running") { return .notStarted }
        if ["is on.", "is running."].contains(where: text.contains) { return .running }
        return .unknown
    }
    static func colour(_ tone: Tone) -> Color {
        switch tone {
        case .verified: return StillDesign.Colour.on
        case .needsYou: return StillDesign.Colour.attention
        case .off: return StillDesign.Colour.off
        case .notStarted: return StillDesign.Colour.quiet
        case .running: return StillDesign.Colour.ink
        case .unknown: return StillDesign.Colour.quiet
        }
    }
    var tone: Tone { Self.tone(native.status) }
    var toneColor: Color { Self.colour(tone) }
    var dataset: PackagedURLDataset? { PackagedURLDataset.current }
    /// The filter's one name, as its own status sentences say it. The overview and Privacy use it too.
    static var filterName: String {
        #if os(iOS)
        return "URL filter"
        #else
        return "Mac filter"
        #endif
    }
    var title: String { Self.filterName }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StillSection(title) {
                StillState(tone: toneColor, headline: native.status, detail: native.busy ? "Working with Apple’s network settings…" : "", identifier: "native-status")
                    .onChange(of: native.status) { _, status in AccessibilityNotification.Announcement(status).post() }
                StillReadout(label: "Details", text: native.detail)
                if !native.activationReport.isEmpty { StillReadout(label: "Last activation attempt", text: native.activationReport) }
                StillActionRow(title: copied ? "Copied" : "Copy diagnostics") { copyToClipboard(diagnosticsText); copied = true }
                    .accessibilityHint("Copies status and details. The token is never included.")
                    .onChange(of: native.detail) { _, _ in copied = false }
            }
            if native.packaged {
                #if os(iOS)
                readiness
                connectionFields
                #endif
            } else {
                StillNote(appOnlyExplanation)
            }
            StillSection("Check", nested: true) { checkButtons }
            if native.packaged {
                Button("Review activation…") { focus = nil; approval = true }
                    .buttonStyle(StillPrimaryButtonStyle()).disabled(native.busy)
                    .padding(.top, StillDesign.Space.group)
            }
            StillSection("Turn off", nested: true) { rollbackButtons }
            StillNote(footnote)
        }
        .confirmationDialog(activationTitle, isPresented: $approval, titleVisibility: .visible) {
            Button("Enable OpenBrick filtering") { Task { await native.enable(policy: model.policy, pack: model.pack, using: model.physicalUnlock) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(activationMessage) }
        .confirmationDialog("Remove OpenBrick’s saved configuration?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove OpenBrick configuration", role: .destructive) { Task { await native.disable(remove: true, using: model.physicalUnlock) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Deletes only OpenBrick’s filter configuration and clears the token. Copy diagnostics first if you need them. Disable OpenBrick keeps the configuration.") }
    }
    @ViewBuilder var checkButtons: some View {
        StillActionRow(title: "Read status") { focus = nil; Task { await native.inspect() } }
            .disabled(native.busy)
        #if os(macOS)
        StillActionRow(title: "Probe Mac filter") { Task { await native.probeMac(policy: model.policy) } }
            .disabled(native.busy)
        #else
        StillActionRow(title: "Probe URL filter") { focus = nil; Task { await native.probeURLFilter(pack: model.pack, policy: model.policy) } }
            .disabled(native.busy)
        #endif
    }
    // Rollback stays available at all times, including while another operation is running.
    @ViewBuilder var rollbackButtons: some View {
        StillActionRow(title: "Disable OpenBrick", needsKey: true) { focus = nil; Task { await native.disable(using: model.physicalUnlock) } }
        StillActionRow(title: "Remove OpenBrick configuration", needsKey: true, destructive: true) { focus = nil; confirmRemoval = true }
    }
    var diagnosticsText: String {
        var text = "\(AppIdentity.displayName) diagnostics · \(Date().formatted(date: .abbreviated, time: .standard))\nStatus: \(native.status)\n\(native.detail)"
        if !native.activationReport.isEmpty { text += "\n\nLast activation attempt\n\(native.activationReport)" }
        return text
    }
    #if os(iOS)
    var tokenEntered: Bool { !native.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// A read-only preview of the activation gates so mismatches are visible before trying. Activation re-checks everything exactly.
    @ViewBuilder var readiness: some View {
        StillSection("Before you turn it on", nested: true) {
            if let dataset {
                readinessRow(dataset.matches(model.policy), "Rules match the prepared filter", "Your rules differ from this build’s dataset. Activation will stop at the policy check.")
                if !dataset.matches(model.policy) {
                    StillActionRow(title: "Review rules") { model.screen = .categories }
                }
                let freshness = URLDatasetFreshness.state(expiresAt: dataset.expiresAt, now: model.clock)
                readinessRow(freshness == .current, "Website list current until \(dataset.expiresAt?.formatted(date: .abbreviated, time: .omitted) ?? "")", freshness.readinessMessage ?? "")
                readinessRow(dataset.serverURL == native.server, "Service URL matches the prepared filter", "Service URL differs from the prepared filter\(dataset.serverURL.map { " (\($0))" } ?? "").")
            } else {
                readinessRow(false, "", "The bundled URL-filter manifest could not be read.")
            }
            readinessRow(tokenEntered, "Service token entered", "Enter the service token below.")
        }
    }
    func readinessRow(_ ok: Bool, _ good: String, _ bad: String) -> some View {
        StillRow(label: ok ? good : bad, value: ok ? "Ready" : "Needs you", tone: ok ? nil : StillDesign.Colour.attention)
    }
    @ViewBuilder var connectionFields: some View {
        StillSection("Service", nested: true) {
            StillField("PIR service URL") {
                TextField("https://… or an approved local development URL", text: $native.server)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.URL)
                    .submitLabel(.next).focused($focus, equals: .server).onSubmit { focus = .token }
                    .accessibilityLabel("PIR service URL")
            }
            StillField("Service token") {
                SecureField("Your existing service token", text: $native.token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done).focused($focus, equals: .token).onSubmit { focus = nil }
                    .accessibilityLabel("Service token")
            }
            StillNote("The token is kept in memory only and never saved to disk. Enter it again after you reopen OpenBrick. Disable and Remove clear it.")
        }
    }
    #endif
    var appOnlyExplanation: String {
        #if os(iOS)
        return "This is the everyday OpenBrick app. It never changes network settings. iPhone URL filtering is set up in the separate OpenBrick app."
        #else
        return "This app-only build cannot activate an extension. Use the signed Mac protection build to enable the Mac filter."
        #endif
    }
    var activationTitle: String {
        #if os(iOS)
        return "Enable OpenBrick’s URL filter?"
        #else
        return "Enable native OpenBrick filtering?"
        #endif
    }
    var activationMessage: String {
        #if os(iOS)
        return "Turns on the bundled Apple URL filter with the matching PIR service. iOS may ask for permission. If the service fails at first, requests are allowed so you stay connected. Roll back any time with Disable OpenBrick or Remove OpenBrick configuration. No removal lock is applied."
        #else
        return "Registers OpenBrick's bundled Apple system extension and enables its socket filter using your shared policy. This changes network filtering. Roll back with Disable OpenBrick or remove its configuration in System Settings. No removal lock is applied."
        #endif
    }
    var footnote: String {
        #if os(iOS)
        guard native.packaged else { return "OpenBrick never changes network settings. Disable and Remove act only on a configuration OpenBrick itself saved." }
        return "Nothing turns on automatically. Activation needs your confirmation and Apple’s permission prompt. No VPN, DNS or certificate changes. Disable OpenBrick turns off only OpenBrick’s filter; Remove deletes only its configuration."
        #else
        return "App-only builds cannot enable protection. Activation changes filtering settings only after your confirmation and Apple's permission dialog. No VPN, DNS or certificate changes. Disable OpenBrick turns off only its configuration; removal deletes that configuration. An installed Mac system extension can be removed later with the signed app or System Settings."
        #endif
    }
}

/// Screen Time lock-down (plan layer c). Shows FamilyControls authorization, an app picker, apply/
/// release controls, the accountability-partner guidance, and the protection-drop readout. All the
/// gates and framework calls live in `ScreenTimeLockdown`; this view only calls its explicit actions.
struct LockdownView: View {
    @EnvironmentObject var model: AppModel
    var body: some View { LockdownPanel(lockdown: model.lockdown) }
}

struct LockdownPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var lockdown: ScreenTimeLockdown
    @State private var showPicker = false
    @State private var showMediaPicker = false
    @State private var confirmRelease = false
    /// Screen Time access, read from the words of its sentence (ScreenTimeLockdown.swift writes
    /// them). Not allowed needs you. Allowed is ink: true, and not a shield that is on. Not asked
    /// yet, not on this device and not known are quiet.
    static func accessTone(_ summary: String) -> Color {
        let text = summary.lowercased()
        if ["isn’t allowed", "wasn’t allowed"].contains(where: text.contains) { return StillDesign.Colour.attention }
        if text.contains("can’t tell") { return StillDesign.Colour.quiet }
        if text.contains("is allowed") { return StillDesign.Colour.ink }
        return StillDesign.Colour.quiet
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StillToneMark(colour: lockdown.locked ? StillDesign.Colour.ink : StillDesign.Colour.quiet)
                .padding(.bottom, StillDesign.Space.unit * 2)
            Text(lockdown.locked ? "Lock-down is on." : "Lock-down is off.").stillDisplay()
            Text(lockdown.locked
                 ? (lockdown.limitAdultWebsites ? "Adult websites are blocked, the apps you chose are shielded, and apps can’t be deleted." : "The apps you chose are shielded and can’t be deleted.")
                 : "While it’s on, adult websites are blocked, the apps you choose are shielded, and apps can’t be deleted.")
                .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
            #if os(macOS)
            // Desktop parity: what the Mac filter build enforces comes first; the iPhone's lock-down follows.
            MacTightenSection(tighten: model.tighten, key: model.physicalUnlock)  // Tighten.swift
            MacAppsSection(tighten: model.tighten, watcher: model.macApps)  // MacAppWatcher.swift
            StrictHoursSection(tighten: model.tighten, key: model.physicalUnlock)  // F4 (Tighten.swift)
            MacTamperSection(monitor: model.macHeartbeat, tighten: model.tighten, native: model.nativeProtection)  // MacHeartbeatMonitor.swift
            #endif
            StillSection("Screen Time access") {
                StillState(tone: Self.accessTone(lockdown.authorizationSummary), headline: lockdown.authorizationSummary, detail: lockdown.statusDetail, identifier: "lockdown-status")
                if lockdown.available {
                    StillActionRow(title: "Allow Screen Time access") { Task { await lockdown.requestAuthorization() } }
                        .disabled(lockdown.busy).accessibilityIdentifier("lockdown-authorize")
                } else {
                    StillNote("Lock-down runs on iPhone. This Mac build shows the plan but can’t shield apps or block deletion.")
                }
            }
            StillSection("Websites") {
                StillToggleRow(label: "Block adult websites", isOn: Binding(
                    get: { lockdown.limitAdultWebsites },
                    set: { lockdown.limitAdultWebsites = $0; lockdown.saveWebsiteFilterChoice() }))
                    // Switching it on while locked is free (#136); off is a release, which needs the key.
                    .disabled(!lockdown.available || lockdown.busy || (lockdown.locked && lockdown.limitAdultWebsites))
                    .accessibilityIdentifier("lockdown-websites")
                StillNote(lockdown.locked
                          ? (lockdown.limitAdultWebsites ? "Release the lock-down with your key to switch this off."
                                                         : "Switching it on is free while locked. Switching it off later needs your key.")
                          : "Uses Apple’s adult-website filter in Safari and in-app browsers. It keeps working when Tailscale or your PC is off. It can’t clear pages a tab already loaded, or content inside sites it allows.")
            }
            // Build 4: an install block for the lock-down itself, off by default.
            StillSection("New apps") {
                StillToggleRow(label: "Block new apps while locked", isOn: Binding(
                    get: { lockdown.blockAppInstalls },
                    set: { lockdown.blockAppInstalls = $0; lockdown.saveAppInstallChoice() }))
                    // Switching it on while locked is free; off is a release, which needs the key.
                    .disabled(!lockdown.available || lockdown.busy || (lockdown.locked && lockdown.blockAppInstalls))
                    .accessibilityIdentifier("lockdown-app-installs")
                StillNote(lockdown.blockAppInstalls
                          ? "OpenBrick asks iOS to block new installs while locked. Your key lifts that for 2 minutes. Letting them in again needs a release with your key."
                          : "Off by default. When it’s on, OpenBrick asks iOS to block new installs while locked, so a new browser, VPN or app is harder to add to get round it. Your key lifts that for 2 minutes.")
                if lockdown.locked && lockdown.blockAppInstalls {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        if let until = lockdown.appInstallOpenUntil, until > context.date {
                            StillNote("OpenBrick’s install block is lifted until \(until.formatted(date: .omitted, time: .shortened)). A tighten or strict hours still blocks installs.")
                                .accessibilityIdentifier("app-install-open")
                        } else {
                            StillActionRow(title: "Install an app…", needsKey: true) { Task { await lockdown.allowAppInstall(using: model.physicalUnlock) } }
                                .disabled(lockdown.busy || model.physicalUnlock.isAwaitingKey)
                                .accessibilityIdentifier("lockdown-install-app")
                        }
                    }
                }
            }
            StillSection("X and Instagram") {
                StillRow(label: "Media apps", value: lockdown.mediaSummary)
                #if canImport(FamilyControls) && os(iOS)
                StillActionRow(title: "Choose media apps") { showMediaPicker = true }
                    // While locked, adding is free and removing needs the key (#136).
                    .disabled(!lockdown.available || lockdown.busy)
                    .accessibilityIdentifier("lockdown-media-pick")
                    .familyActivityPicker(isPresented: $showMediaPicker, selection: $lockdown.mediaSelection)
                    .onChange(of: showMediaPicker) { _, presented in if !presented { lockdown.saveMediaSelection() } }
                #endif
                StillToggleRow(label: "Lock them while the media filter isn’t working", isOn: Binding(
                    get: { lockdown.mediaGateEnabled },
                    set: { lockdown.mediaGateEnabled = $0; lockdown.saveMediaGateChoice() }))
                    // Turning it on while locked is free (#136); off needs the key.
                    .disabled(!lockdown.available || lockdown.busy || (lockdown.locked && lockdown.mediaGateEnabled))
                    .accessibilityIdentifier("lockdown-media-gate")
                StillRow(label: "Now", value: lockdown.mediaGateStatus)
                StillNote("Choose X and Instagram. While the lock-down is on, they stay locked unless your media filter passed a live check in the last \(MediaAppGate.freshForWords). If Tailscale is turned off or the certificate removed, they lock when that check runs out, a couple of minutes later.")
            }
            StillSection("Apps") {
                StillRow(label: "Chosen", value: lockdown.selectionSummary)
                #if canImport(FamilyControls) && os(iOS)
                StillActionRow(title: "Choose apps and categories") { showPicker = true }
                    // While locked, adding is free and removing needs the key (#136).
                    .disabled(!lockdown.available || lockdown.busy)
                    .accessibilityIdentifier("lockdown-pick")
                    .familyActivityPicker(isPresented: $showPicker, selection: $lockdown.selection)
                    .onChange(of: showPicker) { _, presented in if !presented { lockdown.saveSelection() } }
                #endif
                StillNote(lockdown.locked ? "Adding apps is free while locked. Removing one needs your key." : "Pick single apps, such as X, Instagram or YouTube, or whole categories.")
            }
            #if !os(macOS)
            StrictHoursSection(tighten: model.tighten, key: model.physicalUnlock)  // F4 (Tighten.swift)
            #endif
            if lockdown.locked {
                StillSection("Release") {
                    StillActionRow(title: "Release lock-down…", needsKey: true, destructive: true) { confirmRelease = true }
                        .disabled(lockdown.busy).accessibilityIdentifier("lockdown-release")
                    StillNote("Releasing asks for your key.")
                }
            } else {
                Button("Apply lock-down") { lockdown.applyLockdown(using: model.physicalUnlock) }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .disabled(!lockdown.available || lockdown.busy)
                    .accessibilityIdentifier("lockdown-apply")
                    .padding(.top, StillDesign.Space.section)
                StillNote("Applying needs a paired key and Screen Time access. Releasing asks for the key.")
            }
            if lockdown.available && (lockdown.locked || model.tighten.active() != nil || model.tighten.file.strict != nil) {
                // iOS blocks deleting every app or none, so X and Instagram need this too (AppDeletionWindow).
                StillSection("Deleting an app") {
                    // Redrawn every few seconds, so the note goes when the window ends.
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        if let until = lockdown.appDeletionOpenUntil, until > context.date {
                            StillNote("Any app can be deleted until \(until.formatted(date: .omitted, time: .shortened)). Then deleting is blocked again.")
                                .accessibilityIdentifier("app-deletion-open")
                        } else {
                            StillActionRow(title: "Delete an app…", needsKey: true) { Task { await lockdown.allowAppDeletion(using: model.physicalUnlock) } }
                                .disabled(lockdown.busy).accessibilityIdentifier("app-deletion-allow")
                            StillNote("Your key lets you delete apps for 2 minutes, OpenBrick included. Deleting OpenBrick would end its locks.")
                        }
                    }
                }
            }
            PasscodeVaultSection(vault: model.passcodeVault)
            StillSection("Someone to hold the passcode") {
                Text("Instead of your key, someone you trust can choose the Screen Time passcode and keep it. If they do, note who.")
                    .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.ink)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
                StillField("Passcode holder") {
                    TextField("Who holds your Screen Time passcode?", text: $lockdown.partnerLabel)
                        .onSubmit { lockdown.savePartnerLabel() }
                        .accessibilityIdentifier("lockdown-partner")
                }
                StillNote("Stopping VPN and DNS from being switched off needs a supervised device (Apple Configurator). OpenBrick doesn’t do that yet.")
            }
            StillSection("When the shield dropped") {
                if lockdown.drops.isEmpty {
                    StillNote("Nothing yet. When OpenBrick has to put the shield back, it records a line here.")
                        .accessibilityIdentifier("lockdown-drops-empty")
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lockdown.drops.prefix(8)) { drop in
                            StillReadout(label: drop.at.formatted(date: .abbreviated, time: .shortened), text: drop.detail)
                        }
                    }.accessibilityIdentifier("lockdown-drops")
                }
                StillActionRow(title: "Reload this list") { lockdown.reloadDrops() }
            }
        }
        .onAppear { lockdown.refreshAuthorization(); lockdown.reloadDrops() }
        .confirmationDialog("Release the lock-down?", isPresented: $confirmRelease, titleVisibility: .visible) {
            Button("Release lock-down", role: .destructive) { Task { await lockdown.releaseLockdown(using: model.physicalUnlock) } }
            Button("Keep it on", role: .cancel) {}
        } message: { Text("Your key starts a 10-minute wait. Then OpenBrick will stop shielding your chosen apps, stop blocking adult websites and allow apps to be deleted.") }
    }
}

struct LabView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("These are reserved .test names, so nothing is visited. The same engine that filters real traffic decides each one against your current rules.")
                .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
            StillSection("Results") {
                if model.results.isEmpty { StillNote("No results yet.").padding(.bottom, StillDesign.Space.unit * 2) }
                ForEach(model.results) { result in
                    VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                        HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit * 2) {
                            Text(result.title).foregroundStyle(StillDesign.Colour.ink).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: StillDesign.Space.unit)
                            Text(result.decision.action.rawValue.capitalized).foregroundStyle(result.decision.action == .block ? StillDesign.Colour.ink : StillDesign.Colour.quiet)
                        }.font(StillDesign.Typeface.body)
                        Text("\(result.host) · \(result.decision.source)").font(StillDesign.Typeface.readout).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, StillDesign.Space.unit * 1.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { StillHairline() }
                    .accessibilityElement(children: .combine)
                }
                StillActionRow(title: "Run the checks") { model.runLab() }
                StillNote("Network relay tests run separately, from the command line.")
            }
            StillSection("On-device model") {
                StillReadout(label: "Last answer", text: model.modelResult)
                StillActionRow(title: "Ask about new.fixture.test") { Task { await model.advisory() } }
                    .disabled(!model.policy.localModelEnabled)
                StillNote(model.policy.localModelEnabled ? "An uncertain or refused answer stays unknown. The model’s advice never changes what’s filtered." : "Turn on on-device AI advice in Categories to use this check. The model’s advice never changes what’s filtered.")
            }
        }
    }
}

struct PrivacyView: View {
    @EnvironmentObject var model: AppModel
    /// What the local rules are doing. Not loaded comes first: with no category list there is
    /// nothing to run, so having no pause set must never read as rules that are running.
    enum Rules { case notLoaded, paused, running }
    static func rules(loaded: Bool, paused: Bool) -> Rules {
        if !loaded { return .notLoaded }
        return paused ? .paused : .running
    }
    var rules: Rules { Self.rules(loaded: model.rulesLoaded, paused: model.recoveryActive) }
    var headline: String {
        switch rules {
        case .notLoaded: return "Your rules aren’t loaded."
        case .paused: return "Local rules are paused."
        case .running: return "Local rules are running."
        }
    }
    var tone: Color {
        switch rules {
        case .notLoaded: return StillDesign.Colour.off
        case .paused: return StillDesign.Colour.attention
        case .running: return StillDesign.Colour.ink
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StillToneMark(colour: tone)
                .padding(.bottom, StillDesign.Space.unit * 2)
            Text(headline).stillDisplay()
            if rules == .notLoaded {
                Text("The category list didn’t load, so OpenBrick can’t match sites against your rules on this device. Diagnostics shows the list’s state.")
                    .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
                // The headline is about the list. A pause that is set as well keeps its own line.
                if model.recoveryActive {
                    StillState(tone: StillDesign.Colour.attention, headline: "A pause is set as well.")
                        .padding(.top, StillDesign.Space.unit * 2)
                }
            }
            Text("A pause lasts 5 minutes and allows everything, including sites you’ve blocked yourself. It ends on its own.")
                .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
            Button { if model.recoveryActive { model.resume() } else { Task { await model.pause() } } } label: {
                HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit) {
                    Text(model.recoveryActive ? "Resume local rules" : "Pause for 5 minutes")
                    if !model.recoveryActive { StillKeyGlyph() }
                }
            }
            .buttonStyle(StillPrimaryButtonStyle())
            .padding(.top, StillDesign.Space.unit * 4)
            StillNote("Pausing asks for your key. Resuming doesn’t.")
            StillSection("Other ways to stop") {
                StillActionRow(title: "Stop local proxy") { model.stopProxy() }
                    .disabled(!model.proxyRunning)
                if AppIdentity.isShield {
                    Button { model.screen = .diagnostics } label: { StillRow(label: "Turn off the URL filter", value: "In Diagnostics", accessory: "chevron.right") }
                        .buttonStyle(StillRowButtonStyle())
                }
                StillNote("The \(NativeProtectionPanel.filterName) is separate. If you turned it on, turn it off with Disable OpenBrick in Diagnostics, or in Settings. If you pointed an app at the local proxy, put that app’s own settings back before you quit OpenBrick.")
            }
            StillSection("What stays on this device") {
                fact("No browsing history", "OpenBrick keeps your preferences, any exceptions you add and the public category lists. It keeps no request logs, screenshots or analytics, and uses no cloud classifier.")
                fact("On-device AI, only if you turn it on", "Apple’s on-device model gets the spelling of 1 host in a fresh session. It never gets page text, pictures, cookies or your history.")
                fact("List updates are the only downloads", "GitHub sees your IP address and the list requests, not the sites you visit. You can turn updates off in Diagnostics.")
            }
        }
    }
    func fact(_ title: String, _ detail: String) -> some View {
        DetailRow(title: title, detail: detail)
            .padding(.vertical, StillDesign.Space.unit * 1.5)
            .overlay(alignment: .bottom) { StillHairline() }
    }
}

/// One-line summaries for the overview. They observe their own models so the rows stay current.
struct NativeStatusSummary: View {
    @ObservedObject var native: NativeProtection
    var body: some View { StillRow(label: NativeProtectionPanel.filterName, value: native.status, accessory: "chevron.right") }
}

struct LockdownStatusSummary: View {
    @ObservedObject var lockdown: ScreenTimeLockdown
    var body: some View { StillRow(label: "Lock-down", value: lockdown.locked ? "On" : "Off", accessory: "chevron.right") }
}
