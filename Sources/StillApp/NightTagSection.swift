import SwiftUI
import StillCore

// Build 8, the night tag (StillCore NightTag). Any NFC sticker,
// through a Shortcuts personal automation (NFC, then OpenBrick's "start tonight's set" action,
// StartNightIntent). Starting a set only tightens, so it's free and needs no key. One entry point:
// the strict hours screen.

#if os(iOS) && !STILL_APP_STORE_V1
struct NightTagSection: View {
    @ObservedObject var tighten: TightenController

    private var setName: String { TightenCopy.choice(NightTag.preset(strict: tighten.file.strict)) }

    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
            StillSectionLabel("night tag").padding(.top, StillDesign.Space.unit)
            Text("keep any NFC sticker by your bed. from \(HomeCopy.clock(NightTag.eveningHour * 60)), tapping it should start \(setName) until \(HomeCopy.clock(TightenLength.morningHour * 60)). free, no key. ending early still needs your key.")
                .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("night-tag.about")
            Text("to set it up, in Shortcuts: automation, new, NFC, scan the sticker, run immediately. then add openbrick's start tonight's set. the phone may need to be unlocked. not tried on a phone yet.")
                .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("night-tag.steps")
        }
    }
}
#endif
