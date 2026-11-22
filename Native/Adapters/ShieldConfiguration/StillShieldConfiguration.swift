import FamilyControls
import Foundation
import ManagedSettings
import ManagedSettingsUI
import UIKit
import os

/// F1, the moment-of-choice shield (docs/PRODUCT-ROADMAP.md). Screen Time asks this extension what
/// to draw whenever it shields an app, a category or a website that the lock-down blocks.
///
/// It shows the reason the person wrote for themselves (verbatim), one quiet line and a single
/// Close button. There is no secondary button and nothing here can unblock: the button's action is
/// answered by StillShieldAction, which only closes. `MomentOfChoiceShield.swift` from StillCore is
/// compiled into this target so the app and the extension read the same App Group defaults.
///
/// The lock-down and the media gate share one ManagedSettings store. When an app is shielded only
/// by the media gate (it's one of the media apps, not in the lock-down's own choice, and the gate is
/// shielding now), the shield says so and keeps the reason underneath (`ShieldCause`). Anything
/// it can't read falls back to the plain reason shield. Either way the shield only ever closes.
///
/// Privacy: the only thing read from the shielded app is its opaque token, compared in memory with
/// the saved selections. Nothing about it is logged or stored. The only write is
/// `ShieldShownCounter`, which keeps a date and a number.
extension UserDefaults: ShieldDefaults {}

final class StillShieldConfiguration: ShieldConfigurationDataSource {
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "StillShieldConfiguration", category: "shield")

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        shield(cause: cause(for: application.token))
    }

    // Shielded through a category: that's the lock-down's own choice, never the media gate.
    override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration { shield() }

    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration { shield() }

    override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration { shield() }

    private var defaults: UserDefaults? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String else { return nil }
        return UserDefaults(suiteName: group)
    }

    /// The media gate only shields apps by token, so only this path can be the gate's.
    private func cause(for token: ApplicationToken?) -> ShieldCause {
        guard let token, let state = loadState() else { return .commitment }
        return ShieldCause.decide(state: state,
                                  inMediaApps: contains(token, in: state.mediaAppsSelectionData),
                                  inLockdownApps: contains(token, in: state.selectionData, missing: false))
    }

    /// Whether the archived selection holds the token; nil when it can't be read. A selection that
    /// was never saved counts as `missing`.
    private func contains(_ token: ApplicationToken, in data: Data?, missing: Bool? = nil) -> Bool? {
        guard let data else { return missing }
        guard let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) else { return nil }
        return selection.applicationTokens.contains(token)
    }

    private func loadState() -> LockdownState? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
                .appendingPathComponent(LockdownState.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LockdownState.self, from: data)
    }

    private func shield(cause: ShieldCause = .commitment) -> ShieldConfiguration {
        let defaults = defaults
        if let defaults {
            // Counts each time the system asks for a shield. The system may ask more than once for
            // one shield, or reuse a cached configuration without asking, so this is an estimate,
            // never a list of what was blocked.
            ShieldShownCounter.record(in: defaults)
        } else {
            log.error("App Group defaults unavailable; showing the shield without a reason")
        }
        let content = ShieldContent.make(reason: defaults.flatMap(CommitmentReason.load), cause: cause)
        return ShieldConfiguration(
            backgroundBlurStyle: nil,
            backgroundColor: Self.colour(ShieldPalette.wash),
            icon: Self.wallIcon(),
            title: ShieldConfiguration.Label(text: content.title, color: Self.colour(ShieldPalette.ink)),
            subtitle: ShieldConfiguration.Label(text: content.subtitle, color: Self.colour(ShieldPalette.quiet)),
            primaryButtonLabel: ShieldConfiguration.Label(text: content.closeTitle, color: Self.colour(ShieldPalette.paper)),
            primaryButtonBackgroundColor: Self.colour(ShieldPalette.ink),
            secondaryButtonLabel: nil
        )
    }

    /// A small pixel wall of three courses, the app's brick idea, drawn here because the extension
    /// can't load the app's views. A light and a dark version are registered in one image asset.
    private static func wallIcon() -> UIImage {
        let cell: CGFloat = 4, rows = ["AAAA.BBBB.CCCC", "AAAA.BBBB.CCCC", "..............", "DD.EEEE.FFFF.G", "DD.EEEE.FFFF.G",
                                       "..............", "AAAA.BBBB.CCCC", "AAAA.BBBB.CCCC"]
        let fills: [Character: UIColor] = ["A": colour(ShieldPalette.bricks[0]), "B": colour(ShieldPalette.bricks[1]), "C": colour(ShieldPalette.bricks[2]),
                                           "D": colour(ShieldPalette.bricks[1]), "E": colour(ShieldPalette.bricks[2]), "F": colour(ShieldPalette.bricks[0]),
                                           "G": colour(ShieldPalette.bricks[2])]
        let size = CGSize(width: CGFloat(rows[0].count) * cell, height: CGFloat(rows.count) * cell)
        func draw(_ traits: UITraitCollection) -> UIImage {
            UIGraphicsImageRenderer(size: size).image { _ in
                for (r, row) in rows.enumerated() {
                    for (c, character) in row.enumerated() {
                        guard let fill = fills[character] else { continue }
                        fill.resolvedColor(with: traits).setFill()
                        UIRectFill(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell))
                    }
                }
            }
        }
        // Both appearances, so the image follows the shield's own appearance however iOS draws it.
        let light = UITraitCollection(userInterfaceStyle: .light), dark = UITraitCollection(userInterfaceStyle: .dark)
        let image = draw(light)
        image.imageAsset?.register(draw(dark), with: dark)
        return image
    }

    /// The StillDesign token for the current appearance, as StillDesign.Colour builds it.
    private static func colour(_ pair: ShieldPalette.Pair) -> UIColor {
        UIColor { traits in rgb(traits.userInterfaceStyle == .dark ? pair.dark : pair.light) }
    }

    private static func rgb(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
