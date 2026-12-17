import Foundation
import WidgetKit

/// The page's coach actions (android/web/coach-host.ts). Called on the bridge's io queue.
/// Mirrors android/kotlin/.../CoachHost.kt.
enum CoachHost {
    private static let snapshotLimit = 1_000_000

    static func state() -> [String: Any] {
        [
            "coach": CoachStore.coach,
            "nudges": CoachStore.nudges,
            "status": ["paused": CoachStore.paused, "ignored": CoachStore.ignored, "permission": Nudges.permission(),
                       "lastNudge": CoachStore.lastNudge.map { $0 as Any } ?? NSNull()] as [String: Any],
        ]
    }

    static func handle(_ action: String, _ msg: [String: Any]) throws -> Any? {
        switch action {
        case "coach":
            return state()
        case "coach-launch":
            return CoachStore.takeLaunchRoute() ?? NSNull()
        case "coach-set":
            if let coach = msg["coach"] as? String, CoachStore.coaches.contains(coach) { CoachStore.coach = coach }
            if let nudges = msg["nudges"] as? [String: Any] { CoachStore.setNudges(sanitize(nudges)) }
            if msg["resume"] as? Bool == true { CoachStore.resume() }
            Nudges.reschedule()
            refreshWidgets()
            return state()
        case "coach-snapshot":
            guard let snapshot = msg["snapshot"] as? [String: Any], Bridge.int(snapshot["version"]) == 1,
                  let data = try? JSONSerialization.data(withJSONObject: snapshot), data.count < snapshotLimit else {
                throw HostError("Unsupported snapshot.")
            }
            CoachStore.setSnapshot(snapshot)
            Nudges.reschedule()
            refreshWidgets()
            return true
        case "coach-test":
            let kind = msg["kind"] as? String ?? ""
            return Nudges.preview(["evening", "rescue", "weekly"].contains(kind) ? kind : "evening")
        default:
            throw HostError("Unknown host action.")
        }
    }

    static let time = try! NSRegularExpression(pattern: "\\A([01]\\d|2[0-3]):[0-5]\\d\\z")

    static func isTime(_ value: Any?) -> String? {
        guard let text = value as? String, time.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return nil }
        return text
    }

    /// Never trust the page: clamp every field to the documented ranges.
    static func sanitize(_ input: [String: Any]) -> [String: Any] {
        let quiet = input["quiet"] as? [String: Any]
        let evening = input["evening"] as? [String: Any]
        let rescue = input["rescue"] as? [String: Any]
        let weekly = input["weekly"] as? [String: Any]
        var days: [Int] = []
        for value in evening?["days"] as? [Any] ?? [] {
            if let day = Bridge.int(value), (0...6).contains(day), !days.contains(day) { days.append(day) }
        }
        var guarded: [Any] = []
        for value in (evening?["guard"] as? [Any] ?? []).prefix(50) {
            if value as? String == "examined" { guarded.append("examined") }
            else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let id = Bridge.int(number),
                    Double(id) == number.doubleValue, Int32(exactly: id) != nil { guarded.append(id) }
        }
        let voice = input["voice"] as? String ?? ""
        return [
            "enabled": input["enabled"] as? Bool ?? false,
            "voice": voice == "rotate" || CoachStore.coaches.contains(voice) ? voice : "rotate",
            "maxPerDay": min(max(Bridge.int(input["maxPerDay"]) ?? 1, 1), 2),
            "quiet": ["start": isTime(quiet?["start"]) ?? "22:00", "end": isTime(quiet?["end"]) ?? "08:00"],
            "evening": ["on": evening?["on"] as? Bool ?? false, "time": isTime(evening?["time"]) ?? "20:30", "days": days, "guard": guarded] as [String: Any],
            "rescue": ["on": rescue?["on"] as? Bool ?? false, "time": isTime(rescue?["time"]) ?? "09:30"] as [String: Any],
            "weekly": ["on": weekly?["on"] as? Bool ?? false, "day": min(max(Bridge.int(weekly?["day"]) ?? 0, 0), 6),
                       "time": isTime(weekly?["time"]) ?? "18:00"] as [String: Any],
        ]
    }

    static func refreshWidgets() {
        WidgetCenter.shared.reloadAllTimelines()
    }
}
