import XCTest
@testable import ExaminedHuman

/// The coach's words, streaks and nudge rules must match the page (android/web/coach-lines.ts, practice.ts) and
/// the Android app. Expected values come from running the page's own code.
final class CoachContentTests: XCTestCase {
    func testDays() throws {
        XCTAssertEqual(Day(year: 1970, month: 1, day: 1).ordinal, 0)
        let day = try XCTUnwrap(Day("2026-12-17"))
        XCTAssertEqual(day.description, "2026-12-17")
        XCTAssertEqual(day.weekday, 4, "Thursday, with Sunday = 0 as in JavaScript")
        XCTAssertEqual(day.dayOfYear, 351)
        XCTAssertEqual(day.adding(15).description, "2027-01-01")
        XCTAssertNotNil(Day("2024-02-29"))
        for bad in ["2026-02-30", "1900-02-29", "2026-1-01", "2026-13-01", "２０２６-01-01", "2026-12-17T00:00"] { XCTAssertNil(Day(bad), bad) }
    }

    func testHashMatchesThePage() {
        let expected: [(String, UInt32)] = [("", 2166136261), ("a", 3826002220), ("marcusdue2026-12-17", 1162265267),
                                            ("porciaevening2026-12-17evening", 1179239314), ("é✓𝄞", 3059404727)]
        for (text, value) in expected { XCTAssertEqual(CoachContent.hash(text), value, text) }
    }

    func testLinesMatchThePage() {
        let cases: [(String, String, String, [String: String], String, String)] = [
            ("marcus", "due", "2026-12-17", ["streak": "5", "next": "6", "days": "4", "name": "today’s examination"],
             "The obstacle in the way of today's practice is today's practice. Off you go.", "calm"),
            ("seneca", "rescue", "2026-12-17", ["streak": "9", "next": "9", "days": "3", "name": "Run"],
             "Yesterday went unwritten. Send it a short letter now and save 9 days.", "worried"),
            ("epictetus", "evening", "2026-12-18evening", ["streak": "12", "next": "13", "days": "6", "name": "today’s examination"],
             "Hard truth, friendly delivery: 12 days end at midnight unless you act.", "stern"),
            ("porcia", "morningAfter", "2026-12-18rescue", ["streak": "4", "next": "1", "days": "2", "name": "today’s examination"],
             "Yesterday still needs examining. Settle it calmly before the day gets loud, and keep 4 days.", "calm"),
            ("marcus", "weekly", "2026-12-20weekly", ["streak": "0", "next": "1", "days": "5", "name": "today’s examination"],
             "Weekly ledger: 5 of 7 days examined. A good emperor reviews the accounts.", "calm"),
        ]
        for (coach, situation, seed, vars, text, mood) in cases {
            XCTAssertEqual(CoachContent.line(coach: coach, situation: situation, seed: seed, vars: vars), CoachLine(text: text, mood: mood))
        }
    }

    func testExaminedStreakMatchesThePage() throws {
        let today = try XCTUnwrap(Day("2026-12-17"))
        let broken = CoachContent.examined(["2026-12-10", "2026-12-11", "2026-12-12", "2026-12-14", "2026-12-15"], today: today)
        XCTAssertEqual(broken.streak, 0)
        XCTAssertEqual(broken.longest, 3)
        XCTAssertFalse(broken.todayDone)
        XCTAssertEqual(broken.rescue?.day.description, "2026-12-16")
        XCTAssertEqual(broken.rescue?.streak, 3)
        XCTAssertEqual(broken.week.map { $0.done }, [true, true, false, true, true, false, false])
        XCTAssertEqual(broken.week.first?.day.description, "2026-12-11")

        let kept = CoachContent.examined(["2026-12-15", "2026-12-16", "2026-12-17", "2026-12-18"], today: today)
        XCTAssertEqual(kept.streak, 3, "a future day never counts")
        XCTAssertTrue(kept.todayDone)
        let (situation, vars) = CoachContent.situation(kept, [])
        XCTAssertEqual(situation, "milestone")
        XCTAssertEqual(vars, ["streak": "3", "next": "4", "days": "3", "name": "today’s examination"])
    }

    func testCommitmentsAreFreshOnlyOnTheirDay() throws {
        let run: [String: Any] = ["id": 7, "name": "Run", "unit": "day", "streak": 4, "status": "due", "progress": 0.5]
        let snapshot: [String: Any] = ["version": 1, "today": "2026-12-17", "validated": [String](), "commitments": [run]]
        let today = try XCTUnwrap(Day("2026-12-17"))
        XCTAssertEqual(CoachContent.commitments(snapshot, today: today).first?.status, "due")
        XCTAssertEqual(CoachContent.commitments(snapshot, today: today.adding(1)).first?.status, "unknown")
        XCTAssertEqual(CoachContent.redacted(CoachContent.commitments(snapshot, today: today)).first?.name, "Daily promise")
    }
}

final class NudgePlanTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ day: String, _ hour: Int, _ minute: Int = 0) -> Date {
        Day(day)!.at(hour: hour, minute: minute, calendar: calendar)!
    }

    private func inputs(validated: [String], ignored: Int = 0, pendingAck: Bool = false, fired: [String: Int] = [:],
                        change: (inout [String: Any]) -> Void = { _ in }) -> Nudges.Inputs {
        var settings: [String: Any] = [
            "enabled": true, "voice": "marcus", "maxPerDay": 1, "quiet": ["start": "22:00", "end": "08:00"],
            "evening": ["on": true, "time": "20:30", "days": [0, 1, 2, 3, 4, 5, 6], "guard": ["examined"]] as [String: Any],
            "rescue": ["on": true, "time": "09:30"] as [String: Any], "weekly": ["on": true, "day": 0, "time": "18:00"] as [String: Any],
        ]
        change(&settings)
        return Nudges.Inputs(settings: settings, snapshot: ["version": 1, "today": "2026-12-17", "validated": validated, "commitments": [Any]()],
                             savedCoach: "seneca", paused: false, ignored: ignored, pendingAck: pendingAck, hideNames: false,
                             fired: { fired[$0.description] ?? 0 })
    }

    func testPlansEveryNudgeWhoseStreakIsAtRisk() {
        let plan = Nudges.plan(inputs(validated: ["2026-12-14", "2026-12-15", "2026-12-16"]), now: date("2026-12-17", 12), calendar: calendar)
        XCTAssertEqual(plan.map(\.kind), ["evening", "rescue", "weekly"])
        XCTAssertEqual(plan.map(\.fire), [date("2026-12-17", 20, 30), date("2026-12-18", 9, 30), date("2026-12-20", 18)])
        XCTAssertEqual(plan.map(\.title), ["Marcus · 3-day streak on the line", "Marcus · Yesterday can still be saved", "Marcus · A letter for your week"])
        XCTAssertEqual(plan.map(\.route), ["practice", "daily:2026-12-17", "practice"])
        XCTAssertFalse(plan.contains { $0.pauses })
        XCTAssertFalse(plan.contains { $0.text.isEmpty })
    }

    func testAValidatedTodayMovesTheEveningNudgeToTomorrow() {
        let plan = Nudges.plan(inputs(validated: ["2026-12-15", "2026-12-16", "2026-12-17"]), now: date("2026-12-17", 12), calendar: calendar)
        XCTAssertEqual(plan.first?.kind, "evening")
        XCTAssertEqual(plan.first?.fire, date("2026-12-18", 20, 30))
        XCTAssertEqual(plan.first?.title, "Marcus · 3-day streak on the line")
    }

    func testThreeUnansweredNudgesPause() {
        let plan = Nudges.plan(inputs(validated: ["2026-12-14", "2026-12-15", "2026-12-16"], ignored: 2, pendingAck: true),
                               now: date("2026-12-17", 12), calendar: calendar)
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan.first?.pauses, true, "the next nudge records the pause instead of showing")
        let one = Nudges.plan(inputs(validated: ["2026-12-14", "2026-12-15", "2026-12-16"], ignored: 1, pendingAck: true),
                              now: date("2026-12-17", 12), calendar: calendar)
        XCTAssertEqual(one.map(\.pauses), [false, true])
    }

    func testQuietHoursAndTheDailyCap() {
        let quiet = Nudges.plan(inputs(validated: ["2026-12-14", "2026-12-15", "2026-12-16"]) { $0["quiet"] = ["start": "20:00", "end": "10:00"] },
                                now: date("2026-12-17", 12), calendar: calendar)
        XCTAssertEqual(quiet.map(\.kind), ["weekly"])
        let capped = Nudges.plan(inputs(validated: ["2026-12-14", "2026-12-15", "2026-12-16"], fired: ["2026-12-17": 1]),
                                 now: date("2026-12-17", 12), calendar: calendar)
        XCTAssertEqual(capped.map(\.kind), ["rescue", "weekly"])
        XCTAssertTrue(Nudges.inQuiet(23 * 60, start: 22 * 60, end: 8 * 60))
        XCTAssertTrue(Nudges.inQuiet(7 * 60, start: 22 * 60, end: 8 * 60))
        XCTAssertFalse(Nudges.inQuiet(8 * 60, start: 22 * 60, end: 8 * 60))
        XCTAssertFalse(Nudges.inQuiet(12 * 60, start: 9 * 60, end: 9 * 60))
    }

    func testOffMeansNothing() {
        XCTAssertTrue(Nudges.plan(inputs(validated: ["2026-12-16"]) { $0["enabled"] = false }, now: date("2026-12-17", 12), calendar: calendar).isEmpty)
        var paused = inputs(validated: ["2026-12-16"])
        paused.paused = true
        XCTAssertTrue(Nudges.plan(paused, now: date("2026-12-17", 12), calendar: calendar).isEmpty)
    }

    func testGuardedCommitmentNamesTheStreak() throws {
        var input = inputs(validated: ["2026-12-17"]) { $0["evening"] = ["on": true, "time": "20:30", "days": [4], "guard": [7]] as [String: Any] }
        input.snapshot?["commitments"] = [["id": 7, "name": "Run", "unit": "day", "streak": 6, "status": "due", "progress": 0] as [String: Any]]
        let plan = Nudges.plan(input, now: date("2026-12-17", 12), calendar: calendar)
        let evening = try XCTUnwrap(plan.first { $0.kind == "evening" })
        XCTAssertEqual(evening.title, "Marcus · 6-day streak on the line")
        input.hideNames = true
        let hidden = try XCTUnwrap(Nudges.plan(input, now: date("2026-12-17", 12), calendar: calendar).first { $0.kind == "evening" })
        XCTAssertFalse(hidden.text.contains("Run"))
    }

    func testRotatingVoice() throws {
        let day = try XCTUnwrap(Day("2026-12-17"))
        XCTAssertEqual(Nudges.voice(["voice": "rotate"], saved: "marcus", day: day), "porcia")
        XCTAssertEqual(Nudges.voice(["voice": "seneca"], saved: "marcus", day: day), "seneca")
    }
}

final class HostRulesTests: XCTestCase {
    func testNudgeSettingsAreClamped() throws {
        let json = """
        {"enabled": true, "voice": "nobody", "maxPerDay": 7, "quiet": {"start": "25:00"},
         "evening": {"on": true, "days": [1, 1, 9, -1, 3], "guard": ["examined", 12, 3.5, "x", true]}, "weekly": {"day": 9}}
        """
        let input = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let clean = CoachHost.sanitize(input)
        XCTAssertEqual(clean["enabled"] as? Bool, true)
        XCTAssertEqual(clean["voice"] as? String, "rotate")
        XCTAssertEqual(clean["maxPerDay"] as? Int, 2)
        XCTAssertEqual(clean["quiet"] as? [String: String], ["start": "22:00", "end": "08:00"])
        let evening = try XCTUnwrap(clean["evening"] as? [String: Any])
        XCTAssertEqual(evening["days"] as? [Int], [1, 3])
        XCTAssertEqual((evening["guard"] as? [Any])?.map { "\($0)" }, ["examined", "12"])
        XCTAssertEqual(evening["time"] as? String, "20:30")
        XCTAssertEqual((clean["weekly"] as? [String: Any])?["day"] as? Int, 6)
        XCTAssertEqual((clean["rescue"] as? [String: Any])?["on"] as? Bool, false)
    }

    func testProviderOrigins() throws {
        XCTAssertEqual(try CoachAgent.origin("https://API.Example.com/v1/chat/completions"), "https://api.example.com")
        XCTAssertEqual(try CoachAgent.origin("  https://example.com:443/x  "), "https://example.com")
        XCTAssertEqual(try CoachAgent.origin("https://example.com:8443"), "https://example.com:8443")
        for bad in ["http://example.com", "https://user:pw@example.com", "example.com", "ftp://example.com", ""] {
            XCTAssertThrowsError(try CoachAgent.origin(bad), bad)
        }
    }

    func testNoteNames() {
        XCTAssertEqual(Bridge.noteName("My/Dash:board?.md"), "My Dash board.md")
        XCTAssertEqual(Bridge.noteName("  .MD "), "EH Dashboard.md")
        XCTAssertEqual(Bridge.noteName(nil), "EH Dashboard.md")
        XCTAssertEqual(Bridge.noteName(".."), "EH Dashboard.md")
        XCTAssertEqual(Bridge.noteName(String(repeating: "a", count: 150)), String(repeating: "a", count: 100) + ".md")
    }

    func testLaunchRoutes() {
        for good in ["practice", "daily", "daily:2026-12-17", "coach"] { XCTAssertTrue(LaunchRoutes.valid(good), good) }
        for bad in ["share:hi", "daily:2026-12-1", "settings", "coach\n"] { XCTAssertFalse(LaunchRoutes.valid(bad), bad) }
    }
}
