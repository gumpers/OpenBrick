import SwiftUI
import StillCore

#if STILL_DEVELOPER_TOOLS
/// Every open-sky component on one scrolling page, for simulator screenshots and review:
/// `--fixture-ui --screen "Media gallery"`. Debug builds only (STILL_DEVELOPER_TOOLS), and only a fixture launch reaches it. It shows sample
/// values and changes nothing.
struct DesignGallery: View {
    @State private var sampleToggle = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.group) {
                HStack(spacing: StillDesign.Space.unit) {
                    OpenBrickMark().frame(width: 28, height: 28)
                    Text("openbrick").font(StillDesign.Typeface.title)
                    Spacer()
                    Button {} label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(StillIconButtonStyle())
                        .accessibilityLabel("settings")
                }
                ForEach(Self.scenes, id: \.name) { sample in
                    VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                        OpenBrickScene(mood: sample.mood, wall: sample.wall, bird: sample.bird)
                            .frame(height: 180)
                            .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                        Text(sample.name).font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
                    }
                }
                HStack(spacing: StillDesign.Space.unit) {
                    StillStatusChip(kind: .ink, text: "locked")
                    StillStatusChip(kind: .attention, text: "1 step left")
                    StillStatusChip(kind: .off, text: "off")
                }
                Text("all locked.").stillDisplay()
                Text("only your key loosens it.").font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                Button {} label: { Label("tighten now", systemImage: "bolt") }.buttonStyle(StillPrimaryButtonStyle())
                Button("tighten more") {}.buttonStyle(StillSecondaryButtonStyle())
                Button("skip") {}.buttonStyle(StillLinkButtonStyle())
                StillCard {
                    StillCardRow(label: "strict hours", value: "10 pm–6 am", symbol: "moon", tint: .lilac, opens: true)
                    StillInsetHairline()
                    StillCardRow(label: "key", value: "tag + spare", symbol: "key.horizontal", tint: .butter, opens: true)
                    StillInsetHairline()
                    StillCardRow(label: "check", value: "7 of 9", symbol: "checkmark", tint: .mint, tone: StillDesign.Colour.attention, opens: true)
                    StillInsetHairline()
                    StillCardRow(label: "end early", symbol: "key.horizontal", tint: .peach, needsKey: true, opens: true)
                }
                StillCard {
                    HStack {
                        StillCardRow(label: "spare key", symbol: "key.horizontal", tint: .butter)
                        Button("add") {}.buttonStyle(StillMiniButtonStyle()).padding(.trailing, StillDesign.Space.unit * 1.5)
                    }
                }
                StillToggleRow(label: "adult websites", isOn: $sampleToggle)
                HStack {
                    OpenBrickKeyTag().frame(width: 120, height: 132)
                    Spacer()
                }
                .padding(StillDesign.Space.unit * 2)
                .background(StillDesign.Tint.butter.background, in: RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                HStack(spacing: StillDesign.Space.unit) {
                    ForEach(StillDesign.Tint.allCases, id: \.self) { tint in StillBadge(symbol: "key.horizontal", tint: tint) }
                }
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
    }

    private struct Sample { let name: String; let mood: OpenBrickScene.Mood; let wall: OpenBrickScene.Wall; var bird = false }
    private static let scenes = [
        Sample(name: "day · complete · bird", mood: .day, wall: .complete, bird: true),
        Sample(name: "day · gap", mood: .day, wall: .gap),
        Sample(name: "night · complete", mood: .night, wall: .complete),
        Sample(name: "gold · tightened", mood: .gold, wall: .tightened),
        Sample(name: "day · lifted", mood: .day, wall: .lifted),
        Sample(name: "dawn · pile", mood: .dawn, wall: .pile),
        Sample(name: "grey · broken", mood: .grey, wall: .broken),
    ]
}

/// The brick-wall component in every state and style, on one screen, for simulator screenshots and
/// review: `--fixture-ui --screen "Media gallery" --fixture-state brick-wall`. Debug builds only.
struct BrickWallGallery: View {
    private static let scenes: [(name: String, state: BrickWallState)] = [
        ("day", .day), ("dusk", .dusk), ("night", .night),
        ("gap · 1", .gap(1)), ("gap · 3", .gap(3)), ("key", .withKey),
    ]
    private static let columns = [GridItem(.flexible(), spacing: StillDesign.Space.unit * 1.5), GridItem(.flexible())]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 2) {
                Text("brick wall").font(StillDesign.Typeface.title).foregroundStyle(StillDesign.Colour.ink)
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                    ForEach(Self.scenes, id: \.name) { sample in
                        VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                            BrickWallView(sample.state)
                                .aspectRatio(350.0 / 190.0, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.surface, style: .continuous))
                            Text(sample.name).font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: StillDesign.Space.unit * 2) {
                    BrickWallView(.day, style: .wall)
                    BrickWallView(.gap(2), style: .wall)
                    BrickWallView(.withKey, style: .wall)
                }
                .frame(height: 52)
                Text("wall alone · whole, 2 missing, with key").font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
                VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                    HStack(spacing: StillDesign.Space.unit) {
                        BrickWallView(.day, style: .glyph, label: "").brickWallFrame(.inline(.body))
                        Text("all locked").font(.body)
                    }
                    HStack(spacing: StillDesign.Space.unit) {
                        BrickWallView(.gap(1), style: .glyph, label: "").brickWallFrame(.inline(.body))
                        Text("1 step left").font(.body)
                    }
                    HStack(spacing: StillDesign.Space.unit) {
                        BrickWallView(.day, style: .glyph, label: "").brickWallFrame(.inline(.title3))
                        Text("strict until 6:00 am").font(.title3)
                    }
                    .foregroundStyle(StillDesign.Colour.quiet)
                }
                .foregroundStyle(StillDesign.Colour.ink)
                Text("glyph · one colour, sized to its line of text").font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.vertical, StillDesign.Space.unit * 2)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
    }
}

/// The scene in frames of other shapes, to show what the crop keeps: `--fixture-state brick-wall-frames`.
/// Debug builds only.
struct BrickWallFramesGallery: View {
    private static let cycle: [BrickWallState.Sky] = [.night, .day, .dusk, .gold, .dawn, .grey]
    @State private var skyIndex = 0

    var body: some View {
        let sky = Self.cycle[skyIndex]
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                Text("brick wall · frames").font(StillDesign.Typeface.title).foregroundStyle(StillDesign.Colour.ink)
                BrickWallView(BrickWallState(sky: sky)).brickWallFrame(.band)
                    .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                HStack {
                    Text("band · \(sky.rawValue)").font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
                    Spacer()
                    Button("next sky") { skyIndex = (skyIndex + 1) % Self.cycle.count }
                        .buttonStyle(StillLinkButtonStyle())
                }
                BrickWallView(.day).frame(height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                Text("100 pt strip · day").font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
                HStack(spacing: StillDesign.Space.unit * 1.5) {
                    ForEach([BrickWallState.withKey, .night, .gap(1)], id: \.self) { state in
                        BrickWallView(state)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.card, style: .continuous))
                    }
                }
                Text("square · key, night, gap").font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.faint)
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.vertical, StillDesign.Space.unit * 2)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
    }
}

/// The moment-of-choice shield as the extension draws it (StillShieldConfiguration.swift), for review:
/// `--fixture-ui --screen "Media gallery" --fixture-state shield`. An app-drawn approximation of
/// Apple's layout, from the same StillCore content. Debug builds only.
struct ShieldPreview: View {
    var body: some View {
        let content = ShieldContent.make(reason: CommitmentReason("I want my evenings back."))
        VStack(spacing: StillDesign.Space.unit * 1.5) {
            Spacer()
            OpenBrickMark().frame(width: 72, height: 72).padding(.bottom, StillDesign.Space.unit)
            Text(content.title).font(.title2.weight(.semibold)).foregroundStyle(StillDesign.Colour.ink).multilineTextAlignment(.center)
            Text(content.subtitle).font(.body).foregroundStyle(StillDesign.Colour.quiet).multilineTextAlignment(.center)
            Spacer()
            Button(content.closeTitle) {}.buttonStyle(StillPrimaryButtonStyle())
        }
        .padding(.horizontal, StillDesign.Space.margin * 2)
        .padding(.bottom, StillDesign.Space.section)
        .background(StillDesign.Colour.wash.ignoresSafeArea())
    }
}
#endif
