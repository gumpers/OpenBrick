import XCTest
@testable import StillCore

/// The optional strict-hours notes (docs/LOCK-SCREEN.md): off by default, two passive notes, never more.
final class StrictHoursNotesTests: XCTestCase {
    private let scope = TightenScope(apps: ["x"])
    private func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }
    private var night: StrictHours { StrictHours(startMinute: 22 * 60 + 30, endMinute: 6 * 60, scope: scope) }

    func testOffByDefaultMeansNone() {
        XCTAssertEqual(StrictHoursNotes.notes(enabled: false, strict: night, screenTimeAllowed: true, time: clock), [])
    }

    func testOnGivesTheStartAndTheEndAndNothingElse() {
        let notes = StrictHoursNotes.notes(enabled: true, strict: night, screenTimeAllowed: nil, time: clock)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes[0].identifier, StrictHoursNotes.startIdentifier)
        XCTAssertEqual([notes[0].hour, notes[0].minute], [22, 30])
        XCTAssertEqual(notes[0].body, "strict hours. the wall’s up till 06:00.")
        XCTAssertEqual(notes[1].identifier, StrictHoursNotes.endIdentifier)
        XCTAssertEqual([notes[1].hour, notes[1].minute], [6, 0])
        XCTAssertEqual(notes[1].body, "strict hours are over.")
    }

    func testNoStrictHoursOrInvalidOnesGiveNone() {
        XCTAssertEqual(StrictHoursNotes.notes(enabled: true, strict: nil, screenTimeAllowed: true, time: clock), [])
        let empty = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: TightenScope())
        XCTAssertEqual(StrictHoursNotes.notes(enabled: true, strict: empty, screenTimeAllowed: true, time: clock), [])
    }

    func testScreenTimeWithdrawnGivesNone() {
        XCTAssertEqual(StrictHoursNotes.notes(enabled: true, strict: night, screenTimeAllowed: false, time: clock), [])
    }

    func testStrictHoursThatNeverGoOffGiveNone() {
        let always = StrictHours(startMinute: 6 * 60 + 10, endMinute: 6 * 60, scope: scope)
        XCTAssertEqual(StrictHoursNotes.notes(enabled: true, strict: always, screenTimeAllowed: true, time: clock), [])
        let exactlyEarly = StrictHours(startMinute: 6 * 60 + 15, endMinute: 6 * 60, scope: scope)
        XCTAssertEqual(StrictHoursNotes.notes(enabled: true, strict: exactlyEarly, screenTimeAllowed: true, time: clock), [])
        let justOff = StrictHours(startMinute: 6 * 60 + 16, endMinute: 6 * 60, scope: scope)
        XCTAssertEqual(StrictHoursNotes.notes(enabled: true, strict: justOff, screenTimeAllowed: true, time: clock).count, 2)
    }
}
