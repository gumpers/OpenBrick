#if os(iOS)
import SwiftUI
import StillCore
import UIKit

// The physical key in the media filter's own style (docs/BRAND.md). It uses PR #1's pairing and
// unlock logic unchanged (PhysicalUnlockCoordinator). Only the presentation is new. Strings are in docs/COPY.md.

/// The pairing body for onboarding step 2 and Settings › Key. The step's primary button (make,
/// check or continue) lives in MediaStepActions. This view shows the key itself and the ways to copy it.
struct MediaKeyPairing: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    /// First run: there's no old key, so the note about it is left out.
    var firstKey = false
    #if canImport(CoreNFC)
    @StateObject private var writer = NFCKeyWriter()
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let url = key.pairingURL, key.pairingPending {
                MediaProse("copy it one or both ways, then test the copy, not this screen.")
                MediaKeyCode(url: url)
                    .padding(.top, StillDesign.Space.unit * 3)
                // Two equal ways to copy the key. Checking the copy stays the screen's one filled action.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: StillDesign.Space.unit) { copyActions(url) }
                    VStack(spacing: StillDesign.Space.unit) { copyActions(url) }
                }
                .padding(.top, StillDesign.Space.unit * 3)
                #if canImport(CoreNFC)
                if !writer.message.isEmpty { MediaProse(writer.message, quiet: true) }
                #endif
                MediaProse(firstKey ? "the code is never shown as text." : "your old key keeps working until the new one is tested. the code is never shown as text.", quiet: true)
            } else {
                VStack(spacing: 0) {
                    StillHairline()
                    StillRow(label: "Key", value: key.configured ? "Paired" : "Not paired",
                             tone: key.configured ? nil : StillDesign.Colour.attention)
                }
                .padding(.top, StillDesign.Space.unit * 3)
            }
            if let message = key.message, !key.pairingPending {
                MediaProse(message, quiet: true)
            }
        }
        .sheet(isPresented: Binding(get: { key.isVerifyingPairing }, set: { if !$0 { key.cancelPending() } })) {
            MediaUnlockPrompt(key: key, title: "test your new key",
                              detail: "tap read NFC tag and hold the tag you wrote near the top of your phone, or scan the QR you printed.")
        }
    }

    @ViewBuilder private func copyActions(_ url: URL) -> some View {
        #if canImport(CoreNFC)
        Button { writer.write(url: url) } label: {
            Label("write NFC tag", systemImage: "wave.3.right")
        }
        .buttonStyle(StillSecondaryButtonStyle())
        #endif
        Button { MediaKeyCode.print(url) } label: {
            Label("print QR", systemImage: "printer")
        }
        .buttonStyle(StillSecondaryButtonStyle())
    }
}

/// The QR on a plain white plate. Scanners need the contrast, so it stays white in dark mode,
/// like the printed card it stands for.
struct MediaKeyCode: View {
    let url: URL
    var body: some View {
        QRCodeView(url: url)
            .frame(width: 184, height: 184)
            .padding(StillDesign.Space.unit * 2)
            .background(Color.white, in: RoundedRectangle(cornerRadius: StillDesign.Radius.plate, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: StillDesign.Radius.plate, style: .continuous).strokeBorder(StillDesign.Colour.rule, lineWidth: 1))
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Your key as a QR code")
    }

    static func print(_ url: URL) {
        guard let image = QRCodeView(url: url).makeCGImage() else { return }
        let printer = UIPrintInteractionController.shared
        printer.printingItem = UIImage(cgImage: image)
        printer.present(animated: true)
    }
}

/// Asks for the paired key (or a newly written one): open sky, mockup A2. The key is drawn at the
/// top, the words scroll, and the actions stay at the foot of the sheet at every detent and text size.
struct MediaUnlockPrompt: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    var title = "tap your key"
    var detail = "tap read NFC tag, then hold your key near the top of your phone, or scan its QR here."
    @State private var scanning = false
    @Environment(\.dynamicTypeSize) private var typeSize
    #if canImport(CoreNFC)
    @StateObject private var reader = NFCKeyReader()
    #endif

    var body: some View {
        ScrollView {
            VStack(spacing: StillDesign.Space.unit * 1.5) {
                if !typeSize.isAccessibilitySize {
                    KeyPromptFigure()
                        .frame(height: 128)
                }
                Text(title).stillDisplay().multilineTextAlignment(.center)
                // The coordinator's own line, unless it only repeats the request above. Shown right
                // below the title so a refusal stays above the fold even at the largest text sizes.
                if let message = key.message, message != PhysicalUnlockCoordinator.waitingMessage {
                    Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.ink)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Text(detail)
                    .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text("Face ID can't stand in for it. that's the point.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                #if canImport(CoreNFC)
                if !reader.message.isEmpty {
                    Text(reader.message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                #endif
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.top, StillDesign.Space.group)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        // The actions stay at the foot of the sheet at every detent and text size; the words scroll above them.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: StillDesign.Space.unit) {
                #if canImport(CoreNFC)
                Button("read NFC tag") { reader.read { url, source in Task { @MainActor in key.handle(url: url, from: source) } } }
                    .buttonStyle(StillPrimaryButtonStyle())
                #endif
                // Shown only when a photo key is paired (PhotoKeyScreens.swift).
                PhotoKeyUnlockButton(key: key)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { scanButton; Spacer(minLength: StillDesign.Space.unit * 2); cancelButton }
                    VStack(spacing: 0) { scanButton; cancelButton }
                }
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.top, StillDesign.Space.unit * 1.5)
            .padding(.bottom, StillDesign.Space.unit)
            .background(StillDesign.Colour.sheet)
        }
        .background(StillDesign.Colour.sheet.ignoresSafeArea())
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .sheet(isPresented: $scanning) {
            VStack(spacing: 0) {
                QRScannerView { value, source in scanning = false; if let url = URL(string: value) { key.handle(url: url, from: source) } }
                Button("cancel") { scanning = false }.buttonStyle(StillLinkButtonStyle()).padding(StillDesign.Space.unit * 2)
            }
            .background(StillDesign.Colour.paper.ignoresSafeArea())
        }
    }

    private var scanButton: some View {
        Button { scanning = true } label: { Label("scan QR instead", systemImage: "qrcode") }.buttonStyle(StillLinkButtonStyle())
    }

    private var cancelButton: some View {
        Button("cancel") { key.cancelPending() }.buttonStyle(StillLinkButtonStyle())
    }
}

/// The top of a phone with the key tag held under it and two rings rippling out, twice, then still.
/// Under Reduce Motion the rings are simply drawn.
struct KeyPromptFigure: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ripple = false

    var body: some View {
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32, style: .continuous)
                .fill(StillDesign.Colour.pill)
                .frame(width: 168, height: 56)
            ForEach(0..<2, id: \.self) { index in
                Circle()
                    .strokeBorder(StillDesign.Colour.brick, lineWidth: 2)
                    .frame(width: 96, height: 96)
                    .scaleEffect(reduceMotion ? 1 + CGFloat(index) * 0.35 : (ripple ? 1.7 : 0.5))
                    .opacity(reduceMotion ? 0.35 - Double(index) * 0.15 : (ripple ? 0 : 0.6))
                    .animation(reduceMotion ? nil : StillDesign.Motion.sky.repeatCount(2, autoreverses: false).delay(Double(index) * 0.4), value: ripple)
                    .padding(.top, 8)
            }
            OpenBrickKeyTag().frame(width: 64, height: 70).padding(.top, 52)
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
        .onAppear { ripple = true }
    }
}
#endif
