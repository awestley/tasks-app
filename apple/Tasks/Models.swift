import Foundation

/// Work and personal tasks are kept apart: the apps show one space at a time.
enum Space: String, CaseIterable, Identifiable, Sendable {
    case personal, work
    var id: String { rawValue }
    var name: String { self == .work ? "Work" : "Personal" }
    var symbol: String { self == .work ? "briefcase" : "house" }
    var other: Space { self == .work ? .personal : .work }
}
struct Project: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var color: String
    var space: String? = "personal"
    /// "project" or "list". Older servers leave it out, which means a project.
    var kind: String? = "project"
    /// In display order. Older servers leave it out.
    var headings: [Heading]? = []
    /// Deep think: the definition of done, a one-line why, and active, someday or dropped. Plain projects leave them out.
    var outcome: String? = nil
    var why: String? = nil
    var state: String? = nil
    /// The named final task: finishing it is the done.
    var final_task_id: String? = nil
    /// The one startable step Today shows.
    var next_task_id: String? = nil
    /// A key from `ProjectIcon.all`, or nil for the default mark: # for a project, the pie for a list. Older servers leave it out.
    var icon: String? = nil
    var inSpace: Space { Space(rawValue: space ?? "") ?? .personal }
    /// Lists keep checked items in view and show their progress as a pie.
    var isList: Bool { kind == "list" }
    var sortedHeadings: [Heading] { headings ?? [] }
    /// "list" or "project", for interface copy.
    var noun: String { isList ? "list" : "project" }
    /// A goal has a state; plain projects have none. The server sets active when an outcome or final task is set.
    var isGoal: Bool { !isList && state != nil }
    /// Only active goals put a next step in Today. Someday and dropped goals show only on their own page.
    var isActiveGoal: Bool { isGoal && state == "active" }
    var outcomeLine: String? { outcome.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
    var whyLine: String? { why.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
    /// The SF Symbol of the chosen icon, or nil for the default mark and for keys this version does not know.
    var symbol: String? { icon.flatMap { ProjectIcon.byKey[$0]?.symbol } }
}
/// An icon a project or list can show in place of its default mark. The keys, order and labels match the web app and the API.
struct ProjectIcon: Identifiable, Hashable {
    let key: String
    let symbol: String
    let label: String
    var id: String { key }
    static let all: [ProjectIcon] = [
        ProjectIcon(key: "home", symbol: "house", label: "Home"),
        ProjectIcon(key: "briefcase", symbol: "briefcase", label: "Briefcase"),
        ProjectIcon(key: "building", symbol: "building.2", label: "Building"),
        ProjectIcon(key: "cart", symbol: "cart", label: "Cart"),
        ProjectIcon(key: "bag", symbol: "bag", label: "Bag"),
        ProjectIcon(key: "gift", symbol: "gift", label: "Gift"),
        ProjectIcon(key: "package", symbol: "shippingbox", label: "Package"),
        ProjectIcon(key: "plane", symbol: "airplane", label: "Plane"),
        ProjectIcon(key: "suitcase", symbol: "suitcase", label: "Suitcase"),
        ProjectIcon(key: "car", symbol: "car", label: "Car"),
        ProjectIcon(key: "bike", symbol: "bicycle", label: "Bike"),
        ProjectIcon(key: "map", symbol: "map", label: "Map"),
        ProjectIcon(key: "globe", symbol: "globe", label: "Globe"),
        ProjectIcon(key: "tent", symbol: "tent", label: "Tent"),
        ProjectIcon(key: "book", symbol: "book", label: "Book"),
        ProjectIcon(key: "graduation", symbol: "graduationcap", label: "Graduation cap"),
        ProjectIcon(key: "lightbulb", symbol: "lightbulb", label: "Light bulb"),
        ProjectIcon(key: "brain", symbol: "brain", label: "Brain"),
        ProjectIcon(key: "heart", symbol: "heart", label: "Heart"),
        ProjectIcon(key: "health", symbol: "stethoscope", label: "Stethoscope"),
        ProjectIcon(key: "dumbbell", symbol: "dumbbell", label: "Dumbbell"),
        ProjectIcon(key: "utensils", symbol: "fork.knife", label: "Fork and knife"),
        ProjectIcon(key: "coffee", symbol: "cup.and.saucer", label: "Coffee"),
        ProjectIcon(key: "dollar", symbol: "dollarsign", label: "Dollar"),
        ProjectIcon(key: "card", symbol: "creditcard", label: "Card"),
        ProjectIcon(key: "chart", symbol: "chart.line.uptrend.xyaxis", label: "Chart"),
        ProjectIcon(key: "code", symbol: "chevron.left.forwardslash.chevron.right", label: "Code"),
        ProjectIcon(key: "laptop", symbol: "laptopcomputer", label: "Laptop"),
        ProjectIcon(key: "phone", symbol: "phone", label: "Phone"),
        ProjectIcon(key: "mail", symbol: "envelope", label: "Mail"),
        ProjectIcon(key: "calendar", symbol: "calendar", label: "Calendar"),
        ProjectIcon(key: "users", symbol: "person.2", label: "People"),
        ProjectIcon(key: "user", symbol: "person", label: "Person"),
        ProjectIcon(key: "paw", symbol: "pawprint", label: "Paw"),
        ProjectIcon(key: "leaf", symbol: "leaf", label: "Leaf"),
        ProjectIcon(key: "tree", symbol: "tree", label: "Tree"),
        ProjectIcon(key: "sun", symbol: "sun.max", label: "Sun"),
        ProjectIcon(key: "moon", symbol: "moon", label: "Moon"),
        ProjectIcon(key: "wrench", symbol: "wrench.and.screwdriver", label: "Tools"),
        ProjectIcon(key: "hammer", symbol: "hammer", label: "Hammer"),
        ProjectIcon(key: "paint", symbol: "paintbrush", label: "Brush"),
        ProjectIcon(key: "music", symbol: "music.note", label: "Music"),
        ProjectIcon(key: "camera", symbol: "camera", label: "Camera"),
        ProjectIcon(key: "film", symbol: "film", label: "Film"),
        ProjectIcon(key: "game", symbol: "gamecontroller", label: "Game controller"),
        ProjectIcon(key: "star", symbol: "star", label: "Star"),
        ProjectIcon(key: "flag", symbol: "flag", label: "Flag"),
        ProjectIcon(key: "target", symbol: "target", label: "Target"),
        ProjectIcon(key: "trophy", symbol: "trophy", label: "Trophy"),
        ProjectIcon(key: "bell", symbol: "bell", label: "Bell"),
        ProjectIcon(key: "file", symbol: "doc.text", label: "Document"),
        ProjectIcon(key: "folder", symbol: "folder", label: "Folder"),
        ProjectIcon(key: "archive", symbol: "archivebox", label: "Archive"),
        ProjectIcon(key: "clipboard", symbol: "list.clipboard", label: "Clipboard"),
        ProjectIcon(key: "checklist", symbol: "checklist", label: "Checklist"),
        ProjectIcon(key: "sparkles", symbol: "sparkles", label: "Sparkles"),
        ProjectIcon(key: "bolt", symbol: "bolt", label: "Bolt"),
        ProjectIcon(key: "shield", symbol: "shield", label: "Shield"),
        ProjectIcon(key: "key", symbol: "key", label: "Key"),
    ]
    static let byKey: [String: ProjectIcon] = Dictionary(all.map { ($0.key, $0) }) { first, _ in first }
}
/// Groups the tasks of a project or list, such as Clothes in a packing list.
struct Heading: Codable, Identifiable, Hashable {
    let id: String
    var project_id: String
    var name: String
    var position: Int
}
/// The answer to a change of several tasks at once.
struct BulkOutcome: Decodable {
    let changed: Int
    let failed: Int
}
struct ChecklistItem: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var title = ""
    var completed = false
}
struct TodoTask: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var description: String
    var project_id: String?
    /// A heading in the task's project, or nil.
    var heading_id: String?
    /// Always the project's space when the task is in a project.
    var space: String? = "personal"
    var due_date: String?
    var due_time: String?
    var time_zone: String
    var reminder_minutes: Int?
    var priority: Int
    var labels: [String]
    var checklist: [ChecklistItem]
    var recurrence: String?
    /// Set on a completed recurring task once its next occurrence exists.
    var successor_id: String?
    var alert_style: String? = "notification"
    var snoozed_until: String?
    var completed: Bool
    var version: Int
    var created_at: String?
    var completed_at: String?
    /// If-then text, such as "After lunch, I send the NDA".
    var cue: String? = nil
    /// An estimate, labeled as a guess.
    var effort_minutes: Int? = nil
    /// How many times the due date moved later.
    var push_count: Int? = nil
    /// The plan draft that created it.
    var origin: String? = nil
    var isAlarm: Bool { alert_style == "alarm" }
    /// A checked recurring item whose next occurrence exists: lists show only the next one.
    var isSuperseded: Bool { completed && successor_id != nil }
    var inSpace: Space { Space(rawValue: space ?? "") ?? .personal }
    /// Waiting on someone else, so it stays out of Today.
    var isWaiting: Bool { labels.contains { $0.caseInsensitiveCompare(TodoTask.waitingLabel) == .orderedSame } }
    static let waitingLabel = "waiting"
    /// Pushed back often enough to offer the Stuck action.
    var isStuck: Bool { !completed && (push_count ?? 0) >= 3 }
    var cueText: String? { cue.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
    /// The due time as an instant, read in the task's own time zone.
    var dueInstant: Date? {
        guard let due_date, let due_time, let zone = TimeZone(identifier: time_zone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = due_date.split(separator: "-").compactMap { Int($0) }
        let clock = due_time.split(separator: ":").compactMap { Int($0) }
        guard day.count == 3, clock.count == 2 else { return nil }
        return calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: clock[0], minute: clock[1]))
    }
    var reminderInstant: Date? {
        guard !completed, let reminder_minutes, let due = dueInstant else { return nil }
        return due.addingTimeInterval(-Double(reminder_minutes) * 60)
    }
    var snoozedInstant: Date? {
        guard !completed, let snoozed_until else { return nil }
        return ServerDate.parse(snoozed_until)
    }
}
/// The server sends UTC times without an offset, sometimes with fractional seconds.
enum ServerDate {
    static func parse(_ value: String) -> Date? {
        var text = value.split(separator: ".").first.map(String.init) ?? value
        if !text.hasSuffix("Z") && !text.contains("+") { text += "Z" }
        return try? Date(text, strategy: .iso8601)
    }
}
struct NotificationPreferences: Codable, Equatable {
    var summary_time: String?
    var summary_zone = TimeZone.current.identifier
    var overdue_minutes: Int?
    var time_sensitive_priority = 1
    /// Daily check-in time in summary_zone; nil turns the check-in off.
    var checkin_time: String?
    /// Follow-up kinds (start, stuck, almost, checkin). nil from a server without follow-ups.
    var followups: [String: FollowUpPreference]?
    /// Read only: follow-ups are sent from planning phase 3.
    var followups_active: Bool?
    enum CodingKeys: String, CodingKey {
        case summary_time, summary_zone, overdue_minutes, time_sensitive_priority, checkin_time, followups, followups_active
    }
    /// Sends only what the server accepts. nil values are sent as null, so turning something off reaches the server.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(summary_time, forKey: .summary_time)
        try container.encode(summary_zone, forKey: .summary_zone)
        try container.encode(overdue_minutes, forKey: .overdue_minutes)
        try container.encode(time_sensitive_priority, forKey: .time_sensitive_priority)
        // A server without follow-ups rejects these fields.
        guard let followups else { return }
        try container.encode(checkin_time, forKey: .checkin_time)
        try container.encode(followups, forKey: .followups)
    }
}
/// One follow-up kind's setting. A kind pauses after 3 unanswered in a row.
struct FollowUpPreference: Codable, Equatable {
    var on = true
    var paused = false
    var paused_at: String?
    enum CodingKeys: String, CodingKey { case on, paused, paused_at }
    init() {}
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        on = try container.decodeIfPresent(Bool.self, forKey: .on) ?? true
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        paused_at = try container.decodeIfPresent(String.self, forKey: .paused_at)
    }
    /// The server accepts on, and paused: false to resume. Resuming clears paused but keeps paused_at until the server answers.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(on, forKey: .on)
        if !paused && paused_at != nil { try container.encode(false, forKey: .paused) }
    }
}
struct Profile: Codable {
    let id: String
    let name: String
    let email: String
}
/// The sign-in methods a server offers, from GET /auth/config.
struct AuthConfig: Codable {
    /// Sign in with Apple on the web.
    let apple_enabled: Bool
    /// Sign in with Apple in these apps. Older servers leave it out and offer both or neither.
    let apple_native_enabled: Bool?
    /// Only development servers on this computer offer it.
    let dev_login: Bool
    var appleNative: Bool { apple_native_enabled ?? apple_enabled }
}
struct AppleChallenge: Codable {
    let challenge_id: String
    let nonce: String
}
struct AccessToken: Codable {
    let access_token: String
}
struct PersonalToken: Codable, Identifiable {
    let id: String
    let name: String
    let expires_at: String
}
struct CreatedToken: Codable { let token: String }
struct DeviceSession: Codable, Identifiable {
    let id: String
    let kind: String
    let current: Bool
}
struct TaskDraft: Encodable {
    var title = ""
    var description = ""
    var project_id: String?
    /// Always sent, so a task moved to another project leaves its heading behind.
    var heading_id: String?
    var due_date: String?
    var due_time: String?
    var time_zone = TimeZone.current.identifier
    var reminder_minutes: Int?
    var priority = 4
    var labels: [String] = []
    var checklist: [ChecklistItem] = []
    var recurrence: String?
    var alert_style = "notification"
    var version: Int?
    /// Set for a new task; a project decides it otherwise.
    var space: String?
    /// Set by a client that wants a retried create to return the same task.
    var id: String?
    enum CodingKeys: String, CodingKey { case id, title, description, project_id, heading_id, due_date, priority, labels, checklist, recurrence, version, due_time, time_zone, reminder_minutes, alert_style, space }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(description, forKey: .description)
        try container.encode(project_id, forKey: .project_id)
        try container.encode(heading_id, forKey: .heading_id)
        try container.encode(due_date, forKey: .due_date)
        try container.encode(due_time, forKey: .due_time)
        try container.encode(time_zone, forKey: .time_zone)
        try container.encode(reminder_minutes, forKey: .reminder_minutes)
        try container.encode(priority, forKey: .priority)
        try container.encode(labels, forKey: .labels)
        try container.encode(checklist, forKey: .checklist)
        try container.encode(recurrence, forKey: .recurrence)
        try container.encode(alert_style, forKey: .alert_style)
        try container.encodeIfPresent(version, forKey: .version)
        try container.encodeIfPresent(space, forKey: .space)
        try container.encodeIfPresent(id, forKey: .id)
    }
}
enum DateOnly {
    // Formatters are slow to create, and these dates are read for every task on every render.
    static let formatter: DateFormatter = {
        let result = DateFormatter()
        result.calendar = Calendar(identifier: .gregorian)
        result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = .autoupdatingCurrent
        result.dateFormat = "yyyy-MM-dd"
        return result
    }()
    static func string(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ string: String) -> Date { formatter.date(from: string) ?? Date() }
}

struct ParsedTask: Decodable {
    let title: String
    let due_date: String?
    let due_time: String?
    let time_zone: String
    let reminder_minutes: Int?
    let recurrence: String?
    let priority: Int?
    let labels: [String]
    let project_id: String?
    let recognized: [String]
    /// The recognized words with what each set (date, time, recurrence, priority, project, label,
    /// reminder). Older servers send only `recognized`.
    let tokens: [ParsedToken]?
}
struct ParsedToken: Decodable { let kind: String; let text: String }
struct AgentAvailability: Codable { var available: Bool; var servers: [String] }
struct AgentAction: Codable, Hashable { var server: String; var tool: String; var ok: Bool }
/// One request to the server's agent to work on a task.
struct AgentRun: Codable, Identifiable, Hashable {
    let id: String
    var status: String
    var summary: String
    var actions: [AgentAction]
    var error: String?
    /// "flesh_out", or one of the Stuck modes: "split", "draft", "time_limit". Older servers leave it out.
    var mode: String? = nil
    /// What a Stuck run suggests. Nothing changes until it is accepted.
    var proposal: StuckProposal? = nil
    /// nil, "pending", "accepted" or "rejected".
    var proposal_status: String? = nil
    var active: Bool { status == "queued" || status == "running" }
    var pendingProposal: StuckProposal? { proposal_status == "pending" ? proposal : nil }
}
/// A Stuck run's suggestion: smaller steps, a drafted message, or a time limit, with a cue.
struct StuckProposal: Codable, Hashable {
    struct Step: Codable, Hashable {
        var title: String
        var effort_minutes: Int?
    }
    var hard_part: String?
    var steps: [Step]?
    var draft: String?
    var minutes: Int?
    var cue: String?
}
/// Where a pc:// reference opens, from GET /api/v1/open.
struct OpenTarget: Codable {
    let ref: String
    let url: String
}
/// A task or project points at an item in another app (a pc:// reference) or a web page.
struct ItemLink: Codable, Identifiable, Hashable {
    let id: String
    var ref: String?
    var title: String
    var url: String?
}
/// Task reminder categories. The server sends `day`; the notification service extension swaps in the one for the
/// time of day on the device, so the snooze choices fit it: This evening by day, Tomorrow morning from 17:00,
/// This morning after midnight. Shared by the app, which registers them, and the extension.
enum ReminderCategory {
    static let day = "TASK_REMINDER"
    static let evening = "TASK_REMINDER_EVENING"
    static let night = "TASK_REMINDER_NIGHT"
    /// The server's category for stuck, almost done and check-in follow-ups, and the one the check-in gets here.
    static let followUpOpen = "FOLLOWUP_OPEN"
    static let checkIn = "FOLLOWUP_CHECKIN"
    static func identifier(at date: Date = Date(), calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        if hour < 5 { return night }
        if hour >= 17 { return evening }
        return day
    }
}
