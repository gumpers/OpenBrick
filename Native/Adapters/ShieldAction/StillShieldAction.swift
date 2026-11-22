import ManagedSettings

/// F1, the moment-of-choice shield: what the shield's button does. Every action closes the shielded
/// app or page. Nothing here defers, opens OpenBrick or lifts a shield; turning protection off still
/// takes the physical key, in the app.
///
/// StillShieldConfiguration shows only one button (Close). Should the system ever report another
/// button or a menu item, it closes too.
final class StillShieldAction: ShieldActionDelegate {
    override func handle(action: ShieldAction, for application: ApplicationToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(.close)
    }

    override func handle(action: ShieldAction, for webDomain: WebDomainToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(.close)
    }

    override func handle(action: ShieldAction, for category: ActivityCategoryToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(.close)
    }
}
