import SwiftUI

/// First run for the protection build: what OpenBrick does, the key, then the filter. Each step
/// uses the same controls as Diagnostics, so nothing is set up here that can't be seen there.
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    let finish: () -> Void
    @State private var step = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Step \(step + 1) of 3")
                    .font(StillDesign.Typeface.figures).foregroundStyle(StillDesign.Colour.quiet)
                    .padding(.bottom, StillDesign.Space.unit * 2)
                switch step {
                case 0:
                    Text("OpenBrick filters the sites you choose.").stillDisplay()
                    prose("The rules are matched on this device. The \(NativeProtectionPanel.filterName) reaches further than OpenBrick’s own browser, but only as far as Apple’s APIs allow.")
                    prose("Next you’ll make a key, then turn the filter on. Apple will ask you to approve it.", quiet: true)
                case 1:
                    Text("Make your key").stillDisplay()
                    prose("The key is a printed QR code or an NFC tag. Turning protection off asks for it, so keep it somewhere you’d have to go and fetch.")
                    prose("Check the copy works before you go on.", quiet: true)
                    PhysicalKeyCard(key: model.physicalUnlock)
                default:
                    Text("Turn the filter on").stillDisplay()
                    prose("Read the status, then choose Review activation. Apple will ask for permission to add OpenBrick’s filter.")
                    #if os(iOS)
                    prose("This development build also needs its matching service details.", quiet: true)
                    #endif
                    NativeProtectionPanel(native: model.nativeProtection)
                    // Setup ends on the protection check, so what's still open is plain before Finish.
                    StillSection("Protection check") {
                        ProtectionCheckSection(opens: [.key, .lockdown, .passcode]) { fix in
                            switch fix {
                            case .key: step = 1
                            default: model.screen = .lockdown; finish()
                            }
                        }
                        .padding(.top, StillDesign.Space.unit * 2)
                    }
                }
                if step < 2 {
                    Button("Continue") { step += 1 }
                        .buttonStyle(StillPrimaryButtonStyle())
                        .disabled(step == 1 && !model.physicalUnlock.configured)
                        .padding(.top, StillDesign.Space.section)
                } else {
                    // Review activation, in the panel above, is this step's one primary action.
                    Button("Finish") { finish() }
                        .buttonStyle(StillLinkButtonStyle())
                        .padding(.top, StillDesign.Space.group)
                }
                if step == 1 && !model.physicalUnlock.configured {
                    StillNote("Make a key and check it before you go on.")
                }
                if step > 0 { Button("Back") { step -= 1 }.buttonStyle(StillLinkButtonStyle()) }
            }
            .padding(StillDesign.Space.margin).frame(maxWidth: 620, alignment: .leading)
        }
        .frame(minWidth: 320, minHeight: 440)
        .background(StillDesign.Colour.paper.ignoresSafeArea())
    }

    private func prose(_ text: String, quiet: Bool = false) -> some View {
        Text(text)
            .font(StillDesign.Typeface.body)
            .foregroundStyle(quiet ? StillDesign.Colour.quiet : StillDesign.Colour.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, StillDesign.Space.unit * 2)
    }
}
