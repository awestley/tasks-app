import AppIntents
import Foundation
import Combine

@MainActor final class Store: ObservableObject {
    /// Every task and project, in both spaces. Lists use `tasks` and `projects`.
    @Published var allTasks: [TodoTask] = []
    @Published var allProjects: [Project] = []
    /// The space this device shows. Work and personal tasks are never listed together.
    @Published var space = Space(rawValue: UserDefaults.standard.string(forKey: "space") ?? "") ?? .personal {
        didSet { UserDefaults.standard.set(space.rawValue, forKey: "space") }
    }
    var tasks: [TodoTask] { allTasks.filter { $0.inSpace == space } }
    var projects: [Project] { allProjects.filter { $0.inSpace == space } }
    /// This space's projects, without its lists.
    var plainProjects: [Project] { projects.filter { !$0.isList } }
    /// This space's lists, such as packing or gift lists.
    var lists: [Project] { projects.filter(\.isList) }
    /// Checked and all items of a project or list, for its pie.
    func progress(for project: Project) -> (done: Int, total: Int) {
        let items = allTasks.filter { $0.project_id == project.id && !$0.isSuperseded }
        return (items.filter(\.completed).count, items.count)
    }
    /// Open deep think conversations, so entry points read "Resume deep think".
    @Published var openConversations: [ConversationSummary] = []
    /// What the last completed step of a goal moved, while it shows.
    @Published var completionLine: CompletionLine?
    @Published var profile: Profile?
    @Published var error: String?
    /// Set while the server cannot be reached, such as "Can't reach localhost:8004." Cleared by the next successful refresh.
    @Published var unreachable: String?
    @Published var busy = false
    @Published var server = UserDefaults.standard.string(forKey: "serverURL") ?? ""
    /// True from launch until the saved session has loaded, so a signed-in person never sees the sign-in card flash.
    @Published var restoring: Bool
    /// The hosted server, offered on the sign-in card the first time.
    static let hostedServer = "https://tasks-8gaxw.ondigitalocean.app"
    init() {
        let saved = UserDefaults.standard.string(forKey: "serverURL") ?? ""
        restoring = !saved.isEmpty && Keychain.read(server: saved) != nil
    }
    var api: API { API(server: server, token: Keychain.read(server: server)) }
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Runs work one at a time, in order. Work started during a refresh waits its turn instead of being lost.
    func perform(_ action: () async throws -> Void) async {
        if busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
        do { try await action() } catch { report(error) }
    }
    func report(_ error: Error) {
        // A request is cancelled when the view that started it goes away first, such as a task's links while the
        // task screen opens or changes task. Nothing went wrong, so there is nothing to tell the person.
        if Store.isCancellation(error) { return }
        if let error = error as? APIError, error.sessionEnded { endSession(); return }
        let text = message(for: error)
        if Store.isConnectionFailure(error) { unreachable = text }
        self.error = text
    }
    /// True for work stopped on purpose: a cancelled Swift task, or the request it was waiting on ("cancelled").
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? URLError, error.code == .cancelled { return true }
        return false
    }
    /// Connection failures mean the server is down, the address is wrong, or this device is offline.
    static func isConnectionFailure(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.cannotConnectToHost, .cannotFindHost, .timedOut, .notConnectedToInternet, .networkConnectionLost,
                .dnsLookupFailed, .cannotLoadFromNetwork, .internationalRoamingOff, .dataNotAllowed].contains(error.code)
    }
    /// Names the server in connection failures, so a wrong or stopped server is obvious.
    func message(for error: Error) -> String {
        Store.isConnectionFailure(error) ? "Can't reach \(Store.displayName(server))." : error.localizedDescription
    }
    /// The host and port, such as localhost:8004 or tasks.example.com.
    static func displayName(_ server: String) -> String {
        guard let url = URL(string: server), let host = url.host else { return server }
        return url.port.map { "\(host):\($0)" } ?? host
    }
    /// Set by Change server, so the sign-in screen opens with the server field instead of signing in to the same one.
    var changingServer = false
    /// Returns to the sign-in card so the server address can be changed. Keeps the saved session for this server,
    /// so choosing it again signs straight back in.
    func changeServer() {
        changingServer = true
        profile = nil
        allTasks = []
        allProjects = []
        openConversations = []
        completionLine = nil
        unreachable = nil
        error = nil
    }
    /// Keeps notification settings on purpose, so they resume after signing in again.
    private func endSession() {
        try? Keychain.save(nil, server: server)
        Task { await Spotlight.clear() }
        profile = nil
        allTasks = []
        allProjects = []
        openConversations = []
        completionLine = nil
        unreachable = nil
        error = "Your session has ended. Sign in again."
    }
    /// True once the person has chosen a server.
    var serverSaved: Bool { !server.isEmpty }
    static func origin(_ server: String) -> String {
        server.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    func connect(server: String) throws {
        let value = Store.origin(server)
        guard let url = URL(string: value), let host = url.host, url.query == nil, url.fragment == nil,
              url.path.isEmpty, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
        else { throw APIError(message: "Enter an HTTPS origin without a path, such as https://tasks.example.com.") }
        if self.server != value { profile = nil; allTasks = []; allProjects = []; openConversations = []; completionLine = nil; unreachable = nil }
        self.server = value
        UserDefaults.standard.set(value, forKey: "serverURL")
    }
    func restore() async {
        defer { restoring = false }
        guard Keychain.read(server: server) != nil else { return }
        await perform { try await self.refresh() }
    }
    func refresh() async throws {
        let client = api
        async let person: Profile = client.request("/api/v1/me")
        async let groups: [Project] = client.request("/api/v1/projects")
        async let open = Store.openConversations(client)
        var all: [TodoTask] = []
        var offset = 0
        while true {
            let page: [TodoTask] = try await client.request("/api/v1/tasks?limit=200&offset=\(offset)")
            all.append(contentsOf: page)
            if page.count < 200 { break }
            offset += 200
        }
        let (nextProfile, nextProjects) = try await (person, groups)
        if let open = await open { openConversations = open }
        profile = nextProfile
        allProjects = nextProjects
        allTasks = all
        unreachable = nil
        Notifications.shared.attach(self)
        // Not awaited: system notification, alarm and Spotlight calls must never hold up the task list.
        Task { await Notifications.shared.didRefresh(all) }
        Task.detached(priority: .utility) { await Spotlight.sync(all, projects: nextProjects) }
        TaskShortcuts.updateAppShortcutParameters()
    }
    func signIn(code: String, challenge: String) async throws {
        let result: AccessToken = try await api.request("/auth/apple/native", method: "POST", body: API.body(["code": code, "challenge_id": challenge]))
        try Keychain.save(result.access_token, server: server)
        try await refresh()
    }
    /// Finishes the Mac app's web sign-in with the one-time code from the browser and the secret that started it.
    func signIn(handoff code: String, verifier: String) async throws {
        let result: AccessToken = try await api.request("/auth/apple/handoff", method: "POST", body: API.body(["code": code, "verifier": verifier]))
        try Keychain.save(result.access_token, server: server)
        try await refresh()
    }
    /// Signs in to the local development workspace. Development servers offer this to this computer only.
    func signInLocally() async throws {
        let result: AccessToken = try await api.request("/auth/dev/native", method: "POST")
        try Keychain.save(result.access_token, server: server)
        try await refresh()
    }
    func save(_ draft: TaskDraft, id: String?) async throws {
        let _: TodoTask = try await api.request(id.map { "/api/v1/tasks/\($0)" } ?? "/api/v1/tasks", method: id == nil ? "POST" : "PATCH", body: JSONEncoder().encode(draft))
        try await refresh()
    }
    func toggle(_ task: TodoTask) async {
        await perform {
            let _: TodoTask = try await self.api.request("/api/v1/tasks/\(task.id)", method: "PATCH", body: API.body(["version": task.version, "completed": !task.completed]))
            // Tells Siri what was done by hand, so it can suggest it.
            if !task.completed { Self.donate(CompleteTaskIntent(task: TaskEntity(task))) }
            try await self.refresh()
            // A step of a goal says what moved and what is next.
            if !task.completed, let text = self.completionText(for: task.id) {
                self.completionLine = CompletionLine(text: text, taskID: task.id)
            }
        }
    }
    /// Changes a few fields of a task. Pass NSNull() to clear a field.
    func update(_ task: TodoTask, _ fields: [String: Any]) async {
        await perform {
            let _: TodoTask = try await self.api.request("/api/v1/tasks/\(task.id)", method: "PATCH", body: API.body(fields.merging(["version": task.version]) { $1 }))
            try await self.refresh()
        }
    }
    /// Applies the same change to several tasks, one request each, then refreshes once.
    func updateMany(_ targets: [TodoTask], _ fields: [String: Any]) async {
        await perform {
            do {
                for task in targets {
                    let _: TodoTask = try await self.api.request("/api/v1/tasks/\(task.id)", method: "PATCH", body: API.body(fields.merging(["version": task.version]) { $1 }))
                }
            } catch {
                // Show the tasks that did change before reporting the one that did not.
                try? await self.refresh()
                throw error
            }
            try await self.refresh()
        }
    }
    /// Reopens every checked item of a list. The server leaves recurring items whose next occurrence exists.
    func uncheckAll(in project: Project) async {
        guard progress(for: project).done > 0 else { return }
        await perform {
            let outcome: BulkOutcome = try await self.api.request("/api/v1/projects/\(project.id)/uncheck", method: "POST")
            let failed = outcome.failed
            try await self.refresh()
            if failed > 0 { throw APIError(message: failed == 1 ? "1 item changed on another device. Try again." : "\(failed) items changed on another device. Try again.") }
        }
    }
    func createHeading(in project: Project, name: String) async {
        await perform {
            let _: Heading = try await self.api.request("/api/v1/projects/\(project.id)/headings", method: "POST", body: API.body(["name": name, "id": UUID().uuidString.lowercased()]))
            try await self.refresh()
        }
    }
    func renameHeading(_ heading: Heading, to name: String) async {
        await perform {
            let _: Heading = try await self.api.request("/api/v1/headings/\(heading.id)", method: "PATCH", body: API.body(["name": name]))
            try await self.refresh()
        }
    }
    /// Its tasks stay in the project, without a heading.
    func deleteHeading(_ heading: Heading) async {
        await perform {
            try await self.api.send("/api/v1/headings/\(heading.id)", method: "DELETE")
            try await self.refresh()
        }
    }
    func deleteMany(_ targets: [TodoTask]) async {
        await perform {
            do {
                for task in targets { try await self.api.send("/api/v1/tasks/\(task.id)?version=\(task.version)", method: "DELETE") }
            } catch {
                try? await self.refresh()
                throw error
            }
            try await self.refresh()
        }
    }
    /// Notifies every enabled device about the task again later.
    func snooze(_ task: TodoTask, minutes: Int? = nil, until: Date? = nil) async {
        await perform {
            let body: [String: Any] = until.map { ["until": $0.formatted(.iso8601)] } ?? ["minutes": minutes ?? 15]
            let _: TodoTask = try await self.api.request("/api/v1/tasks/\(task.id)/snooze", method: "POST", body: API.body(body))
            let entity = TaskEntity(task)
            Self.donate(until.map { SnoozeTaskIntent(task: entity, until: $0) } ?? SnoozeTaskIntent(task: entity, minutes: minutes ?? 15))
            try await self.refresh()
        }
    }
    /// Not awaited, so a slow donation never holds up the next change.
    nonisolated static func donate(_ intent: some AppIntent) {
        Task.detached(priority: .utility) { _ = try? await IntentDonationManager.shared.donate(intent: intent) }
    }
    func duplicate(_ task: TodoTask) async {
        await perform {
            let copy = TaskDraft(title: task.title, description: task.description, project_id: task.project_id, heading_id: task.heading_id, due_date: task.due_date, due_time: task.due_time, time_zone: task.time_zone, reminder_minutes: task.reminder_minutes, priority: task.priority, labels: task.labels, checklist: task.checklist.map { ChecklistItem(title: $0.title, completed: $0.completed) }, recurrence: task.recurrence, alert_style: task.alert_style ?? "notification", space: task.inSpace.rawValue)
            try await self.save(copy, id: nil)
        }
    }
    func delete(_ task: TodoTask) async throws {
        try await api.send("/api/v1/tasks/\(task.id)?version=\(task.version)", method: "DELETE")
        try await refresh()
    }
    func signOut() async throws {
        do {
            try await Notifications.shared.disable()
            try await api.send("/auth/logout", method: "POST")
        } catch let error as APIError where error.sessionEnded {
            // The server already ended this session, so there is nothing left to revoke there.
        }
        try forgetSession()
    }
    func forgetSession() throws {
        Notifications.shared.clearLocal()
        Task { await Spotlight.clear() }
        try Keychain.save(nil, server: server)
        profile = nil
        allTasks = []
        allProjects = []
        openConversations = []
        completionLine = nil
        unreachable = nil
    }
    func deleteAccount() async throws {
        try await api.send("/api/v1/me", method: "DELETE")
        try forgetSession()
    }
}
