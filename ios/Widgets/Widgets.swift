import SwiftUI
import WidgetKit

/// Home Screen and Lock Screen widgets: SwiftUI ports of android/kotlin/.../Widgets.kt. They read only the
/// streak snapshot, coach choice and privacy switch from the App Group; tapping one opens the app at a route.
@main
struct ExaminedHumanWidgets: WidgetBundle {
    var body: some Widget {
        CoachWidget()
        StreakBoardWidget()
        QuickLogWidget()
    }
}

/// Everything a widget shows, derived for one day from the stored snapshot.
struct WidgetModel {
    let hasData: Bool
    let coach: CoachInfo
    let coachId: String
    let line: CoachLine
    let examined: Examined
    let commitments: [Commitment]
    let route: String

    static func load(_ today: Day) -> WidgetModel {
        let coachId = CoachStore.coach
        let snapshot = CoachStore.snapshot
        let examined = CoachContent.examined(CoachContent.validated(snapshot), today: today)
        let hidden = CoachStore.hideNames
        let all = snapshot.map { CoachContent.commitments($0, today: today) } ?? []
        let (situation, vars) = CoachContent.situation(examined, all, hideNames: hidden)
        let line = snapshot == nil ? CoachLine(text: "Open Examined Human and I will light your lamp.", mood: "sleepy")
            : CoachContent.line(coach: coachId, situation: situation, seed: today.description, vars: vars)
        return WidgetModel(hasData: snapshot != nil, coach: CoachContent.coach(coachId), coachId: coachId, line: line, examined: examined,
                           commitments: hidden ? CoachContent.redacted(all) : all,
                           route: examined.rescue.map { "daily:\($0.day)" } ?? "practice")
    }
}

struct DayEntry: TimelineEntry {
    let date: Date
    let model: WidgetModel
}

/// Today now, and tomorrow from midnight, so a widget rolls over even if the app is never opened.
struct DayProvider: TimelineProvider {
    func placeholder(in context: Context) -> DayEntry { DayEntry(date: Date(), model: .load(.today)) }

    func getSnapshot(in context: Context, completion: @escaping (DayEntry) -> Void) { completion(placeholder(in: context)) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
        let now = Date(), today = Day(now)
        var entries = [DayEntry(date: now, model: .load(today))]
        if let midnight = today.adding(1).at(hour: 0, minute: 0) { entries.append(DayEntry(date: midnight, model: .load(today.adding(1)))) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: Look

enum Palette {
    static let cream = Color(red: 1, green: 0xF8 / 255, blue: 0xF0 / 255)
    static let ink = Color(red: 0x2A / 255, green: 0x20 / 255, blue: 0x18 / 255)
    static let amber = Color(red: 1, green: 0xB3 / 255, blue: 0x47 / 255)
    static let muted = Color(red: 0xF3 / 255, green: 0xE6 / 255, blue: 0xD8 / 255).opacity(0.8)

    static func color(_ hex: String, _ fallback: Color = .gray) -> Color { CoachArt.color(hex) ?? fallback }

    /// The coach colour darkened for small text on the cream bubble (matches --coach-dark in the app).
    static func darker(_ hex: String) -> Color {
        guard let c = CoachArt.rgb(hex) else { return ink }
        return Color(red: (c.red * 255 * 0.55).rounded(.down) / 255, green: (c.green * 255 * 0.55).rounded(.down) / 255,
                     blue: (c.blue * 255 * 0.55).rounded(.down) / 255)
    }

    static func status(_ status: String) -> Color {
        switch status {
        case "done", "pending": return Color(red: 0x5F / 255, green: 0xD3 / 255, blue: 0x8D / 255)
        case "due": return amber
        case "open": return Color(red: 0x8A / 255, green: 0xB4 / 255, blue: 1)
        case "missed": return Color(red: 1, green: 0x8C / 255, blue: 0x9C / 255)
        default: return muted
        }
    }
}

func appLink(_ value: String) -> URL? {
    var parts = URLComponents()
    parts.scheme = "examinedhuman"
    parts.host = "open"
    parts.queryItems = [URLQueryItem(name: "route", value: value)]
    return parts.url
}

func boardCaption(_ e: Examined) -> String {
    if e.rescue != nil { return "Examined days · rescue yesterday" }
    if e.todayDone { return "Examined days · today is lit" }
    return e.streak > 0 ? "Examined days · today open" : "Examine today to begin"
}

func streakCaption(_ e: Examined) -> String {
    if e.rescue != nil { return "rescue yesterday" }
    if e.todayDone { return "day streak" }
    return e.streak > 0 ? "days · today open" : "start today"
}

func statusText(_ status: String) -> String {
    ["done": "kept", "pending": "kept · validate", "due": "due today", "open": "in progress", "rest": "rest day", "missed": "start again"][status] ?? ""
}

/// The number beside the lamp: the streak, or the streak a rescue would restore.
func shownStreak(_ e: Examined) -> Int { e.rescue?.streak ?? e.streak }

// MARK: Coach

struct CoachWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "org.examinedhuman.coach", provider: DayProvider()) { entry in
            CoachWidgetView(model: entry.model)
        }
        .configurationDisplayName("Coach")
        .description("Your Stoic coach and today’s streak")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

struct CoachWidgetView: View {
    let model: WidgetModel
    @Environment(\.widgetFamily) private var family

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Group {
                switch family {
                case .systemSmall:
                    SmallCoach(model: model).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .systemMedium:
                    MediumCoach(model: model, coachSize: min(size.height - 4, size.width * 0.4, 160), fill: true)
                default:
                    let rows = min(max(Int((size.height - 250) / 47), 0), 4)
                    VStack(spacing: 0) {
                        MediumCoach(model: model, coachSize: min(size.width * 0.42, size.height - 64 - CGFloat(rows) * 47, 180), fill: false)
                        VStack(spacing: 0) {
                            WeekRow(examined: model.examined)
                            if rows > 0 { Spacer().frame(height: 8) }
                            CommitmentList(items: Array(model.commitments.sorted { $0.streak > $1.streak }.prefix(rows)), accent: model.coach.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .containerBackground(Palette.color(model.coach.tint), for: .widget)
        .widgetURL(appLink(model.route))
    }
}

struct SmallCoach: View {
    let model: WidgetModel

    var body: some View {
        VStack(spacing: 2) {
            CoachFigure(coach: model.coachId, mood: model.line.mood).frame(width: 64, height: 64)
                .accessibilityLabel(model.coach.name)
            HStack(spacing: 4) {
                LampFigure(state: CoachContent.lampState(model.examined)).frame(width: 26, height: 26)
                Text("\(shownStreak(model.examined))").font(.system(size: 24, weight: .bold)).foregroundStyle(Palette.amber)
            }
            Text(streakCaption(model.examined)).font(.system(size: 11)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        }
    }
}

/// The coach stands on the widget's bottom edge, like a mascot peeking in, with a speech bubble beside him.
struct MediumCoach: View {
    let model: WidgetModel
    let coachSize: CGFloat
    let fill: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            CoachFigure(coach: model.coachId, mood: model.line.mood).frame(width: max(coachSize, 1), height: max(coachSize, 1))
                .accessibilityLabel(model.coach.name)
            VStack(alignment: .leading, spacing: 6) {
                if fill { Spacer(minLength: 0) }
                HStack(alignment: .top, spacing: 0) {
                    BubbleTail().fill(Palette.cream).frame(width: 9, height: 16).padding(.top, 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.coach.short.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.darker(model.coach.accent))
                        Text(model.line.text).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(4)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.cream, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                HStack(spacing: 5) {
                    LampFigure(state: CoachContent.lampState(model.examined)).frame(width: 26, height: 26)
                    Text("\(shownStreak(model.examined))").font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.amber)
                    Text(streakCaption(model.examined)).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                }
                .padding(.leading, 9)
                if fill { Spacer(minLength: 0) }
            }
            .padding(.top, 12)
            .padding(.trailing, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil)
        }
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .bottomLeading)
    }
}

/// The speech bubble's tail, pointing at the coach.
struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct WeekRow: View {
    let examined: Examined

    var body: some View {
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        HStack(spacing: 0) {
            ForEach(examined.week.indices, id: \.self) { index in
                let entry = examined.week[index]
                let label = "\(entry.day): \(entry.done ? "examined" : "not examined")"
                VStack(spacing: 2) {
                    Text(symbols[entry.day.weekday]).font(.system(size: 10)).foregroundStyle(Palette.muted)
                    if entry.done {
                        LampFigure(state: "lit").frame(width: 20, height: 20)
                    } else {
                        Circle().fill(Color.white.opacity(0.2)).frame(width: 10, height: 10).frame(width: 20, height: 20)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
            }
        }
    }
}

struct CommitmentList: View {
    let items: [Commitment]
    let accent: String

    var body: some View {
        VStack(spacing: 5) {
            ForEach(items.indices, id: \.self) { index in CommitmentRow(item: items[index], accent: accent) }
        }
    }
}

struct CommitmentRow: View {
    let item: Commitment
    let accent: String

    var body: some View {
        let lit = item.status == "done" || item.status == "pending"
        HStack(spacing: 0) {
            Text(item.emoji ?? String(item.name.prefix(1)).uppercased())
                .font(.system(size: item.emoji == nil ? 12 : 14, weight: .bold))
                .foregroundStyle(Palette.cream)
                .frame(width: 26, height: 26)
                .background(Palette.color(item.color ?? accent, Palette.color(accent)).opacity(0.6), in: Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.cream).lineLimit(1)
                let status = statusText(item.status)
                if !status.isEmpty { Text(status).font(.system(size: 11)).foregroundStyle(Palette.status(item.status)) }
            }
            .padding(.leading, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            LampFigure(state: lit ? "lit" : item.streak > 0 ? "ember" : "out").frame(width: 20, height: 20)
            Text("\(item.streak)").font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.amber).padding(.leading, 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: Streak board

struct StreakBoardWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "org.examinedhuman.board", provider: DayProvider()) { entry in
            StreakBoardView(model: entry.model)
        }
        .configurationDisplayName("Streak board")
        .description("Every streak at a glance, with what is due today")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

struct StreakBoardView: View {
    let model: WidgetModel
    private static let order = ["due": 0, "open": 1, "missed": 2, "pending": 3, "done": 4, "rest": 5]

    var body: some View {
        GeometryReader { proxy in
            let rows = min(max(Int((proxy.size.height - 70) / 47), 1), 6)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    CoachFigure(coach: model.coachId, mood: model.line.mood).frame(width: 34, height: 34).accessibilityLabel(model.coach.name)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Streaks").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.cream)
                        Text(boardCaption(model.examined)).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                    .padding(.leading, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    LampFigure(state: CoachContent.lampState(model.examined)).frame(width: 26, height: 26)
                    Text("\(shownStreak(model.examined))").font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.amber).padding(.leading, 4)
                }
                Spacer().frame(height: 8)
                if !model.hasData {
                    Text(model.line.text).font(.system(size: 12)).foregroundStyle(Palette.muted)
                } else if model.commitments.isEmpty {
                    Text("No recurring commitments yet.").font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                let sorted = model.commitments.sorted {
                    let a = Self.order[$0.status] ?? 6, b = Self.order[$1.status] ?? 6
                    return a != b ? a < b : $0.streak > $1.streak
                }
                CommitmentList(items: Array(sorted.prefix(rows)), accent: model.coach.accent)
                Spacer(minLength: 0)
            }
            .padding(12)
        }
        .containerBackground(Palette.color(model.coach.tint), for: .widget)
        .widgetURL(appLink("practice"))
    }
}

// MARK: Quick log

struct QuickLogWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "org.examinedhuman.quick", provider: DayProvider()) { entry in
            QuickLogView(coachId: entry.model.coachId)
        }
        .configurationDisplayName("Quick log")
        .description("One tap to tell your coach what to log")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

/// One tap opens the app with the coach's message box ready. Shows the chosen coach only.
struct QuickLogView: View {
    let coachId: String
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let coach = CoachContent.coach(coachId)
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "text.bubble").font(.system(size: 22, weight: .semibold))
                }
                .accessibilityLabel("Log with \(coach.short)")
            case .accessoryRectangular:
                HStack(spacing: 6) {
                    Image(systemName: "text.bubble").font(.system(size: 20, weight: .semibold))
                    Text("Log with \(coach.short)…").font(.headline).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .systemSmall:
                VStack(spacing: 8) {
                    CoachFigure(coach: coachId, mood: "calm").frame(width: 72, height: 72)
                    Text("Log with \(coach.short)…").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Palette.cream, in: Capsule())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Log with \(coach.short)")
            default:
                HStack(spacing: 6) {
                    CoachFigure(coach: coachId, mood: "calm").frame(width: 56, height: 56)
                    Text("Log with \(coach.short)…").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.cream, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .padding(.horizontal, 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Log with \(coach.short)")
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryCircular || family == .accessoryRectangular { Color.clear } else { Palette.color(coach.tint) }
        }
        .widgetURL(appLink("coach"))
    }
}
