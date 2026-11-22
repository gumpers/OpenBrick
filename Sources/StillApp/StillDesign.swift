import SwiftUI

/// OpenBrick's app tokens, "open sky" (docs/design/DIRECTION.md, mockup A2): a white canvas, soft
/// wash cards, near-black ink and one brick accent. The accent is brand only. Protection state is
/// carried by the status colours together with a shape or a word, never by colour alone.
enum StillDesign {
    enum Colour {
        /// The page. (`paper` is its older name; both stay so older screens keep compiling.)
        static let paper = adaptive(light: 0xFFFFFF, dark: 0x0F1117)
        static let canvas = paper
        static let ink = adaptive(light: 0x16161B, dark: 0xF3F1EC)
        /// Secondary text: the line under a headline, row values. 9.0:1 light, 9.3:1 dark.
        static let quiet = adaptive(light: 0x4A4852, dark: 0xB7B4BF)
        /// Tertiary text: section labels, a row's sub-line. 5.5:1 light, 5.7:1 dark.
        static let faint = adaptive(light: 0x6A6772, dark: 0x8E8B97)
        static let rule = adaptive(light: 0xE6E2DA, dark: 0x262A34)
        /// Cards, fields and sheets' inner rows.
        static let surface = adaptive(light: 0xF5F3EE, dark: 0x191C25)
        static let wash = surface
        /// A selected row inside a sheet, and rows on a sheet in dark mode.
        static let wash2 = adaptive(light: 0xEFECE5, dark: 0x20242E)
        /// The secondary button's fill and the icon button behind a glyph.
        static let pill = adaptive(light: 0xEEECE6, dark: 0x242833)
        /// Sheets: white in light, lifted from the page in dark.
        static let sheet = adaptive(light: 0xFFFFFF, dark: 0x191C25)
        /// Brand only: the mark, the key, the wall. In dark mode it sits beside the `off` hue,
        /// so it is never used for a fill or a label that could read as a state.
        static let accent = adaptive(light: 0xB0432A, dark: 0xF0896B)
        static let brick = accent
        /// The primary action's fill and the text on it.
        static let action = ink
        static let onAction = paper
        /// Status only: seen working (a check that passed).
        static let on = adaptive(light: 0x1C7347, dark: 0x5FD39A)
        /// Status only: the person has a step to take.
        static let attention = adaptive(light: 0x8A5608, dark: 0xF2B65A)
        /// Status only: not running.
        static let off = adaptive(light: 0xB12A1F, dark: 0xFF8A80)
        /// The chip behind an `attention` or `off` word.
        static let attentionWash = adaptive(light: 0xFBF0DC, dark: 0x3A2E16)
        static let offWash = adaptive(light: 0xFBE4E1, dark: 0x3D1E1C)

        static func adaptive(light: UInt32, dark: UInt32) -> Color {
            #if os(iOS)
            return Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
            #else
            return Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(rgb: dark) : NSColor(rgb: light) })
            #endif
        }
    }

    /// The soft tints behind a row's icon. Each pairs a background with an icon colour that keeps
    /// at least 4.9:1 on it (docs/design/contrast-check.py). Decoration, never a state.
    enum Tint: CaseIterable {
        case sky, mint, lilac, butter, peach
        var background: Color {
            switch self {
            case .sky: return Colour.adaptive(light: 0xDCE9FF, dark: 0x1E2C4A)
            case .mint: return Colour.adaptive(light: 0xD8F1E1, dark: 0x173527)
            case .lilac: return Colour.adaptive(light: 0xE9E1FF, dark: 0x2B2542)
            case .butter: return Colour.adaptive(light: 0xFFF0BF, dark: 0x3A3218)
            case .peach: return Colour.adaptive(light: 0xFFE1CF, dark: 0x3D2619)
            }
        }
        var foreground: Color {
            switch self {
            case .sky: return Colour.adaptive(light: 0x2D5FB3, dark: 0x9DBEFF)
            case .mint: return Colour.adaptive(light: 0x1C7347, dark: 0x7FD9A8)
            case .lilac: return Colour.adaptive(light: 0x5B3FB8, dark: 0xC2B0FF)
            case .butter: return Colour.adaptive(light: 0x7A5A06, dark: 0xF2D27A)
            case .peach: return Colour.adaptive(light: 0xA0441E, dark: 0xF7A983)
            }
        }
    }

    /// Rounded system type for headings, buttons and labels; the plain system face for reading.
    /// Text styles keep Dynamic Type. The families are chosen here and nowhere else.
    enum Typeface {
        static let display = Font.system(.largeTitle, design: .rounded).weight(.semibold)
        /// At accessibility sizes the display steps down rather than wrapping into four lines.
        static let displayAccessible = Font.system(.title2, design: .rounded).weight(.semibold)
        /// A large figure, such as "7 of 9" or a countdown.
        static let figure = Font.system(.largeTitle, design: .rounded).weight(.semibold).monospacedDigit()
        /// The wordmark, sheet titles and short titles.
        static let title = Font.system(.title3, design: .rounded).weight(.semibold)
        /// The state of one section on a screen that has several.
        static let statement = Font.system(.title3, design: .rounded).weight(.semibold)
        /// The one short line under a headline.
        static let lede = Font.system(.title3)
        static let body = Font.system(.body)
        static let label = Font.system(.footnote, design: .rounded).weight(.semibold)
        /// Buttons.
        static let action = Font.system(.body, design: .rounded).weight(.semibold)
        /// Notes under the main text.
        static let note = Font.system(.subheadline)
        /// Counts, times and step numbers.
        static let figures = Font.system(.subheadline).monospacedDigit()
        /// Host names and other literal text.
        static let code = Font.system(.callout, design: .monospaced)
        /// What the system reported, word for word.
        static let readout = Font.system(.footnote, design: .monospaced)
    }

    enum Space {
        static let unit: CGFloat = 8
        static let margin: CGFloat = 20
        static let section: CGFloat = 32
        /// Between the groups inside one section, so they read as parts of it.
        static let group: CGFloat = 24
        static let row: CGFloat = 52
        /// A row inside a card, and the primary button's height.
        static let cardRow: CGFloat = 56
        static let hairline: CGFloat = 0.5
    }

    /// Continuous corners. Buttons are pills (`Capsule`), so they have no token here.
    enum Radius {
        static let plate: CGFloat = 4
        static let surface: CGFloat = 8
        /// A row's icon badge.
        static let badge: CGFloat = 12
        /// Wash cards.
        static let card: CGFloat = 22
        /// The scene band and the key stage.
        static let stage: CGFloat = 28
    }

    /// One curve, ease-out, and every effect has a reduce-motion fallback (an instant swap or a
    /// plain cross-fade, chosen where it is used).
    enum Motion {
        static let standard = Animation.easeOut(duration: 0.2)
        /// Between onboarding steps: content slides 24 pt and fades.
        static let step = Animation.easeOut(duration: 0.24)
        /// One brick falling into place; bricks in a row start 80 ms apart.
        static let brick = Animation.easeOut(duration: BrickWallMotion.brickDrop)
        static let brickStagger: Double = BrickWallMotion.brickStagger
        /// The sky changing between day and night.
        static let sky = BrickWallMotion.sky
        /// A press shows at once and fades on release, so a quick tap is never missed.
        static func press(_ pressed: Bool) -> Animation? { pressed ? nil : standard }
    }
}

// MARK: - Components shared by the media screens

/// A rounded semibold headline set tight, stepping down at accessibility sizes.
struct StillDisplay: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View {
        content
            .font(size.isAccessibilitySize ? StillDesign.Typeface.displayAccessible : StillDesign.Typeface.display)
            .tracking(size.isAccessibilitySize ? 0 : -1)
            .foregroundStyle(StillDesign.Colour.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func stillDisplay() -> some View { modifier(StillDisplay()) }

    /// Names a view for tests only when there is a name to give. An empty identifier is not set.
    @ViewBuilder func stillIdentifier(_ identifier: String?) -> some View {
        if let identifier, !identifier.isEmpty { accessibilityIdentifier(identifier) } else { self }
    }
}

/// The one filled action on a screen: an ink pill, 56 pt tall, with a visible disabled state and restrained pressed feedback.
struct StillPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StillPrimaryButtonBody(label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct StillPrimaryButtonBody<Label: View>: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: Label
    let pressed: Bool
    var body: some View {
        label
            .font(StillDesign.Typeface.action)
            .multilineTextAlignment(.center)
            .foregroundStyle(enabled ? StillDesign.Colour.onAction : StillDesign.Colour.quiet)
            .padding(.horizontal, StillDesign.Space.unit * 3)
            .padding(.vertical, StillDesign.Space.unit * 1.5)
            .frame(maxWidth: .infinity, minHeight: StillDesign.Space.cardRow)
            .background(enabled ? StillDesign.Colour.action : StillDesign.Colour.rule)
            // A pill at one line. Wrapped titles at large text sizes keep the same corner instead of an oval.
            .clipShape(RoundedRectangle(cornerRadius: StillDesign.Space.cardRow / 2, style: .continuous))
            .opacity(pressed ? 0.72 : 1)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : StillDesign.Motion.press(pressed), value: pressed)
    }
}

/// A soft filled pill for a task beside the primary action, such as "tighten more" or "scan QR instead".
struct StillSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StillSecondaryButtonBody(label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct StillSecondaryButtonBody<Label: View>: View {
    @Environment(\.isEnabled) private var enabled
    let label: Label
    let pressed: Bool
    var body: some View {
        label
            .font(StillDesign.Typeface.action)
            .multilineTextAlignment(.center)
            .foregroundStyle(enabled ? StillDesign.Colour.ink : StillDesign.Colour.quiet)
            .padding(.horizontal, StillDesign.Space.unit * 2.5)
            .padding(.vertical, StillDesign.Space.unit * 1.5)
            .frame(maxWidth: .infinity, minHeight: StillDesign.Space.cardRow)
            .background(pressed ? StillDesign.Colour.wash2 : StillDesign.Colour.pill)
            .clipShape(RoundedRectangle(cornerRadius: StillDesign.Space.cardRow / 2, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// The quiet way out of a screen ("skip", "cancel", "end early"): rounded semibold text, never a
/// second filled button and never underlined.
struct StillLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StillLinkLabel(label: configuration.label, pressed: configuration.isPressed)
    }
}

/// With Button Shapes on (Settings › Accessibility), the link is underlined so it reads as a button.
private struct StillLinkLabel<Label: View>: View {
    @Environment(\.accessibilityShowButtonShapes) private var showShapes
    let label: Label
    let pressed: Bool
    var body: some View {
        label
            .font(StillDesign.Typeface.action)
            .underline(showShapes, color: StillDesign.Colour.quiet)
            .foregroundStyle(StillDesign.Colour.quiet)
            .opacity(pressed ? 0.45 : 1)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// A 0.5 pt rule.
struct StillHairline: View {
    var body: some View {
        Rectangle().fill(StillDesign.Colour.rule).frame(height: StillDesign.Space.hairline).accessibilityHidden(true)
    }
}

/// Sentence-case section label. No all-caps eyebrows.
struct StillSectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(StillDesign.Typeface.label)
            .tracking(0.4)
            .foregroundStyle(StillDesign.Colour.quiet)
            .padding(.bottom, StillDesign.Space.unit)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Marks a value that needs the physical key to change.
struct StillKeyGlyph: View {
    var body: some View {
        Image(systemName: "key.horizontal")
            .font(StillDesign.Typeface.note.weight(.light))
            .foregroundStyle(StillDesign.Colour.quiet)
            .accessibilityLabel("Needs your key")
    }
}

/// A 52 pt hairline row: label on the left, value in `quiet` on the right. At large sizes the
/// value moves under the label instead of truncating.
struct StillRow: View {
    let label: String
    let value: String
    /// A status colour for the value. Only used when the value is itself a status that needs you.
    var tone: Color? = nil
    var needsKey = false
    /// An SF Symbol after the value, such as a chevron for rows that open something.
    var accessory: String? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit * 2) {
                labelText
                Spacer(minLength: StillDesign.Space.unit * 2)
                valueView
            }
            VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                labelText
                valueView
            }
        }
        .font(StillDesign.Typeface.body)
        .padding(.vertical, StillDesign.Space.unit * 1.5)
        .frame(maxWidth: .infinity, minHeight: StillDesign.Space.row, alignment: .leading)
        .overlay(alignment: .bottom) { StillHairline() }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityHint(Text(verbatim: needsKey ? "Changing this needs your key." : ""))
    }

    private var labelText: some View {
        Text(label).foregroundStyle(StillDesign.Colour.ink).fixedSize(horizontal: false, vertical: true)
    }

    private var valueView: some View {
        HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit) {
            if needsKey { StillKeyGlyph() }
            Text(value).monospacedDigit().foregroundStyle(tone ?? StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
            if let accessory {
                Image(systemName: accessory).font(StillDesign.Typeface.note.weight(.light)).foregroundStyle(StillDesign.Colour.quiet).accessibilityHidden(true)
            }
        }
    }
}

/// Pressed rows darken to `rule`; nothing else moves.
struct StillRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? StillDesign.Colour.rule : Color.clear)
            .animation(StillDesign.Motion.press(configuration.isPressed), value: configuration.isPressed)
    }
}

// MARK: - Components shared by the tool screens (set-up, lock-down, first run)

/// A 10 pt dot in a status colour. Colour never carries the meaning alone: the sentence beside
/// it says the same thing.
struct StillToneMark: View {
    let colour: Color
    var body: some View {
        Circle().fill(colour).frame(width: 10, height: 10).accessibilityHidden(true)
    }
}

/// A labelled group under a hairline, 40 pt below whatever came before. No box. A group that
/// belongs to the section above it is `nested` and sits 24 pt below instead.
struct StillSection<Content: View>: View {
    let title: String
    let nested: Bool
    let content: Content
    init(_ title: String, nested: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.nested = nested
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StillSectionLabel(title)
            StillHairline()
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, nested ? StillDesign.Space.group : StillDesign.Space.section)
    }
}

/// What one section is doing right now: a tone mark, one sentence, and the reason under it.
struct StillState: View {
    let tone: Color
    let headline: String
    var detail = ""
    /// Accessibility identifier for the headline. The detail gets the same with `-detail` added.
    var identifier: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
            StillToneMark(colour: tone).padding(.bottom, StillDesign.Space.unit / 2)
            Text(headline)
                .font(StillDesign.Typeface.statement)
                .foregroundStyle(StillDesign.Colour.ink)
                .fixedSize(horizontal: false, vertical: true)
                .stillIdentifier(identifier)
            if !detail.isEmpty {
                Text(detail)
                    .font(StillDesign.Typeface.body)
                    .foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .stillIdentifier(identifier.map { $0 + "-detail" })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, StillDesign.Space.unit * 2.5)
        .overlay(alignment: .bottom) { StillHairline() }
    }
}

/// An action as a hairline row. Shows the key when the action needs it, and `off` when it turns
/// something off for good.
struct StillActionRow: View {
    let title: String
    var needsKey = false
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            StillActionRowLabel(title: title, needsKey: needsKey, destructive: destructive)
        }
        .buttonStyle(StillRowButtonStyle())
    }
}

private struct StillActionRowLabel: View {
    @Environment(\.isEnabled) private var enabled
    let title: String
    let needsKey: Bool
    let destructive: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit * 2) {
            Text(title)
                .foregroundStyle(enabled ? (destructive ? StillDesign.Colour.off : StillDesign.Colour.ink) : StillDesign.Colour.quiet)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: StillDesign.Space.unit)
            if needsKey { StillKeyGlyph() }
        }
        .font(StillDesign.Typeface.action)
        .padding(.vertical, StillDesign.Space.unit * 1.5)
        .frame(maxWidth: .infinity, minHeight: StillDesign.Space.row, alignment: .leading)
        .overlay(alignment: .bottom) { StillHairline() }
        .contentShape(Rectangle())
    }
}

/// An on-or-off setting as a hairline row, so it sits with the rows around it: the label, the
/// word On or Off, and a square switch. It is a `Toggle`, and to VoiceOver, Switch Control and
/// the keyboard it reads as the system switch.
struct StillToggleRow: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(label, isOn: $isOn)
            .toggleStyle(StillToggleStyle())
            .accessibilityRepresentation { Toggle(label, isOn: $isOn).toggleStyle(.switch) }
    }
}

/// The row is the target, on a tap, a click or the space bar. Used through `StillToggleRow`,
/// which gives it the system switch's accessibility.
private struct StillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .center, spacing: StillDesign.Space.unit * 2) {
                configuration.label
                    .foregroundStyle(StillDesign.Colour.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: StillDesign.Space.unit)
                Text(configuration.isOn ? "On" : "Off").foregroundStyle(StillDesign.Colour.quiet)
                StillSwitchMark(isOn: configuration.isOn)
            }
            .font(StillDesign.Typeface.body)
            .padding(.vertical, StillDesign.Space.unit * 1.5)
            .frame(maxWidth: .infinity, minHeight: StillDesign.Space.row, alignment: .leading)
            .overlay(alignment: .bottom) { StillHairline() }
            .contentShape(Rectangle())
        }
        .buttonStyle(StillRowButtonStyle())
    }
}

/// A switch inside a card row: whatever label it is given, then the pill switch. To VoiceOver,
/// Switch Control and the keyboard it is the system switch.
struct StillSwitch<Label: View>: View {
    @Binding var isOn: Bool
    let accessibilityName: String
    /// Read after the value, e.g. "needs your key" when the key holds the switch.
    let accessibilityHint: String?
    let label: Label
    init(_ accessibilityName: String, isOn: Binding<Bool>, accessibilityHint: String? = nil, @ViewBuilder label: () -> Label) {
        self.accessibilityName = accessibilityName
        self.accessibilityHint = accessibilityHint
        self._isOn = isOn
        self.label = label()
    }
    var body: some View {
        Toggle(isOn: $isOn) { label }
            .toggleStyle(StillPillToggleStyle())
            .accessibilityRepresentation {
                Toggle(accessibilityName, isOn: $isOn).toggleStyle(.switch)
                    .accessibilityHint(accessibilityHint.map { Text($0) } ?? Text(""))
            }
    }
}

private struct StillPillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { StillPillToggleBody(configuration: configuration) }
}

/// A disabled switch still says on or off at full contrast: a switch that is on but held by the
/// key must never read as off (docs/BRAND.md, status). Only its label goes quiet; the key glyph
/// beside it says why it can't change.
private struct StillPillToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: StillDesign.Space.unit) {
                configuration.label.foregroundStyle(isEnabled ? StillDesign.Colour.ink : StillDesign.Colour.quiet)
                    .frame(maxWidth: .infinity, alignment: .leading)
                StillSwitchMark(isOn: configuration.isOn)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(StillUndimmedButtonStyle())
    }
}

/// A plain button style that leaves the disabled look to its label, so the system doesn't fade it.
/// Enabled, it still dims while pressed.
private struct StillUndimmedButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(isEnabled && configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    /// Reads a new result line aloud to VoiceOver as soon as it appears.
    func stillAnnounces(_ message: String?) -> some View {
        onChange(of: message) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }
}

/// A pill switch, 48 by 28 pt. Off: an outlined track in `faint` with a `faint` thumb on the left
/// (5.5:1 on white, 5.7:1 on the dark page). On: the track fills with ink and a paper thumb sits on
/// the right. The word beside it says the same thing, so the state never rests on position or
/// colour alone.
private struct StillSwitchMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOn: Bool
    var body: some View {
        Capsule()
            .fill(isOn ? StillDesign.Colour.ink : StillDesign.Colour.wash2)
            .overlay { if !isOn { Capsule().strokeBorder(StillDesign.Colour.faint, lineWidth: 1.5) } }
            .frame(width: StillDesign.Space.unit * 6, height: 28)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? StillDesign.Colour.paper : StillDesign.Colour.faint)
                    .frame(width: isOn ? 24 : 18, height: isOn ? 24 : 18)
                    .padding(isOn ? 2 : 5)
            }
            .animation(reduceMotion ? nil : StillDesign.Motion.standard, value: isOn)
            .accessibilityHidden(true)
    }
}

/// Text the system reported, shown as it came and selectable so it can be copied into a report.
struct StillReadout: View {
    let label: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
            Text(label)
                .font(StillDesign.Typeface.label)
                .tracking(0.4)
                .foregroundStyle(StillDesign.Colour.quiet)
            Text(text)
                .font(StillDesign.Typeface.readout)
                .foregroundStyle(StillDesign.Colour.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, StillDesign.Space.unit * 2)
        .overlay(alignment: .bottom) { StillHairline() }
        .accessibilityElement(children: .combine)
    }
}

/// A limit or a reason, in `quiet` under the thing it explains.
struct StillNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(StillDesign.Typeface.note)
            .foregroundStyle(StillDesign.Colour.quiet)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, StillDesign.Space.unit * 2)
    }
}

/// A labelled text field on a single line, ruled underneath. No box.
struct StillField<Field: View>: View {
    let label: String
    let field: Field
    init(_ label: String, @ViewBuilder field: () -> Field) {
        self.label = label
        self.field = field()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(StillDesign.Typeface.label)
                .tracking(0.4)
                .foregroundStyle(StillDesign.Colour.quiet)
            field
                .textFieldStyle(.plain)
                .font(StillDesign.Typeface.body)
                .foregroundStyle(StillDesign.Colour.ink)
                .frame(minHeight: 44)
        }
        .padding(.top, StillDesign.Space.unit * 2)
        .overlay(alignment: .bottom) { Rectangle().fill(StillDesign.Colour.quiet).frame(height: 1).accessibilityHidden(true) }
    }
}

// MARK: - Open-sky components (docs/design/mockups/variant-a2.html)

/// A soft wash card holding rows. Rows inside are separated with `StillInsetHairline`.
struct StillCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(StillDesign.Colour.wash, in: RoundedRectangle(cornerRadius: StillDesign.Radius.card, style: .continuous))
    }
}

/// The hairline between two rows of a card, inset past the icon badge.
struct StillInsetHairline: View {
    var inset: CGFloat = 56
    var body: some View { StillHairline().padding(.leading, inset) }
}

/// A rounded square in a soft tint with an SF Symbol in the tint's ink. Decoration only.
struct StillBadge: View {
    let symbol: String
    let tint: StillDesign.Tint
    var body: some View {
        Image(systemName: symbol)
            .font(.system(.subheadline).weight(.semibold))
            .foregroundStyle(tint.foreground)
            .frame(width: 36, height: 36)
            .background(tint.background, in: RoundedRectangle(cornerRadius: StillDesign.Radius.badge, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A card row: a badge, the label, the value, and the key glyph and chevron when they apply. At
/// large sizes the value moves under the label. Wrap it in a Button for rows that open something.
struct StillCardRow: View {
    let label: String
    var value: String = ""
    var symbol: String? = nil
    var tint: StillDesign.Tint = .sky
    /// `attention` or `on` when the value is itself a status; nil otherwise.
    var tone: Color? = nil
    var needsKey = false
    var opens = false

    var body: some View {
        HStack(spacing: StillDesign.Space.unit * 1.5) {
            if let symbol { StillBadge(symbol: symbol, tint: tint) }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit) {
                    labelText
                    Spacer(minLength: StillDesign.Space.unit)
                    valueText
                }
                VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                    labelText
                    valueText
                }
            }
            if needsKey { StillKeyGlyph() }
            if opens {
                Image(systemName: "chevron.right")
                    .font(StillDesign.Typeface.note.weight(.semibold))
                    .foregroundStyle(StillDesign.Colour.faint)
                    .accessibilityHidden(true)
            }
        }
        .font(StillDesign.Typeface.body)
        .padding(.horizontal, StillDesign.Space.unit * 1.5)
        .padding(.vertical, StillDesign.Space.unit)
        .frame(maxWidth: .infinity, minHeight: StillDesign.Space.cardRow, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityHint(Text(verbatim: needsKey ? "Needs your key." : ""))
    }

    private var labelText: some View {
        Text(label).foregroundStyle(StillDesign.Colour.ink).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var valueText: some View {
        if !value.isEmpty {
            Text(value)
                .font(StillDesign.Typeface.body.weight(tone == nil ? .regular : .semibold))
                .monospacedDigit()
                .foregroundStyle(tone ?? StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The small status chip above a headline: a glyph and a word. The glyph's shape says the same as
/// its colour (filled dot for true, half dot for a step to take, ring for off), so colour never
/// carries the state alone.
struct StillStatusChip: View {
    enum Kind { case ink, attention, off, on }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(spacing: StillDesign.Space.unit) {
            glyph.frame(width: 10, height: 10)
            Text(text).font(StillDesign.Typeface.label).foregroundStyle(foreground)
        }
        .padding(.horizontal, StillDesign.Space.unit * 1.5)
        .padding(.vertical, StillDesign.Space.unit * 0.75)
        .background(background, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    fileprivate var foreground: Color {
        switch kind {
        case .ink: return StillDesign.Colour.ink
        case .attention: return StillDesign.Colour.attention
        case .off: return StillDesign.Colour.off
        case .on: return StillDesign.Colour.on
        }
    }
    private var background: Color {
        switch kind {
        case .ink, .on: return StillDesign.Colour.wash
        case .attention: return StillDesign.Colour.attentionWash
        case .off: return StillDesign.Colour.offWash
        }
    }
    private var glyph: some View { Glyph(kind: kind) }

    /// The shape alone, for lists that put the word elsewhere: filled dot (true or seen working), half
    /// dot (a step to take), ring (off or open).
    struct Glyph: View {
        let kind: Kind
        var body: some View {
            let colour = StillStatusChip(kind: kind, text: "").foreground
            Group {
                switch kind {
                case .ink, .on: Circle().fill(colour)
                case .attention:
                    Circle().strokeBorder(colour, lineWidth: 1.5)
                        .overlay(alignment: .leading) { Rectangle().fill(colour).frame(width: 5) }
                        .clipShape(Circle())
                case .off: Circle().strokeBorder(colour, lineWidth: 2)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// One choice in a list of radios: a soft row, a ring that fills when chosen, the name and an
/// optional short note. To VoiceOver it's a button with the selected trait.
struct StillChoiceRow: View {
    let title: String
    var note: String = ""
    let selected: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: StillDesign.Space.unit * 1.5) {
                Circle()
                    .strokeBorder(selected ? StillDesign.Colour.ink : StillDesign.Colour.faint, lineWidth: selected ? 7 : 2)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                // At accessibility sizes the note goes under the name instead of crowding it.
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) { titleText; noteText }
                    Spacer(minLength: 0)
                } else {
                    titleText
                    Spacer(minLength: StillDesign.Space.unit)
                    noteText.multilineTextAlignment(.trailing)
                }
            }
            .padding(.horizontal, StillDesign.Space.unit * 2)
            .padding(.vertical, StillDesign.Space.unit)
            .frame(maxWidth: .infinity, minHeight: StillDesign.Space.cardRow, alignment: .leading)
            .background(selected ? StillDesign.Colour.wash2 : StillDesign.Colour.wash,
                        in: RoundedRectangle(cornerRadius: StillDesign.Radius.card - 4, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: StillDesign.Radius.card - 4, style: .continuous).strokeBorder(StillDesign.Colour.ink, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var titleText: some View {
        Text(title).font(StillDesign.Typeface.body.weight(.medium)).foregroundStyle(StillDesign.Colour.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var noteText: some View {
        if !note.isEmpty { Text(note).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint) }
    }
}

/// A pill among equal choices, such as how long to tighten for: ink when chosen.
struct StillChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(StillDesign.Typeface.body.weight(.medium))
                .foregroundStyle(selected ? StillDesign.Colour.onAction : StillDesign.Colour.ink)
                .padding(.horizontal, StillDesign.Space.unit * 2)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? StillDesign.Colour.ink : StillDesign.Colour.pill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A sheet's page: a scrolling body with the actions pinned under it, on the sheet colour.
struct StillSheetPage<Content: View, Actions: View>: View {
    let content: Content
    let actions: Actions
    init(@ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.content = content()
        self.actions = actions()
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.top, StillDesign.Space.group)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: StillDesign.Space.unit) { actions }
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.vertical, StillDesign.Space.unit * 1.5)
                .background(StillDesign.Colour.sheet)
        }
        .background(StillDesign.Colour.sheet.ignoresSafeArea())
    }
}

/// A compact ink pill inside a row, such as "make one" or "add". Still a 44 pt target.
struct StillMiniButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StillMiniButtonBody(label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct StillMiniButtonBody<Label: View>: View {
    @Environment(\.isEnabled) private var enabled
    let label: Label
    let pressed: Bool
    var body: some View {
        label
            .font(StillDesign.Typeface.label)
            .foregroundStyle(enabled ? StillDesign.Colour.onAction : StillDesign.Colour.quiet)
            .padding(.horizontal, StillDesign.Space.unit * 2)
            .padding(.vertical, StillDesign.Space.unit / 2)
            .frame(minWidth: 44, minHeight: 44)
            .background(enabled ? StillDesign.Colour.action : StillDesign.Colour.rule, in: Capsule())
            .opacity(pressed ? 0.72 : 1)
            .contentShape(Rectangle())
            .animation(StillDesign.Motion.press(pressed), value: pressed)
    }
}

/// A round 44 pt button holding one glyph: back, settings. Give it an accessibility label.
struct StillIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StillIconButtonBody(label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct StillIconButtonBody<Label: View>: View {
    /// 44 pt at the default size, growing with Dynamic Type so the glyph stays inside the circle.
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 44
    let label: Label
    let pressed: Bool
    var body: some View {
        label
            .font(.system(.body).weight(.semibold))
            .foregroundStyle(StillDesign.Colour.ink)
            .frame(width: max(side, 44), height: max(side, 44))
            .background(pressed ? StillDesign.Colour.wash2 : StillDesign.Colour.pill, in: Circle())
            .contentShape(Circle())
            .animation(StillDesign.Motion.press(pressed), value: pressed)
    }
}

/// Lays its children out left to right and wraps to a new line when the next one won't fit, such
/// as the short chips on the welcome screen. Each line is as tall as its tallest child.
struct StillFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        // An unbounded proposal gets the widest row back, never an infinite width.
        let widest = rows.map(\.width).max() ?? 0
        let width = proposal.width.map { $0.isFinite ? $0 : widest } ?? widest
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

#if os(iOS)
private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#else
private extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#endif

/// OpenBrick's mark: four bricks in two offset courses, cut out of a brick-coloured rounded square.
/// Built from native shapes; no reference art.
struct OpenBrickMark: View {
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
            let scale = side / 28
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: origin.x + x * scale, y: origin.y + y * scale, width: w * scale, height: h * scale)
            }
            context.fill(Path(roundedRect: rect(0, 0, 28, 28), cornerRadius: 8.5 * scale, style: .continuous), with: .color(StillDesign.Colour.accent))
            for brick in [rect(5, 8, 8.5, 5), rect(14.5, 8, 8.5, 5), rect(5, 15, 3.75, 5), rect(9.75, 15, 8.5, 5), rect(19.25, 15, 3.75, 5)] {
                context.fill(Path(roundedRect: brick, cornerRadius: 1.3 * scale, style: .continuous), with: .color(StillDesign.Colour.paper))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The two things a key can be, drawn as plain diagrams: an NFC tag you supply and a printed QR.
/// These are schematics, not pictures of a product. The accent is decorative and never a state.
struct OpenBrickKeyFigure: View {
    var body: some View {
        HStack(alignment: .top, spacing: StillDesign.Space.unit * 2) {
            item("NFC tag") {
                ZStack {
                    Circle().strokeBorder(StillDesign.Colour.ink, lineWidth: 1.5)
                    Circle().strokeBorder(StillDesign.Colour.quiet, lineWidth: 1).padding(9)
                    Circle().strokeBorder(StillDesign.Colour.quiet, lineWidth: 1).padding(15)
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(StillDesign.Colour.accent).frame(width: 10, height: 10)
                }
                .frame(width: 64, height: 64)
            }
            item("Printed QR") {
                RoundedRectangle(cornerRadius: StillDesign.Radius.plate, style: .continuous)
                    .strokeBorder(StillDesign.Colour.ink, lineWidth: 1.5)
                    .overlay(alignment: .top) {
                        Image(systemName: "qrcode").font(.system(size: 30, weight: .regular)).foregroundStyle(StillDesign.Colour.ink).padding(.top, 9)
                    }
                    .overlay(alignment: .bottom) {
                        Capsule().fill(StillDesign.Colour.accent).frame(width: 18, height: 2).padding(.bottom, 8)
                    }
                    .frame(width: 52, height: 64)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func item<Drawing: View>(_ caption: String, @ViewBuilder drawing: () -> Drawing) -> some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            drawing().frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            Text(caption).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
        }
        .padding(StillDesign.Space.unit * 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StillDesign.Colour.surface, in: RoundedRectangle(cornerRadius: StillDesign.Radius.surface, style: .continuous))
    }
}
