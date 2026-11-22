import Foundation

/// The optional notes at the start and end of strict hours (docs/LOCK-SCREEN.md, "Notifications at
/// the start and end of strict hours"). Off by default; passive (no sound, no screen wake); two
/// repeating local notes and nothing else, ever: no reminders, no streaks, no re-engagement.
///
/// Pure and Foundation-only. The app turns the result into `UNCalendarNotificationTrigger`s. Nothing
/// here can loosen anything.
public enum StrictHoursNotes {
    /// The two notes' fixed identifiers, so scheduling again replaces them and turning off removes them.
    public static let startIdentifier = "openbrick.strict-hours.start"
    public static let endIdentifier = "openbrick.strict-hours.end"

    public struct Note: Equatable, Hashable, Sendable {
        public enum Moment: String, Sendable { case start, end }
        public var moment: Moment
        public var identifier: String
        /// Repeats every day at this wall-clock time.
        public var hour: Int
        public var minute: Int
        public var body: String
    }

    /// The notes to have scheduled now: none unless the person turned them on, strict hours are set
    /// and valid, and Screen Time access isn't known to be withdrawn (with the shields down, "the
    /// wall's up" would claim more than they give). Strict hours that never go off (a gap no longer
    /// than the early start) get none: the end would never come.
    ///
    /// `time` formats a wall-clock time for the phone's locale ("6:00 am").
    public static func notes(enabled: Bool, strict: StrictHours?, screenTimeAllowed: Bool?,
                             time: (_ hour: Int, _ minute: Int) -> String) -> [Note] {
        guard enabled, screenTimeAllowed != false, let strict, strict.isValid else { return [] }
        guard StrictHours.minutesPerDay - strict.durationMinutes > TightenPlan.earlyStartMinutes else { return [] }
        let (startHour, startMinute) = (strict.startMinute / 60, strict.startMinute % 60)
        let (endHour, endMinute) = (strict.endMinute / 60, strict.endMinute % 60)
        return [
            Note(moment: .start, identifier: startIdentifier, hour: startHour, minute: startMinute,
                 body: "strict hours. the wall’s up till \(time(endHour, endMinute))."),
            Note(moment: .end, identifier: endIdentifier, hour: endHour, minute: endMinute,
                 body: "strict hours are over."),
        ]
    }
}
