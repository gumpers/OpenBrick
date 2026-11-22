import Foundation

/// Launch copy shared by the setup and Settings screens. Foundation-only so it is tested on Linux.
public enum OpenBrickLaunch {
    /// A comparison that names Brick. It is compiled out unless `OPENBRICK_NAMED_COMPARISON` is set,
    /// and nothing in the repository sets it: both the decision and this wording wait on legal clearance.
    public static var namedComparison: [String]? {
        #if OPENBRICK_NAMED_COMPARISON
        return [
            "OpenBrick is independent. It isn't made by, affiliated with or endorsed by Brick.",
            "Brick locks apps with its own NFC device. OpenBrick uses a tag or printed QR you supply, and is being built to filter explicit media inside X rather than lock the app.",
        ]
        #else
        return nil
        #endif
    }
}
