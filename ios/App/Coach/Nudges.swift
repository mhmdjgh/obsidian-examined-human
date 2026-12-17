import BackgroundTasks
import UIKit
import UserNotifications

/// Streak nudges with the Android app's anti-fatigue rules (android/kotlin/.../Nudges.kt). A nudge is shown
/// only if ALL hold:
/// 1. Nudges are switched on by the person, and this kind of nudge is on.
/// 2. They are not paused (three unanswered nudges in a row pause them).
/// 3. That day's cap (1 by default, 2 at most) is not used up, and it is not quiet hours.
/// 4. A streak the person chose to guard is at risk (the weekly letter needs an examined day in the week).
///
/// iOS cannot run code when a nudge is due, so the app plans the coming nudges ahead from the last streak
/// snapshot, writing each one's words for its own day, and plans again whenever it runs: after a save, when
/// opened, and in background refreshes that re-read the database. The pause rule is kept by never planning more
/// than the nudges the person may still leave unanswered; the one after them records the pause instead.
enum Nudges {
    static let kinds = ["evening", "rescue", "weekly"]
    static let refreshTask = "org.examinedhuman.app.refresh"
    /// Days ahead to plan; replanning on every run keeps the words current.
    static let horizon = 8
    private static let planKey = "nudges.plan"
    private static let lock = NSRecursiveLock()

    /// One nudge the app means iOS to show.
    struct Nudge: Equatable {
        let kind: String
        let day: Day
        let fire: Date
        let coach: String
        /// "Marcus · 12-day streak on the line"
        let title: String
        let text: String
        let mood: String
        let route: String
        /// Not shown: the nudge that would come after three unanswered ones, which pauses nudges instead.
        let pauses: Bool
    }

    /// What a plan depends on, so tests can run it without the App Group.
    struct Inputs {
        var settings: [String: Any]
        var snapshot: [String: Any]?
        var savedCoach: String
        var paused: Bool
        var ignored: Int
        var pendingAck: Bool
        var hideNames: Bool
        var fired: (Day) -> Int

        static var stored: Inputs {
            Inputs(settings: CoachStore.nudges, snapshot: CoachStore.snapshot, savedCoach: CoachStore.coach, paused: CoachStore.paused,
                   ignored: CoachStore.ignored, pendingAck: CoachStore.pendingAck, hideNames: CoachStore.hideNames, fired: CoachStore.firedOn)
        }
    }

    // MARK: Planning (pure)

    static func plan(_ inputs: Inputs, now: Date, calendar: Calendar = .current) -> [Nudge] {
        let settings = inputs.settings
        guard bool(settings["enabled"]) == true, !inputs.paused else { return [] }
        // Android pauses on the nudge after three unanswered ones: every nudge after the first unanswered one adds one.
        var budget = 3 - inputs.ignored - (inputs.pendingAck ? 1 : 0)
        let today = Day(now, calendar: calendar)
        var candidates: [(fire: Date, order: Int, kind: String, day: Day)] = []
        for (order, kind) in kinds.enumerated() {
            let s = settings[kind] as? [String: Any] ?? [:]
            guard bool(s["on"]) == true else { continue }
            let at = clock(s["time"] as? String) ?? (hour: 20, minute: 30)
            let days: Set<Int>
            switch kind {
            case "evening": days = (s["days"] as? [Any]).map { Set($0.compactMap { Bridge.int($0) }) } ?? Set(0...6)
            case "weekly": days = [Bridge.int(s["day"]) ?? 0]
            default: days = Set(0...6)
            }
            for offset in 0..<horizon {
                let day = today.adding(offset)
                guard days.contains(day.weekday), let fire = day.at(hour: at.hour, minute: at.minute, calendar: calendar), fire > now else { continue }
                candidates.append((fire, order, kind, day))
            }
        }
        candidates.sort { $0.fire != $1.fire ? $0.fire < $1.fire : $0.order < $1.order }
        let quiet = settings["quiet"] as? [String: Any] ?? [:]
        let start = clock(quiet["start"] as? String) ?? (hour: 22, minute: 0), end = clock(quiet["end"] as? String) ?? (hour: 8, minute: 0)
        let cap = min(max(Bridge.int(settings["maxPerDay"]) ?? 1, 1), 2)
        var planned: [Day: Int] = [:]
        var out: [Nudge] = []
        for candidate in candidates {
            let wall = calendar.dateComponents([.hour, .minute], from: candidate.fire)
            if inQuiet((wall.hour ?? 0) * 60 + (wall.minute ?? 0), start: start.hour * 60 + start.minute, end: end.hour * 60 + end.minute) { continue }
            if (planned[candidate.day] ?? 0) + inputs.fired(candidate.day) >= cap { continue }
            guard let nudge = compose(candidate.kind, day: candidate.day, fire: candidate.fire, inputs) else { continue }
            if budget <= 0 {
                out.append(Nudge(kind: nudge.kind, day: nudge.day, fire: nudge.fire, coach: nudge.coach, title: nudge.title, text: nudge.text,
                                 mood: nudge.mood, route: nudge.route, pauses: true))
                break
            }
            out.append(nudge)
            planned[candidate.day, default: 0] += 1
            budget -= 1
        }
        return out
    }

    /// The nudge for `day`, worded as the Android app words it when it posts; nil when its streak is not at risk.
    static func compose(_ kind: String, day: Day, fire: Date, _ inputs: Inputs, preview: Bool = false) -> Nudge? {
        let examined = CoachContent.examined(CoachContent.validated(inputs.snapshot), today: day)
        let commitments = inputs.snapshot.map { CoachContent.commitments($0, today: day) } ?? []
        let coach = voice(inputs.settings, saved: inputs.savedCoach, day: day)
        var vars = ["streak": String(examined.streak), "days": String(examined.week.filter { $0.done }.count),
                    "next": String(examined.streak + 1), "name": "today’s examination"]
        var route = "practice"
        let situation: String, title: String
        switch kind {
        case "evening":
            let evening = inputs.settings["evening"] as? [String: Any]
            let guarded = (evening?["guard"] as? [Any])?.map { ($0 as? String) ?? Bridge.int($0).map(String.init) ?? "" } ?? ["examined"]
            let atRisk = guarded.contains("examined") && !examined.todayDone && examined.streak > 0
            let due = commitments.filter { guarded.contains(String($0.id)) && $0.status == "due" && $0.streak > 0 }
            if !preview && !atRisk && due.isEmpty { return nil }
            if let top = due.max(by: { $0.streak < $1.streak }) {
                vars["name"] = inputs.hideNames ? CoachContent.privateName : top.name
                if !atRisk { vars["streak"] = String(top.streak) }
            }
            situation = "evening"
            title = "\(vars["streak"] ?? "0")-day streak on the line"
        case "rescue":
            if !preview && examined.rescue == nil { return nil }
            if let rescue = examined.rescue {
                vars["streak"] = String(rescue.streak)
                route = "daily:\(rescue.day)"
            }
            situation = "morningAfter"
            title = "Yesterday can still be saved"
        default:
            // A letter about an empty week reads as a reproach to someone who has drifted away: stay silent.
            if !preview && !examined.week.contains(where: { $0.done }) { return nil }
            situation = "weekly"
            title = "A letter for your week"
        }
        let line = CoachContent.line(coach: coach, situation: situation, seed: day.description + kind, vars: vars)
        return Nudge(kind: kind, day: day, fire: fire, coach: coach, title: "\(CoachContent.coach(coach).short) · \(title)", text: line.text,
                     mood: line.mood, route: route, pauses: false)
    }

    static func voice(_ settings: [String: Any], saved: String, day: Day) -> String {
        let chosen = settings["voice"] as? String ?? "rotate"
        if CoachStore.coaches.contains(chosen) { return chosen }
        if chosen == "rotate" { return CoachStore.coaches[day.dayOfYear % CoachStore.coaches.count] }
        return saved
    }

    /// Minutes since midnight. Quiet hours may wrap past midnight; equal ends mean none.
    static func inQuiet(_ now: Int, start: Int, end: Int) -> Bool {
        if start == end { return false }
        return start < end ? now >= start && now < end : now >= start || now < end
    }

    static func clock(_ text: String?) -> (hour: Int, minute: Int)? {
        guard let text = CoachHost.isTime(text) else { return nil }
        let parts = text.split(separator: ":")
        return (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        if let text = value as? String { return ["true": true, "false": false][text.lowercased()] }
        return nil
    }

    // MARK: The stored plan

    private struct Planned: Codable {
        let id: String
        let day: String
        let fire: Date
        let pauses: Bool
    }

    private static var stored: [Planned] {
        get {
            guard let data = UserDefaults.standard.data(forKey: planKey) else { return [] }
            return (try? JSONDecoder().decode([Planned].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: planKey) }
    }

    /// Counts the planned nudges whose time has come, in order, as Android counts each one it posts.
    private static func replay(now: Date) {
        var waiting: [Planned] = []
        for item in stored.sorted(by: { $0.fire < $1.fire }) {
            guard item.fire <= now else { waiting.append(item); continue }
            CoachStore.noteUnanswered()
            if !item.pauses, let day = Day(item.day) { CoachStore.recordFired(day) }
        }
        stored = waiting
    }

    // MARK: Scheduling

    /// Plans the coming nudges again from the stored settings and snapshot.
    static func reschedule(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        replay(now: now)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: pendingIdentifiers())
        guard authorized() else {
            stored = []
            return
        }
        let calendar = Calendar.current
        var kept: [Planned] = []
        for nudge in plan(.stored, now: now, calendar: calendar) {
            let id = "plan.\(nudge.kind).\(nudge.day)"
            kept.append(Planned(id: id, day: nudge.day.description, fire: nudge.fire, pauses: nudge.pauses))
            if !nudge.pauses { center.add(request(nudge, id: id, at: nudge.fire, calendar: calendar)) }
        }
        stored = kept
        scheduleRefresh(before: kept.first?.fire)
    }

    /// The app came to the front: the person is engaged, so unanswered nudges no longer count.
    static func appOpened() {
        DispatchQueue.global(qos: .utility).async {
            lock.lock()
            defer { lock.unlock() }
            replay(now: Date())
            CoachStore.acknowledge()
            reschedule()
        }
    }

    /// "Not now" on a nudge: answered, without opening the app.
    static func dismissed() {
        lock.lock()
        defer { lock.unlock() }
        replay(now: Date())
        CoachStore.acknowledge()
        reschedule()
    }

    /// Settings → Nudges → Preview: shows one now, skipping every rule. False without permission.
    static func preview(_ kind: String) -> Bool {
        guard authorized() else { return false }
        let now = Date()
        guard let nudge = compose(kind, day: Day(now), fire: now, .stored, preview: true) else { return false }
        UNUserNotificationCenter.current().add(request(nudge, id: "preview.\(UUID().uuidString)", at: nil, calendar: .current))
        return true
    }

    private static func request(_ nudge: Nudge, id: String, at fire: Date?, calendar: Calendar) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = nudge.title
        content.body = nudge.text
        content.categoryIdentifier = "nudge.\(nudge.coach)"
        content.threadIdentifier = nudge.kind == "weekly" ? "letters" : "streaks"
        content.userInfo = ["route": nudge.route]
        let letter = nudge.kind == "weekly"
        content.sound = letter ? nil : .default
        content.interruptionLevel = letter ? .passive : .active
        if let png = CoachArt.portrait(coach: nudge.coach, mood: nudge.mood) {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("coach-\(UUID().uuidString).png")
            if (try? png.write(to: file)) != nil, let attachment = try? UNNotificationAttachment(identifier: "coach", url: file) {
                content.attachments = [attachment]
            }
        }
        let trigger = fire.map {
            UNCalendarNotificationTrigger(dateMatching: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: $0), repeats: false)
        }
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }

    /// "Open" and "Not now", and what a lock screen that hides previews shows instead of the words.
    static func registerCategories() {
        let open = UNNotificationAction(identifier: "open", title: "Open", options: [.foreground])
        let later = UNNotificationAction(identifier: "later", title: "Not now", options: [])
        let categories = CoachStore.coaches.map { id in
            UNNotificationCategory(identifier: "nudge.\(id)", actions: [open, later], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "\(CoachContent.coach(id).short) has a note for you", options: [])
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories))
    }

    // MARK: Permission

    /// What a completion handler hands back to a caller waiting on a semaphore.
    private final class Answer<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private static func settings() -> UNNotificationSettings? {
        let done = DispatchSemaphore(value: 0)
        let answer = Answer<UNNotificationSettings?>(nil)
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            answer.value = settings
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
        return answer.value
    }

    private static func pendingIdentifiers() -> [String] {
        let done = DispatchSemaphore(value: 0)
        let answer = Answer<[String]>([])
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            answer.value = requests.map { $0.identifier }.filter { $0.hasPrefix("plan.") }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
        return stored.map { $0.id } + answer.value
    }

    static func authorized() -> Bool {
        guard let status = settings()?.authorizationStatus else { return false }
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    /// As the page names it: granted, denied or prompt.
    static func permission() -> String {
        switch settings()?.authorizationStatus {
        case .authorized?, .provisional?, .ephemeral?: return "granted"
        case .denied?: return "denied"
        default: return "prompt"
        }
    }

    static func requestPermission(_ done: @escaping () -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            reschedule()
            done()
        }
    }

    // MARK: Background refresh

    static func registerBackground() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTask, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return task.setTaskCompleted(success: false) }
            refresh(task)
        }
    }

    /// Asks iOS for a chance to re-read the database a while before the next nudge.
    private static func scheduleRefresh(before next: Date?) {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        let soon = Date(timeIntervalSinceNow: 15 * 60)
        request.earliestBeginDate = next.map { max(soon, $0.addingTimeInterval(-90 * 60)) } ?? Date(timeIntervalSinceNow: 6 * 3600)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshTask)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func refresh(_ task: BGAppRefreshTask) {
        let work = DispatchWorkItem {
            // A day validated on another device shows up in the synced database: drop a nudge about it.
            if let dates = DbProbe.validatedDates() { CoachStore.replaceValidated(dates) }
            reschedule()
            CoachHost.refreshWidgets()
        }
        task.expirationHandler = { work.cancel() }
        work.notify(queue: .global(qos: .utility)) { task.setTaskCompleted(success: !work.isCancelled) }
        DispatchQueue.global(qos: .utility).async(execute: work)
    }
}
