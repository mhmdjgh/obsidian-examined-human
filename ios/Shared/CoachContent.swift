import Foundation

/// Streak state re-derived for a given day, even when the stored snapshot was taken days ago.
struct Examined {
    let streak: Int
    let longest: Int
    let todayDone: Bool
    /// Yesterday, and the streak validating it would restore, while yesterday can still be saved.
    let rescue: (day: Day, streak: Int)?
    let week: [(day: Day, done: Bool)]
}

struct Commitment {
    let id: Int
    var name: String
    var emoji: String?
    let color: String?
    let unit: String
    let streak: Int
    let status: String
    let progress: Double
}

struct CoachLine: Equatable {
    let text: String
    let mood: String
}

struct CoachInfo {
    let id: String
    let name: String
    let short: String
    let title: String
    /// "#RRGGBB"
    let accent: String
    let tint: String
}

/// Swift mirror of android/web/practice.ts (examinedStreak) and android/web/coach-lines.ts (situationFor,
/// pickLine), as android/kotlin/.../CoachContent.kt is. The lines come from coach-lines.json, written by
/// ios/web-build.mjs from the same source as the page's.
enum CoachContent {
    private static let data: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "coach-lines", withExtension: "json", subdirectory: "shared"),
              let bytes = try? Data(contentsOf: url),
              let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return [:] }
        return value
    }()

    static func coach(_ id: String) -> CoachInfo {
        let known = CoachStore.coaches.contains(id) ? id : "marcus"
        let o = ((data["coaches"] as? [String: Any])?[known] as? [String: Any]) ?? [:]
        func text(_ key: String, _ fallback: String) -> String { (o[key] as? String) ?? fallback }
        return CoachInfo(id: known, name: text("name", "Marcus Aurelius"), short: text("short", "Marcus"), title: text("title", "The Emperor"),
                         accent: text("accent", "#8E6CD8"), tint: text("tint", "#2A2140"))
    }

    static func examined(_ validated: [String], today: Day) -> Examined {
        let days = Set(validated.compactMap { Day($0) }.filter { $0 <= today })
        func run(_ from: Day) -> Int {
            var count = 0, day = from
            while days.contains(day) { count += 1; day = day.adding(-1) }
            return count
        }
        let yesterday = today.adding(-1)
        let todayDone = days.contains(today)
        let streak = todayDone ? run(today) : run(yesterday)
        var rescue: (day: Day, streak: Int)?
        if !todayDone && !days.contains(yesterday) {
            let before = run(yesterday.adding(-1))
            if before > 0 { rescue = (yesterday, before + 1) }
        }
        var longest = 0, current = 0
        var previous: Day?
        for day in days.sorted() {
            current = previous.map { $0.adding(1) == day } == true ? current + 1 : 1
            longest = max(longest, current)
            previous = day
        }
        let week = (0...6).reversed().map { back -> (day: Day, done: Bool) in
            let day = today.adding(-back)
            return (day, days.contains(day))
        }
        return Examined(streak: streak, longest: longest, todayDone: todayDone, rescue: rescue, week: week)
    }

    /// Commitment statuses are only trustworthy on the day they were computed.
    static func commitments(_ snapshot: [String: Any], today: Day) -> [Commitment] {
        let fresh = (snapshot["today"] as? String) == today.description
        guard let list = snapshot["commitments"] as? [Any] else { return [] }
        return list.compactMap { item -> Commitment? in
            guard let o = item as? [String: Any], let id = int(o["id"]), let name = o["name"] as? String else { return nil }
            func optional(_ key: String) -> String? {
                guard let value = o[key] as? String, !value.isEmpty, value != "null" else { return nil }
                return value
            }
            return Commitment(id: id, name: name, emoji: optional("emoji"), color: optional("color"), unit: (o["unit"] as? String) ?? "day",
                              streak: int(o["streak"]) ?? 0, status: fresh ? ((o["status"] as? String) ?? "open") : "unknown",
                              progress: fresh ? ((o["progress"] as? NSNumber)?.doubleValue ?? 0) : 0)
        }
    }

    static func validated(_ snapshot: [String: Any]?) -> [String] {
        (snapshot?["validated"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    static let privateName = "today’s promise"
    private static let unitLabels = ["day": "Daily promise", "week": "Weekly promise", "month": "Monthly promise",
                                     "season": "Seasonal promise", "year": "Yearly promise"]
    static func redacted(_ list: [Commitment]) -> [Commitment] {
        list.map { item in
            var copy = item
            copy.name = unitLabels[item.unit] ?? "Promise"
            copy.emoji = nil
            return copy
        }
    }

    static func situation(_ e: Examined, _ commitments: [Commitment], hideNames: Bool = false) -> (situation: String, vars: [String: String]) {
        let due = commitments.first { $0.status == "due" && $0.streak > 0 } ?? commitments.first { $0.status == "due" }
        let name = due == nil ? "today’s examination" : hideNames ? privateName : due!.name
        var vars = ["streak": String(e.streak), "next": String(e.streak + 1), "days": String(e.week.filter { $0.done }.count), "name": name]
        if let rescue = e.rescue {
            vars["streak"] = String(rescue.streak)
            return ("rescue", vars)
        }
        if e.todayDone { return (milestones.contains(e.streak) ? "milestone" : "done", vars) }
        if e.streak > 0 { return ("due", vars) }
        return (e.longest > 0 ? "comeback" : "fresh", vars)
    }

    /// The same line the page picks for this coach, situation and seed (pickLine in coach-lines.ts).
    static func line(coach: String, situation: String, seed: String, vars: [String: String]) -> CoachLine {
        let lines = (data["lines"] as? [String: Any])?[coach] as? [String: Any]
        guard let options = lines?[situation] as? [[String: Any]], !options.isEmpty else { return CoachLine(text: "", mood: "calm") }
        let pick = options[Int(hash(coach + situation + seed) % UInt32(options.count))]
        let template = (pick["text"] as? String) ?? ""
        return CoachLine(text: fill(template, vars), mood: (pick["mood"] as? String) ?? "calm")
    }

    /// Replaces {word} placeholders; an unknown one becomes empty, as in the page.
    static func fill(_ template: String, _ vars: [String: String]) -> String {
        guard let pattern = try? NSRegularExpression(pattern: "\\{(\\w+)\\}") else { return template }
        var out = "", last = template.startIndex
        for match in pattern.matches(in: template, range: NSRange(template.startIndex..., in: template)) {
            guard let whole = Range(match.range, in: template), let key = Range(match.range(at: 1), in: template) else { continue }
            out += template[last..<whole.lowerBound]
            out += vars[String(template[key])] ?? ""
            last = whole.upperBound
        }
        return out + template[last...]
    }

    /// FNV-1a over UTF-16 code units, identical to hash() in coach-lines.ts.
    static func hash(_ text: String) -> UInt32 {
        var h: UInt32 = 2166136261
        for unit in text.utf16 { h ^= UInt32(unit); h = h &* 16777619 }
        return h
    }

    static let milestones: Set<Int> = [3, 7, 14, 30, 50, 100, 150, 200, 365, 500, 730, 1000]

    static func lampState(_ e: Examined) -> String { e.todayDone ? "lit" : (e.streak > 0 || e.rescue != nil) ? "ember" : "out" }

    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        return double.rounded() == double && abs(double) < 1e15 ? Int(double) : nil
    }
}
