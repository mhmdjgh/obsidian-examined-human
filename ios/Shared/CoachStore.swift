import Foundation

/// Device-local coach state, shared with the widgets through the App Group. Holds only derived streak
/// numbers, dates and settings, never journal text. Mirrors android/kotlin/.../CoachStore.kt.
enum CoachStore {
    static let coaches = ["marcus", "seneca", "epictetus", "porcia"]
    /// Mirrors DEFAULT_NUDGES in android/web/coach-host.ts.
    static let defaultNudges: [String: Any] = [
        "enabled": false, "voice": "rotate", "maxPerDay": 1,
        "quiet": ["start": "22:00", "end": "08:00"],
        "evening": ["on": true, "time": "20:30", "days": [0, 1, 2, 3, 4, 5, 6], "guard": ["examined"]] as [String: Any],
        "rescue": ["on": false, "time": "09:30"] as [String: Any],
        "weekly": ["on": false, "day": 0, "time": "18:00"] as [String: Any],
    ]

    private static var store: UserDefaults { AppGroup.defaults }
    private static func key(_ name: String) -> String { "coach." + name }

    static var coach: String {
        get { store.string(forKey: key("coach")).flatMap { coaches.contains($0) ? $0 : nil } ?? "marcus" }
        set { if coaches.contains(newValue) { store.set(newValue, forKey: key("coach")) } }
    }

    /// Saved settings over the defaults, one top-level key at a time (as the Android app merges them).
    static var nudges: [String: Any] {
        var merged = defaultNudges
        if let saved = json(key("nudges")) { for (name, value) in saved { merged[name] = value } }
        return merged
    }
    static func setNudges(_ value: [String: Any]) { setJSON(value, key("nudges")) }

    static var snapshot: [String: Any]? { json(key("snapshot")) }
    static func setSnapshot(_ value: [String: Any]) { setJSON(value, key("snapshot")) }
    static func replaceValidated(_ dates: [String]) {
        guard var snap = snapshot else { return }
        snap["validated"] = dates
        setSnapshot(snap)
    }

    /// Opt-in (Settings → Privacy and notifications, off by default): widgets and nudges never name a commitment.
    static var hideNames: Bool {
        get { store.bool(forKey: key("hideNames")) }
        set { store.set(newValue, forKey: key("hideNames")) }
    }

    // Nudge bookkeeping: unanswered nudges, auto-pause and the daily cap.
    static var paused: Bool { store.bool(forKey: key("paused")) }
    static var ignored: Int { store.integer(forKey: key("ignored")) }
    static var pendingAck: Bool { store.bool(forKey: key("pendingAck")) }
    static var lastNudge: String? { store.string(forKey: key("lastNudge")) }
    static func firedOn(_ day: Day) -> Int {
        store.string(forKey: key("firedDate")) == day.description ? store.integer(forKey: key("firedCount")) : 0
    }
    static func recordFired(_ day: Day) {
        let count = firedOn(day) + 1
        store.set(day.description, forKey: key("firedDate"))
        store.set(count, forKey: key("firedCount"))
        store.set(true, forKey: key("pendingAck"))
        store.set(day.description, forKey: key("lastNudge"))
    }
    /// Called for each new nudge: an earlier one that was never opened counts as ignored; three pause nudges.
    @discardableResult
    static func noteUnanswered() -> Int {
        guard pendingAck else { return ignored }
        let count = ignored + 1
        store.set(count, forKey: key("ignored"))
        store.set(false, forKey: key("pendingAck"))
        store.set(count >= 3, forKey: key("paused"))
        return count
    }
    /// The person opened the app or answered a nudge: they are engaged, so the back-off resets.
    static func acknowledge() {
        store.set(false, forKey: key("pendingAck"))
        store.set(0, forKey: key("ignored"))
    }
    static func resume() {
        store.set(false, forKey: key("paused"))
        store.set(0, forKey: key("ignored"))
        store.set(false, forKey: key("pendingAck"))
    }

    /// Where a widget, nudge, quick action or share asks the app to open; the page takes it once.
    static func setLaunchRoute(_ route: String?) { store.set(route, forKey: key("launch")) }
    static func takeLaunchRoute() -> String? {
        guard let route = store.string(forKey: key("launch")) else { return nil }
        store.removeObject(forKey: key("launch"))
        return route
    }

    private static func json(_ name: String) -> [String: Any]? {
        guard let data = store.data(forKey: name) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private static func setJSON(_ value: [String: Any], _ name: String) {
        if let data = try? JSONSerialization.data(withJSONObject: value) { store.set(data, forKey: name) }
    }
}
