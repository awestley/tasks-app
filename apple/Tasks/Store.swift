import AppIntents
import Foundation
import Combine

/// The app's own session with the server. The screens are the server's web app (Shell.swift); this keeps what
/// works without them: the token Siri, Spotlight, notifications and alarms use, and a copy of the tasks for them.
@MainActor final class Store: ObservableObject {
    /// Every task and project, in both spaces, for Spotlight, the badge and alarms.
    @Published var allTasks: [TodoTask] = []
    @Published var allProjects: [Project] = []
    @Published var profile: Profile?
    @Published var error: String?
    @Published var busy = false
    @Published var server = UserDefaults.standard.string(forKey: "serverURL") ?? ""
    /// True while this device holds a session for the server. The web app shows as soon as it does, even
    /// offline, so a signed-in person never sees the sign-in card.
    @Published var signedIn: Bool
    /// The hosted server, offered on the sign-in card the first time.
    static let hostedServer = "https://tasks-8gaxw.ondigitalocean.app"
    init() {
        let saved = UserDefaults.standard.string(forKey: "serverURL") ?? ""
        signedIn = !saved.isEmpty && Keychain.read(server: saved) != nil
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
        // A request is cancelled when the work that started it goes away first. Nothing went wrong.
        if Store.isCancellation(error) { return }
        if let error = error as? APIError, error.sessionEnded { endSession(); return }
        // The web app says when the server cannot be reached; the background copy just waits for the next try.
        if Store.isConnectionFailure(error), signedIn { return }
        self.error = message(for: error)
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
    /// Set to open the sign-in screen with the server field, instead of signing straight back in to the same one.
    var changingServer = false
    /// Keeps notification settings on purpose, so they resume after signing in again.
    private func endSession() {
        try? Keychain.save(nil, server: server)
        Task { await Spotlight.clear() }
        clear()
        error = "Your session has ended. Sign in again."
    }
    private func clear() {
        Shell.shared.reset()
        profile = nil
        allTasks = []
        allProjects = []
        signedIn = false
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
        if self.server != value { clear() }
        self.server = value
        UserDefaults.standard.set(value, forKey: "serverURL")
    }
    /// At launch and each time the app comes back: checks the session and brings Spotlight, the badge and
    /// alarms up to date. The web app does not wait for it.
    func restore() async {
        signedIn = serverSaved && Keychain.read(server: server) != nil
        guard signedIn else { return }
        await perform { try await self.refresh() }
    }
    func refresh() async throws {
        let client = api
        async let person: Profile = client.request("/api/v1/me")
        async let groups: [Project] = client.request("/api/v1/projects")
        var all: [TodoTask] = []
        var offset = 0
        while true {
            let page: [TodoTask] = try await client.request("/api/v1/tasks?limit=200&offset=\(offset)")
            all.append(contentsOf: page)
            if page.count < 200 { break }
            offset += 200
        }
        let (nextProfile, nextProjects) = try await (person, groups)
        profile = nextProfile
        allProjects = nextProjects
        allTasks = all
        Notifications.shared.attach(self)
        // Not awaited: system notification, alarm and Spotlight calls must never hold up anything else.
        Task { await Notifications.shared.didRefresh(all) }
        Task.detached(priority: .utility) { await Spotlight.sync(all, projects: nextProjects) }
        TaskShortcuts.updateAppShortcutParameters()
    }
    private var refreshSoon: Task<Void, Never>?
    /// The web app changed tasks. Waits a moment so a burst of changes refreshes once.
    func tasksChanged() {
        refreshSoon?.cancel()
        refreshSoon = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, signedIn else { return }
            await perform { try await self.refresh() }
        }
    }
    func signIn(code: String, challenge: String) async throws {
        let result: AccessToken = try await api.request("/auth/apple/native", method: "POST", body: API.body(["code": code, "challenge_id": challenge]))
        try finishSignIn(result)
    }
    /// Finishes the Mac app's web sign-in with the one-time code from the browser and the secret that started it.
    func signIn(handoff code: String, verifier: String) async throws {
        let result: AccessToken = try await api.request("/auth/apple/handoff", method: "POST", body: API.body(["code": code, "verifier": verifier]))
        try finishSignIn(result)
    }
    /// Signs in to the local development workspace. Development servers offer this to this computer only.
    func signInLocally() async throws {
        let result: AccessToken = try await api.request("/auth/dev/native", method: "POST")
        try finishSignIn(result)
    }
    /// Saves a pasted personal access token, for development.
    func signIn(token: String) throws {
        try finishSignIn(AccessToken(access_token: token))
    }
    private func finishSignIn(_ result: AccessToken) throws {
        try Keychain.save(result.access_token, server: server)
        error = nil
        signedIn = true
        Task { await perform { try await self.refresh() } }
    }
    /// A one-time address that signs the web view in with this device's session (POST /auth/web-handoff).
    func webSignInURL() async throws -> URL {
        #if os(iOS)
        let name = "iPhone / iPad app"
        #else
        let name = "Mac app"
        #endif
        struct Code: Decodable { let code: String }
        let result: Code = try await api.request("/auth/web-handoff", method: "POST", body: API.body(["name": name]))
        var components = URLComponents(string: server + "/auth/web-handoff")
        components?.queryItems = [URLQueryItem(name: "code", value: result.code)]
        guard let url = components?.url else { throw APIError(message: "Sign-in did not finish.") }
        return url
    }
    /// Signs this device out. The web app has already ended its own session when it asks for this.
    func signOut() async {
        do {
            try await Notifications.shared.disable()
            try await api.send("/auth/logout", method: "POST")
        } catch {
            // Already ended on the server, or the server is out of reach: this device forgets the session either way.
        }
        forgetSession()
    }
    func forgetSession() {
        Notifications.shared.clearLocal()
        Task { await Spotlight.clear() }
        try? Keychain.save(nil, server: server)
        clear()
    }
    /// Tells Siri what was done by hand, so it can suggest it. Not awaited, so a slow donation holds up nothing.
    nonisolated static func donate(_ intent: some AppIntent) {
        Task.detached(priority: .utility) { _ = try? await IntentDonationManager.shared.donate(intent: intent) }
    }
}
