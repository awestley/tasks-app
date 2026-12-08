import AppIntents
import SwiftUI
import AuthenticationServices
import CryptoKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct StoreErrorAlert: ViewModifier {
    @EnvironmentObject var store: Store
    var active: Bool
    /// The workspace shows connection failures in a banner instead, so it skips them here.
    var bannerShowsUnreachable: Bool
    private var bannerCovers: Bool { bannerShowsUnreachable && store.error != nil && store.error == store.unreachable }
    func body(content: Content) -> some View {
        content.alert("Something needs your attention", isPresented: Binding(
            get: { active && store.error != nil && !bannerCovers },
            set: { if active && !$0 { store.error = nil } }
        )) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
            // Clear it, so the same message does not reappear later as an alert in a sheet.
            .onChange(of: store.error, initial: true) { if active && bannerCovers { store.error = nil } }
            .onChange(of: active) { if active && bannerCovers { store.error = nil } }
    }
}
extension View {
    func tasksErrorAlert(active: Bool = true, bannerShowsUnreachable: Bool = false) -> some View {
        modifier(StoreErrorAlert(active: active, bannerShowsUnreachable: bannerShowsUnreachable))
    }
}
/// Shown above the task list while the server cannot be reached, so old tasks are not mistaken for current ones.
struct UnreachableBanner: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if let message = store.unreachable {
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(message).foregroundStyle(Clean.text) } icon: { Image(systemName: "wifi.exclamationmark").foregroundStyle(Clean.danger) }
                    .font(.callout)
                HStack(spacing: 16) {
                    // Borderless, so in a list row each button handles only its own tap.
                    Button(store.busy ? "Retrying..." : "Retry") { Task { await store.perform { try await store.refresh() } } }
                        .buttonStyle(.borderless).disabled(store.busy)
                    Button("Change server") { store.changeServer() }.buttonStyle(.borderless)
                }.font(.callout)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Clean.danger.opacity(0.1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("unreachableBanner")
        }
    }
}
struct RootView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if store.profile != nil {
            WorkspaceView()
        } else if store.restoring {
            LaunchView()
        } else {
            LoginView()
        }
    }
}
/// What shows while the saved session loads at launch: the window's own colors, and a spinner only if it takes a while.
struct LaunchView: View {
    @State private var slow = false
    var body: some View {
        ZStack {
            Clean.page.ignoresSafeArea()
            if slow { ProgressView().controlSize(.small) }
        }
        .task {
            try? await Task.sleep(for: .seconds(1))
            slow = true
        }
    }
}
struct LoginView: View {
    @EnvironmentObject var store: Store
    @State private var server = ""
    /// What `checkedServer` offers. Editing the URL hides it, so the buttons always describe the server in the field.
    @State private var config: AuthConfig?
    @State private var checkedServer: String?
    @State private var checking = false
    @State private var challenge: AppleChallenge?
    @State private var loadingChallenge = false
    @Environment(\.colorScheme) private var colorScheme
    #if DEBUG
    @State private var developmentToken = ""
    @State private var showDevelopment = false
    #endif
    private var methods: AuthConfig? { checkedServer == Store.origin(server) ? config : nil }
    var body: some View {
        // No scroll view: one that is still settling after the field scrolls into view swallows the next tap.
        // On iPhone the card stays at the top, so the field does not move as the keyboard and messages come and go.
        card.frame(maxWidth: 380)
            #if os(iOS)
            .padding(.horizontal, 16).padding(.top, 40).padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            #else
            .padding(.horizontal, 16).padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
            .background(Clean.canvas)
        .task {
            // The first time, the field holds the hosted server, so Continue is all it takes.
            server = store.serverSaved ? store.server : Store.hostedServer
            // Offer the saved server's sign-in methods right away. A new server waits for Continue.
            if store.serverSaved { await check() }
        }
    }
    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sign in").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text("Server").font(.subheadline.weight(.medium)).foregroundStyle(Clean.text).accessibilityHidden(true)
                TextField("Your server URL", text: $server, prompt: Text(verbatim: "https://tasks.example.com"))
                    .labelsHidden()
                    // Hiding the label also removes it from VoiceOver, which would then read only the example URL.
                    .accessibilityLabel("Your server URL")
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.continue)
                    #endif
                    .onSubmit { Task { await check(fromPerson: true) } }
                    .onChange(of: server) { old, _ in
                        // The first change fills in the saved server and keeps a message such as an ended session.
                        if !old.isEmpty, store.error != nil { store.error = nil }
                    }
            }
            if let methods { signInMethods(methods) } else {
                Button { Task { await check(fromPerson: true) } } label: {
                    Text(checking ? "Checking..." : "Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(CleanPrimaryButtonStyle())
                .disabled(checking || Store.origin(server).isEmpty)
            }
            if let error = store.error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(error).accessibilityIdentifier("signInError").fixedSize(horizontal: false, vertical: true)
                }.font(.callout).foregroundStyle(Clean.danger)
            }
            #if DEBUG
            DisclosureGroup("Local development", isExpanded: $showDevelopment) {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("Personal access token from the web app", text: $developmentToken).textFieldStyle(.roundedBorder)
                    Button("Use development token") {
                        store.error = nil
                        Task { await store.perform {
                            try store.connect(server: server)
                            try Keychain.save(developmentToken, server: store.server)
                            try await store.refresh()
                            developmentToken = ""
                        } }
                    }.disabled(developmentToken.isEmpty || store.busy)
                }.padding(.top, 8)
            }.font(.caption).padding(.top, 4)
            #endif
        }
        .padding(32)
        .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusXL, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Clean.radiusXL, style: .continuous).stroke(Clean.border))
        .shadow(color: .black.opacity(0.14), radius: 24, y: 12)
    }
    /// Matches the web sign-in: Apple when configured, the local workspace on a development server, otherwise a note.
    @ViewBuilder private func signInMethods(_ methods: AuthConfig) -> some View {
        #if os(macOS)
        if methods.apple_enabled {
            // Apple allows Sign in with Apple in a Mac app only from the Mac App Store, so this goes through the web.
            Button { Task { await signInThroughWeb() } } label: {
                Label("Sign in with Apple", systemImage: "apple.logo").frame(maxWidth: .infinity)
            }
            .buttonStyle(CleanPrimaryButtonStyle()).disabled(store.busy)
        }
        #else
        if methods.appleNative {
            if let challenge {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.email, .fullName]
                    request.nonce = challenge.nonce
                } onCompletion: { result in
                    Task { await finishApple(result, challenge: challenge) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 44).clipShape(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                .disabled(store.busy)
            } else if loadingChallenge {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Button { Task { await loadChallenge() } } label: { Text("Try again").frame(maxWidth: .infinity) }
                    .buttonStyle(CleanSecondaryButtonStyle())
            }
        }
        #endif
        #if DEBUG
        if methods.dev_login {
            Button { Task { await openLocalWorkspace() } } label: {
                Text(store.busy ? "Opening..." : "Open local workspace").frame(maxWidth: .infinity)
            }
            .buttonStyle(CleanPrimaryButtonStyle()).disabled(store.busy)
        }
        #endif
        if !appleOffered(methods) {
            Text("Apple sign-in is not configured.").font(.callout).foregroundStyle(Clean.textSecondary)
        }
    }
    /// Asks the server in the field which sign-in methods it offers.
    func check(fromPerson: Bool = false) async {
        let requested = Store.origin(server)
        guard !requested.isEmpty, !checking else { return }
        if fromPerson { store.error = nil }
        checking = true
        defer { checking = false }
        do {
            try store.connect(server: requested)
            let result: AuthConfig = try await store.api.request("/auth/config")
            // The person may have typed another server while this one answered.
            guard Store.origin(server) == requested else { return }
            // Only on Continue: at launch the app is already restoring the saved session.
            if fromPerson, store.profile == nil, Keychain.read(server: requested) != nil {
                // This device is still signed in to this server, such as after Change server or a server restart.
                store.error = nil
                await store.restore()
                if store.profile != nil { return }
            }
            config = result
            checkedServer = requested
            #if os(iOS)
            if result.appleNative { await loadChallenge() }
            #endif
        } catch {
            if Store.origin(server) == requested { store.error = store.message(for: error) }
        }
    }
    /// A challenge is single-use and expires after ten minutes, so each Apple attempt gets a fresh one.
    func loadChallenge() async {
        let requested = store.server
        challenge = nil
        loadingChallenge = true
        defer { loadingChallenge = false }
        do {
            let result: AppleChallenge = try await store.api.request("/auth/apple/challenge", method: "POST", body: API.body(["client_id": Bundle.main.bundleIdentifier ?? ""]))
            if checkedServer == requested { challenge = result }
        } catch { store.error = store.message(for: error) }
    }
    func finishApple(_ result: Result<ASAuthorization, Error>, challenge used: AppleChallenge) async {
        if case .failure(let error) = result {
            // Closing Apple's sheet is a choice, not an error, and leaves the challenge unused.
            guard (error as? ASAuthorizationError)?.code != .canceled else { return }
            store.error = "Apple sign-in did not finish. Please try again."
            return
        }
        store.error = nil
        await store.perform {
            guard case .success(let authorization) = result,
                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.authorizationCode,
                  let code = String(data: data, encoding: .utf8) else {
                throw APIError(message: "Apple did not return an authorization code.")
            }
            try await store.signIn(code: code, challenge: used.challenge_id)
        }
        // The server consumed the challenge, so a retry needs a new one.
        if store.profile == nil { await loadChallenge() }
    }
    func openLocalWorkspace() async {
        store.error = nil
        await store.perform { try await store.signInLocally() }
    }
    private func appleOffered(_ methods: AuthConfig) -> Bool {
        #if os(macOS)
        return methods.apple_enabled
        #else
        return methods.appleNative
        #endif
    }
    #if os(macOS)
    /// Signs in through the server's web sign-in in a browser sheet. The server sends back a one-time code that
    /// only the secret kept here can redeem, so the session never passes through the browser.
    func signInThroughWeb() async {
        store.error = nil
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            store.error = "Apple sign-in did not finish. Please try again."
            return
        }
        let verifier = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let hash = SHA256.hash(data: Data(verifier.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let url = URL(string: store.server + "/auth/apple/start?app=" + hash) else { return }
        do {
            let callback = try await WebSignIn.shared.run(url: url)
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let code = items.first(where: { $0.name == "code" })?.value {
                await store.perform { try await store.signIn(handoff: code, verifier: verifier) }
            } else if items.first(where: { $0.name == "error" })?.value == "denied" {
                store.error = "This Apple account is not allowed on this server."
            } else {
                store.error = "Apple sign-in was interrupted or expired. Please try again."
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closing the sign-in window is a choice, not an error.
        } catch {
            store.error = "Apple sign-in did not finish. Please try again."
        }
    }
    #endif
}
#if os(macOS)
/// Runs one web sign-in in a browser sheet over the app's window and returns the address it ends on.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebSignIn()
    private var session: ASWebAuthenticationSession?
    func run(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme("com.westley.tasks")) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? APIError(message: "Apple sign-in did not finish."))
                }
            }
            session.presentationContextProvider = self
            // Signs in fresh each time instead of reusing whoever is signed in to Apple in Safari.
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() {
                continuation.resume(throwing: APIError(message: "The sign-in window could not open."))
            }
        }
    }
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor() }
    }
}
#endif
private struct TaskEditorSelection: Identifiable {
    let task: TodoTask?
    /// A new task's heading, when added under one.
    var heading: String? = nil
    var id: String { task?.id ?? "new" }
}
private struct ProjectEditorSelection: Identifiable {
    let project: Project?
    /// What a new one starts as: "project" or "list".
    var kind = "project"
    var id: String { project?.id ?? "new-" + kind }
}
/// Naming a new heading, or renaming one.
private struct HeadingPrompt: Identifiable {
    let project: Project
    let heading: Heading?
    var id: String { heading?.id ?? "new-" + project.id }
}
extension View {
    @ViewBuilder func searchable(when enabled: Bool, text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        if enabled { searchable(text: text, prompt: Text(prompt)) } else { self }
    }
}
struct WorkspaceView: View {
    @ObservedObject private var notifications = Notifications.shared
    @EnvironmentObject var store: Store
    @State private var selection: String? = "today"
    @State private var search = ""
    @State private var editor: TaskEditorSelection?
    @State private var showSettings = false
    @State private var projectEditor: ProjectEditorSelection?
    @State private var pendingDelete: TodoTask?
    @State private var pendingProjectDelete: Project?
    @State private var headingPrompt: HeadingPrompt?
    @State private var headingName = ""
    /// The server can read tasks from speech, so the microphone button shows.
    @State private var voiceAvailable = false
    @State private var voiceCapture = false
    /// The deep think conversation on screen.
    @State private var deepThink: DeepThinkTarget?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Lists opened from the Browse tab on iPhone.
    @State private var browsePath: [String] = []
    #endif
    #if os(macOS)
    /// A narrow window shows the tasks, not the sidebar, as Todoist does. The sidebar button still opens it.
    static let narrowWidth: CGFloat = 720
    @State private var sidebarShown = true
    @State private var narrow = false
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = 272
    @AppStorage("sidebar.projects") private var projectsExpanded = true
    @AppStorage("sidebar.lists") private var listsExpanded = true
    @AppStorage("sidebar.labels") private var labelsExpanded = true
    @FocusState private var searchFocused: Bool
    /// The widest the list grows, so rows stay easy to read in a large window, as in Todoist.
    static let readableWidth: CGFloat = 820
    #endif
    /// Lists that get their own tab on iPhone.
    static let tabLists = ["inbox", "today", "upcoming"]
    // Multi-select. Only tasks in the current list stay selected.
    @State private var selecting = false
    @State private var selectedIDs = Set<String>()
    @State private var anchor: String?
    @State private var pendingBulkDelete = false
    var today: String { DateOnly.string(Date()) }
    func addTask(in list: String) {
        selection = list
        search = ""
        editor = TaskEditorSelection(task: nil)
    }
    var title: String {
        if let project = store.projects.first(where: { $0.id == selection }) { return project.name }
        if let selection, selection.hasPrefix("label:") { return String(selection.dropFirst(6)) }
        return ["today":"Today", "inbox":"Inbox", "upcoming":"Upcoming", "all":"All tasks", "completed":"Completed", "search":"Search"][selection ?? "today"] ?? "Today"
    }
    /// What an empty list means, in a few words.
    var emptyDescription: String {
        switch selection ?? "today" {
        case "today": "Nothing due today."
        case "upcoming": "Nothing scheduled."
        case "inbox": "Inbox is empty."
        case "completed": "No completed tasks."
        default: "This list is empty."
        }
    }
    /// Completed and label lists are not places a new task lands.
    var canAddHere: Bool { selection != "completed" && !(selection ?? "").hasPrefix("label:") }
    /// The project or list on screen, if any.
    var selectedProject: Project? { store.projects.first { $0.id == selection } }
    /// The project or list on screen when not searching, whose tasks are grouped by heading.
    var groupedProject: Project? { search.isEmpty ? selectedProject : nil }
    /// Tasks in display order: in a project, those without a heading first, then each heading's in turn.
    var filtered: [TodoTask] {
        let today = today
        // A list keeps its checked items in view, so they can be unchecked again.
        let keepsCompleted = selectedProject?.isList == true
        let sorted = store.tasks.filter { task in
            if !search.isEmpty { return (task.title + " " + task.description + " " + task.labels.joined(separator: " ")).localizedCaseInsensitiveContains(search) }
            if selection == "completed" { return task.completed }
            guard !task.completed || (keepsCompleted && !task.isSuperseded) else { return false }
            return inList(task, selection ?? "all", today: today)
        // Within a day, tasks with a time come first in time order, as in Todoist, then the rest by priority.
        }.sorted { ($0.due_date ?? "9999", $0.due_time ?? "99:99", $0.priority, $0.title) < ($1.due_date ?? "9999", $1.due_time ?? "99:99", $1.priority, $1.title) }
        // Today starts with each goal's next step, dated or not, and does not repeat it below.
        let steps = nextStepRows.map { $0.task }
        if !steps.isEmpty {
            let stepIDs = Set(steps.map(\.id))
            return steps + sorted.filter { !stepIDs.contains($0.id) }
        }
        // A goal's final task comes last: finishing it is the done.
        if let goal = groupedProject, goal.isGoal, let finalID = goal.final_task_id {
            let reordered = sorted.filter { $0.id != finalID } + sorted.filter { $0.id == finalID }
            return grouped(reordered, in: goal)
        }
        return grouped(sorted, in: groupedProject)
    }
    /// Whether a task belongs in a view, project, list or label, leaving completion aside.
    func inList(_ task: TodoTask, _ list: String, today: String) -> Bool {
        switch list {
        case "today": return (task.due_date.map { $0 <= today } ?? false) && !task.isWaiting
        case "upcoming": return task.due_date.map { $0 > today } ?? false
        case "inbox": return task.project_id == nil
        case "all": return true
        default:
            if list.hasPrefix("label:") { return task.labels.contains(String(list.dropFirst(6))) }
            return task.project_id == list
        }
    }
    /// Open tasks in a view, project, list or label, for the sidebar. Today counts each goal's next step too.
    func openCount(_ list: String) -> Int {
        let today = today
        let open = store.tasks.filter { !$0.completed && inList($0, list, today: today) }
        if list == "today" { return Set(open.map(\.id)).union(store.nextSteps.map { $0.task.id }).count }
        return open.count
    }
    /// A titled group of rows: Overdue and Today in Today, one per day in Upcoming.
    struct RowGroup: Identifiable {
        let id: String
        var title: String? = nil
        var detail: String? = nil
        var tone: Color = Clean.text
        var tasks: [TodoTask]
        /// The goal line shown over a next step.
        var goals: [String: Project] = [:]
    }
    /// The rows on screen in their groups. Projects group by heading instead, in `groupedRows`.
    var groups: [RowGroup] {
        let list = filtered
        guard search.isEmpty else { return [RowGroup(id: "results", tasks: list)] }
        let today = today
        switch selection {
        case "today":
            var result: [RowGroup] = []
            let steps = nextStepRows
            let stepIDs = Set(steps.map { $0.task.id })
            if !steps.isEmpty {
                let goals = Dictionary(steps.map { ($0.task.id, $0.goal) }) { first, _ in first }
                result.append(RowGroup(id: "steps", title: "Next steps", tasks: steps.map(\.task), goals: goals))
            }
            let rest = list.filter { !stepIDs.contains($0.id) }
            let overdue = rest.filter { ($0.due_date ?? today) < today }
            let overdueIDs = Set(overdue.map(\.id))
            let due = rest.filter { !overdueIDs.contains($0.id) }
            if !overdue.isEmpty { result.append(RowGroup(id: "overdue", title: "Overdue", tone: Clean.danger, tasks: overdue)) }
            if !due.isEmpty {
                // Read as Upcoming's day titles do: "Dec 8 · Today · Tuesday".
                let now = Date()
                result.append(RowGroup(id: "today", title: now.formatted(.dateTime.month(.abbreviated).day()),
                                       detail: "Today · " + now.formatted(.dateTime.weekday(.wide)), tasks: due))
            }
            return result
        case "upcoming":
            let days = Dictionary(grouping: list) { $0.due_date ?? "" }
            return days.keys.sorted().map { day in
                let date = DateOnly.date(day)
                let weekday = date.formatted(.dateTime.weekday(.wide))
                let relative = DueText.day(day, today: today)
                return RowGroup(id: day, title: date.formatted(.dateTime.month(.abbreviated).day()),
                                detail: relative == weekday || !["Today", "Tomorrow"].contains(relative) ? weekday : "\(relative) · \(weekday)",
                                tasks: days[day] ?? [])
            }
        default:
            return [RowGroup(id: "all", tasks: list)]
        }
    }
    /// Rows show where a task lives, except on its own project's page.
    var showsPlace: Bool { groupedProject == nil && selection != "inbox" }
    /// The line under the title: open tasks in the list, or completed ones in Completed.
    var headerCount: Int? {
        guard search.isEmpty, selection != "search" else { return nil }
        if selection == "completed" { return filtered.count }
        return filtered.filter { !$0.completed }.count
    }
    /// The inline Add task at the end of the list. Projects with headings have one per heading instead.
    var addsInline: Bool { canAddHere && search.isEmpty && !selecting && selection != "search" }
    /// Adds a task in the list on screen, or in Inbox from a view that is not a place.
    func addHere() {
        search = ""
        editor = TaskEditorSelection(task: nil)
    }
    /// In a project with headings: tasks without a heading first, then each heading's in turn.
    func grouped(_ sorted: [TodoTask], in project: Project?) -> [TodoTask] {
        guard let project, !project.sortedHeadings.isEmpty else { return sorted }
        let rank = Dictionary(project.sortedHeadings.enumerated().map { ($1.id, $0 + 1) }) { first, _ in first }
        func group(_ task: TodoTask) -> Int { task.heading_id.flatMap { rank[$0] } ?? 0 }
        return sorted.enumerated().sorted { (group($0.element), $0.offset) < (group($1.element), $1.offset) }.map(\.element)
    }
    /// Each goal's next step, at the top of Today.
    var nextStepRows: [(goal: Project, task: TodoTask)] {
        guard selection == "today", search.isEmpty else { return [] }
        return store.nextSteps
    }
    /// Waiting tasks left out of Today, and the label that opens them.
    var waitingInToday: (count: Int, label: String)? {
        guard selection == "today", search.isEmpty else { return nil }
        let today = today
        let waiting = store.tasks.filter { !$0.completed && $0.isWaiting && ($0.due_date.map { $0 <= today } ?? false) }
        guard let label = waiting.first?.labels.first(where: { $0.caseInsensitiveCompare(TodoTask.waitingLabel) == .orderedSame }) else { return nil }
        return (waiting.count, label)
    }
    var chosen: [TodoTask] { filtered.filter { selectedIDs.contains($0.id) } }
    var allCompleted: Bool { chosen.allSatisfy(\.completed) }
    var shiftHeld: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }
    func startSelection(with task: TodoTask? = nil) {
        selecting = true
        if let task { selectedIDs.insert(task.id); anchor = task.id }
    }
    func endSelection() {
        selecting = false
        selectedIDs = []
        anchor = nil
    }
    /// Toggles a task, or with `range` selects every task between it and the last one toggled.
    func tapWhileSelecting(_ task: TodoTask, range: Bool) {
        let list = filtered
        if range, let anchor, let from = list.firstIndex(where: { $0.id == anchor }), let to = list.firstIndex(where: { $0.id == task.id }) {
            selectedIDs.formUnion(list[min(from, to)...max(from, to)].map(\.id))
            return
        }
        if selectedIDs.contains(task.id) { selectedIDs.remove(task.id) } else { selectedIDs.insert(task.id) }
        anchor = task.id
    }
    /// On a Mac, Command-click toggles a task and Shift-click selects a range, as on the web.
    func modifiedClick(_ task: TodoTask) -> Bool {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        guard flags.contains(.command) || flags.contains(.shift) else { return false }
        selecting = true
        tapWhileSelecting(task, range: flags.contains(.shift))
        return true
        #else
        return false
        #endif
    }
    /// A value every selected task shares, or nil when they differ.
    func shared<Value: Hashable>(_ value: (TodoTask) -> Value) -> Value? {
        let values = Set(chosen.map(value))
        return values.count == 1 ? values.first : nil
    }
    func count(_ n: Int) -> String { n == 1 ? "1 task" : "\(n) tasks" }
    func completeSelected() {
        let done = allCompleted
        let targets = chosen.filter { $0.completed == done }
        Task { await store.updateMany(targets, ["completed": !done]) }
    }
    func scheduleSelected(_ due: String) {
        let targets = chosen
        Task { await store.updateMany(targets, due.isEmpty ? ["due_date": NSNull(), "due_time": NSNull(), "reminder_minutes": NSNull(), "recurrence": NSNull()] : ["due_date": due]) }
    }
    func update(selected fields: [String: Any]) {
        let targets = chosen
        Task { await store.updateMany(targets, fields) }
    }
    /// Takes the selected tasks out of their projects, into the other space's Inbox.
    func moveSelected(to space: Space) {
        update(selected: ["space": space.rawValue, "project_id": NSNull()])
    }
    var dateChoice: Binding<String?> {
        Binding(get: { shared { $0.due_date ?? "" } }, set: { if let value = $0 { scheduleSelected(value) } })
    }
    var priorityChoice: Binding<Int?> {
        Binding(get: { shared(\.priority) }, set: { if let value = $0 { update(selected: ["priority": value]) } })
    }
    var projectChoice: Binding<String?> {
        Binding(get: { shared { $0.project_id ?? "" } }, set: { if let value = $0 { update(selected: ["project_id": value.isEmpty ? NSNull() : value]) } })
    }
    @ViewBuilder var dateOptions: some View {
        ForEach(TaskMenu.dateChoices, id: \.0) { date, name, symbol, color in Label(name, systemImage: symbol).tint(color).tag(Optional(date)) }
        Label("No date", systemImage: "circle.slash").tint(Clean.textMuted).tag(Optional(""))
    }
    @ViewBuilder var priorityOptions: some View {
        ForEach([(1, "Urgent"), (2, "High"), (3, "Medium"), (4, "Normal")], id: \.0) { value, name in
            Label(name, systemImage: value == 4 ? "flag" : "flag.fill").tint(Clean.priority(value)).tag(Optional(value))
        }
    }
    @ViewBuilder var projectOptions: some View {
        Label("Inbox", systemImage: "tray").tag(Optional(""))
        ForEach(store.plainProjects) { project in Text("# " + project.name).tag(Optional(project.id)) }
        if !store.lists.isEmpty {
            Section("Lists") { ForEach(store.lists) { list in Text(list.name).tag(Optional(list.id)) } }
        }
    }
    /// Right-click and long-press actions for several selected tasks.
    @ViewBuilder var selectionMenu: some View {
        Button(action: completeSelected) {
            Label(allCompleted ? "Restore" : "Complete", systemImage: allCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle")
        }
        Divider()
        Section("Date") {
            Picker("Date", selection: dateChoice) { dateOptions }.pickerStyle(.palette).menuActionDismissBehavior(.enabled)
        }
        Section("Priority") {
            Picker("Priority", selection: priorityChoice) { priorityOptions }.pickerStyle(.palette).menuActionDismissBehavior(.enabled)
        }
        Divider()
        Picker(selection: projectChoice) { projectOptions } label: { Label("Move to", systemImage: "folder") }.pickerStyle(.menu)
        Button { moveSelected(to: store.space.other) } label: { Label("Move to \(store.space.other.name)", systemImage: store.space.other.symbol) }
        if chosen.count < filtered.count {
            Button { selectedIDs = Set(filtered.map(\.id)) } label: { Label("Select all", systemImage: "checkmark.square") }
        }
        Button(action: endSelection) { Label("Clear selection", systemImage: "xmark") }
        Divider()
        Button(role: .destructive) { pendingBulkDelete = true } label: { Label("Delete \(count(chosen.count))", systemImage: "trash") }
    }
    /// Shown above the list while selecting.
    var selectionBar: some View {
        HStack(spacing: 6) {
            Text("\(chosen.count) selected").font(.subheadline.weight(.medium)).foregroundStyle(Clean.text)
                .monospacedDigit().fixedSize()
            Spacer(minLength: 4)
            Group {
                Button(action: completeSelected) {
                    Label(allCompleted ? "Restore" : "Complete", systemImage: allCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle")
                }
                Menu { Picker("Date", selection: dateChoice) { dateOptions }.pickerStyle(.inline) } label: { Label("Date", systemImage: "calendar") }
                Menu { Picker("Priority", selection: priorityChoice) { priorityOptions }.pickerStyle(.inline) } label: { Label("Priority", systemImage: "flag") }
                Menu {
                    Picker("Move to", selection: projectChoice) { projectOptions }.pickerStyle(.inline)
                    Button { moveSelected(to: store.space.other) } label: { Label(store.space.other.name, systemImage: store.space.other.symbol) }
                } label: { Label("Move to", systemImage: "folder") }
                Button(role: .destructive) { pendingBulkDelete = true } label: { Label("Delete", systemImage: "trash") }
            }.disabled(chosen.isEmpty || store.busy)
            #if os(iOS)
            .labelStyle(.iconOnly)
            #endif
            Button { selectedIDs = Set(filtered.map(\.id)) } label: { Label("Select all", systemImage: "checkmark.square") }
                .keyboardShortcut("a", modifiers: .command)
                #if os(iOS)
                .labelStyle(.iconOnly)
                #endif
            Button("Done", action: endSelection).keyboardShortcut(.cancelAction).fontWeight(.semibold)
        }
        #if os(macOS)
        .buttonStyle(.bordered)
        #endif
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Clean.subtle)
        .overlay(alignment: .bottom) { Rectangle().fill(Clean.border).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected tasks")
    }
    /// Lists, projects and labels. The Browse tab on iPhone leaves out the lists that have tabs.
    func sidebar(includeTabLists: Bool) -> some View {
            List(selection: $selection) {
                #if os(iOS)
                // On iPhone the sidebar is the first screen, so the banner has to be here as well.
                if sizeClass == .compact, store.unreachable != nil {
                    UnreachableBanner().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                #endif
                #if os(iOS)
                Section {
                    SpacePicker(space: $store.space)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                #endif
                Section {
                    ForEach(SmartView.views.filter { includeTabLists || !Self.tabLists.contains($0.id) }) { view in
                        Label { Text(view.name) } icon: { SmartViewIcon(view: view) }.tag(view.id)
                            .badge(["completed", "upcoming"].contains(view.id) ? 0 : openCount(view.id))
                            .contextMenu {
                                if view.id != "completed" { Button { addTask(in: view.id) } label: { Label("Add task", systemImage: "plus") } }
                            }
                    }
                }
                Section("My projects") {
                    ForEach(store.plainProjects) { project in
                        Label { Text(project.name) } icon: { Image(systemName: "number").foregroundStyle(Color(hex: project.color)) }
                            .tag(project.id)
                            .badge(openCount(project.id))
                            .contextMenu { projectMenu(project) }
                    }
                    addRow("Add project") { projectEditor = ProjectEditorSelection(project: nil) }
                }
                Section("Lists") {
                    ForEach(store.lists) { list in
                        let progress = store.progress(for: list)
                        Label { Text(list.name) } icon: { ListProgressIcon(done: progress.done, total: progress.total, color: Color(hex: list.color)) }
                            .tag(list.id)
                            .badge(progress.total - progress.done)
                            .contextMenu { projectMenu(list) }
                    }
                    addRow("Add list") { projectEditor = ProjectEditorSelection(project: nil, kind: "list") }
                }
                let labels = Array(Set(store.tasks.flatMap(\.labels))).sorted()
                if !labels.isEmpty {
                    Section("Labels") {
                        ForEach(labels, id: \.self) { label in
                            Label(label, systemImage: "tag").tag("label:" + label).badge(openCount("label:" + label))
                        }
                    }
                }
            }
            #if os(macOS)
                // Pinned above the lists, as wide as a selected row, like the switch at the top of the web sidebar.
                .safeAreaBar(edge: .top) {
                    SpacePicker(space: $store.space).padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 6)
                }
            #endif
                .toolbar {
                    ToolbarItem { Button { showSettings = true } label: { Image(systemName: "gearshape") }.help("Settings").accessibilityLabel("Settings") }
                }
    }
    /// A plain row, so it lines up with the rows above it rather than drawing as a button.
    func addRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title).foregroundStyle(Clean.textSecondary) } icon: { Image(systemName: "plus").foregroundStyle(Clean.textSecondary) }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    /// Ends Today with how many waiting tasks it leaves out, and opens them.
    func waitingRow(_ waiting: (count: Int, label: String)) -> some View {
        Button { search = ""; selection = "label:" + waiting.label } label: {
            Label { Text("\(waiting.count) waiting").foregroundStyle(Clean.textMuted) } icon: { Image(systemName: "hourglass").foregroundStyle(Clean.textMuted) }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .listRowBackground(Clean.page)
        .listRowSeparator(.hidden)
        .accessibilityIdentifier("waiting-in-today")
    }
    /// Right-click and long-press actions for a project or list in the sidebar.
    @ViewBuilder func projectMenu(_ project: Project) -> some View {
        Button { addTask(in: project.id) } label: { Label("Add task", systemImage: "plus") }
        Button { projectEditor = ProjectEditorSelection(project: project) } label: { Label("Edit \(project.noun)", systemImage: "pencil") }
        if project.isList && store.progress(for: project).done > 0 {
            Button { Task { await store.uncheckAll(in: project) } } label: { Label("Uncheck all", systemImage: "arrow.uturn.backward.circle") }
        }
        Divider()
        Button(role: .destructive) { pendingProjectDelete = project } label: { Label("Delete \(project.noun)", systemImage: "trash") }
    }
    /// Page actions for a project or list: add a heading, and for a list with checked items, uncheck them.
    @ViewBuilder func pageActions(_ project: Project) -> some View {
        Button { askForHeading(in: project) } label: { Label("Add heading", systemImage: "text.badge.plus") }
        if project.isList && store.progress(for: project).done > 0 {
            Button { Task { await store.uncheckAll(in: project) } } label: { Label("Uncheck all", systemImage: "arrow.uturn.backward.circle") }
                .disabled(store.busy)
        }
    }
    func askForHeading(in project: Project, renaming heading: Heading? = nil) {
        headingName = heading?.name ?? ""
        headingPrompt = HeadingPrompt(project: project, heading: heading)
    }
    fileprivate func saveHeading(_ prompt: HeadingPrompt) {
        let name = headingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let heading = prompt.heading {
            if name != heading.name { Task { await store.renameHeading(heading, to: name) } }
        } else {
            Task { await store.createHeading(in: prompt.project, name: name) }
        }
    }
    /// A heading's name in the project's color, its actions, and a thin line beneath.
    func headingRow(_ heading: Heading, in project: Project) -> some View {
        HStack(spacing: 8) {
            Text(heading.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Color(hex: project.color))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Menu {
                Button { askForHeading(in: project, renaming: heading) } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { Task { await store.deleteHeading(heading) } } label: { Label("Delete heading", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis").foregroundStyle(Clean.textMuted).frame(minWidth: 24, minHeight: 24).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(heading.name) actions")
        }
        .padding(.top, 18).padding(.bottom, 6)
        #if os(macOS)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: project.color).opacity(0.35)).frame(height: 1) }
        #endif
        .listRowBackground(Clean.page)
        .listRowSeparatorTint(Color(hex: project.color).opacity(0.4))
    }
    /// Adds a task under a heading, or without one.
    func addTaskRow(_ heading: Heading, in project: Project) -> some View {
        let noun = project.isList ? "item" : "task"
        return AddTaskInlineRow(title: "Add \(noun)") { editor = TaskEditorSelection(task: nil, heading: heading.id) }
            .accessibilityLabel("Add \(noun) to \(heading.name)")
            .listRowBackground(Clean.page)
            .listRowSeparator(.hidden)
    }
    /// A project's tasks under their headings: those without a heading first, then each heading in order.
    @ViewBuilder func groupedRows(_ tasks: [TodoTask], in project: Project) -> some View {
        let headings = project.sortedHeadings
        let known = Set(headings.map(\.id))
        ForEach(tasks.filter { task in task.heading_id.map { !known.contains($0) } ?? true }) { task in taskRow(task) }
        if !selecting {
            AddTaskInlineRow(title: project.isList ? "Add item" : "Add task") { addHere() }
                .listRowBackground(Clean.page)
                .listRowSeparator(.hidden)
        }
        ForEach(headings) { heading in
            headingRow(heading, in: project)
            ForEach(tasks.filter { $0.heading_id == heading.id }) { task in taskRow(task) }
            if !selecting { addTaskRow(heading, in: project) }
        }
        if !selecting {
            AddTaskInlineRow(title: "Add heading", tint: Clean.textMuted) { askForHeading(in: project) }
                .padding(.top, 4)
                .listRowBackground(Clean.page)
                .listRowSeparator(.hidden)
        }
    }
    /// One task in a list: its check button and summary, or a selection box while selecting.
    /// `goalLine` is set for a goal's next step in Today.
    func taskRow(_ task: TodoTask, goalLine: Project? = nil) -> some View {
        let isSelected = selectedIDs.contains(task.id)
        let plan = PlanMarks(goalLine: goalLine, isFinal: store.goal(of: task)?.final_task_id == task.id)
        let place = showsPlace ? store.allProjects.first { $0.id == task.project_id } : nil
        return Group {
            if selecting {
                Button { tapWhileSelecting(task, range: shiftHeld) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 17)).foregroundStyle(isSelected ? Clean.accent : Clean.borderControl)
                        TaskSummary(task: task, today: today, plan: plan, showsPlace: showsPlace, place: place)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityLabel("Select \(task.title)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Button { Task { await store.toggle(task) } } label: {
                        TaskCheck(priority: task.priority, completed: task.completed)
                    }.buttonStyle(.plain).disabled(store.busy).accessibilityLabel(task.completed ? "Restore \(task.title)" : "Complete \(task.title)")
                    Button {
                        if !modifiedClick(task) { editor = TaskEditorSelection(task: task) }
                    } label: { TaskSummary(task: task, today: today, plan: plan, marksStuckChip: true, showsPlace: showsPlace, place: place) }.buttonStyle(.plain)
                }
                // The chip sits inside the row's button, which would take its taps, so a button of its own lies over it.
                .overlayPreferenceValue(StuckChipBounds.self) { anchor in
                    if let anchor {
                        GeometryReader { proxy in
                            let rect = proxy[anchor]
                            Button { deepThink = .unstick(task) } label: { Color.clear.contentShape(Capsule()) }
                                .buttonStyle(.plain)
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .accessibilityLabel("Talk it through")
                                .accessibilityIdentifier("stuck-chip")
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .padding(.vertical, 9)
        .modifier(MacTaskRowChrome(selected: isSelected, showsActions: !selecting) { rowActions(task) })
        #else
        .padding(.vertical, 4)
        #endif
        // Lets Siri act on a task you can see: "snooze this until tonight".
        .appEntityIdentifier(EntityIdentifier(for: TaskEntity.self, identifier: task.id))
        .listRowBackground(isSelected ? Clean.accentSoft : Clean.page)
        .listRowSeparatorTint(Clean.rowDivider)
        .contextMenu {
            // A selected task shows actions for the whole selection.
            if isSelected && chosen.count > 1 {
                selectionMenu
            } else {
                TaskMenu(task: task, edit: { editor = TaskEditorSelection(task: task) },
                         goToProject: { search = ""; selection = task.project_id ?? "inbox" },
                         delete: { pendingDelete = task },
                         select: { startSelection(with: task) },
                         deepThink: { deepThink = $0 })
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !selecting {
                Button { Task { await store.toggle(task) } } label: {
                    Label(task.completed ? "Restore" : "Complete", systemImage: task.completed ? "arrow.uturn.backward" : "checkmark")
                }.tint(task.completed ? Clean.accent : Clean.success)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !selecting {
                Button { pendingDelete = task } label: { Label("Delete", systemImage: "trash") }.tint(Clean.danger)
                Button { editor = TaskEditorSelection(task: task) } label: { Label("Edit", systemImage: "pencil") }.tint(Clean.accent)
                if !task.completed {
                    Button { deepThink = .plan(task) } label: { Label(store.deepThinkTitle(.plan(task)), systemImage: "target") }.tint(Clean.textSecondary)
                }
            }
        }
        // VoiceOver reaches the stuck chip, which sits inside the row's button, as an action.
        .accessibilityAction(named: "Talk it through") { if task.isStuck { deepThink = .unstick(task) } }
    }
    #if os(macOS)
    /// The buttons that show at the right of a row under the pointer: schedule and the task's menu.
    @ViewBuilder func rowActions(_ task: TodoTask) -> some View {
        Menu {
            Picker("Date", selection: Binding(get: { task.due_date ?? "" }, set: { value in
                Task { await store.update(task, value.isEmpty ? ["due_date": NSNull(), "due_time": NSNull(), "reminder_minutes": NSNull(), "recurrence": NSNull()] : ["due_date": value]) }
            })) {
                ForEach(TaskMenu.dateChoices, id: \.0) { date, name, symbol, _ in Label(name, systemImage: symbol).tag(date) }
                Label("No date", systemImage: "circle.slash").tag("")
            }.pickerStyle(.inline)
        } label: { Image(systemName: "calendar").foregroundStyle(Clean.textSecondary).frame(width: 26, height: 26).contentShape(Rectangle()) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Schedule")
            .accessibilityLabel("Schedule \(task.title)")
        Menu {
            TaskMenu(task: task, edit: { editor = TaskEditorSelection(task: task) },
                     goToProject: { search = ""; selection = task.project_id ?? "inbox" },
                     delete: { pendingDelete = task },
                     select: { startSelection(with: task) },
                     deepThink: { deepThink = $0 })
        } label: { Image(systemName: "ellipsis").foregroundStyle(Clean.textSecondary).frame(width: 26, height: 26).contentShape(Rectangle()) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions for \(task.title)")
    }
    #endif
    /// The rows in their groups: under headings in a project, otherwise Next steps, Overdue, Today or one group per day.
    @ViewBuilder var groupedContent: some View {
        if let project = groupedProject {
            groupedRows(filtered, in: project)
        } else {
            ForEach(groups) { group in
                Section {
                    ForEach(group.tasks) { task in taskRow(task, goalLine: group.goals[task.id]) }
                } header: {
                    if let title = group.title {
                        ListSectionTitle(title: title, detail: group.detail, tone: group.tone)
                            #if os(iOS)
                            .textCase(nil)
                            #endif
                    }
                }
            }
        }
    }
    /// Nothing to show: no tasks, or no search results.
    var isEmpty: Bool { filtered.isEmpty && groupedProject?.sortedHeadings.isEmpty ?? true }
    /// What the list says when it is empty.
    var emptyMessage: (title: String, detail: String) {
        if selection == "search" && search.isEmpty { return ("Search tasks", "Titles, descriptions and labels.") }
        if !search.isEmpty { return ("Nothing found", "Try another word.") }
        return ("No tasks", emptyDescription)
    }
    /// The line beside the count: today's date in Today.
    var headerDetail: String? {
        selection == "today" && search.isEmpty ? Date().formatted(.dateTime.weekday(.wide).month(.wide).day()) : nil
    }
    func refresh() { Task { await store.perform { try await store.refresh() } } }
    /// iPhone lists leave search to the search tab.
    func detail(searchable: Bool = true) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                UnreachableBanner()
                if selecting { selectionBar }
                // A project with headings shows them, with their add rows, even before it has tasks.
                if isEmpty {
                    Group {
                        if selection == "search" && search.isEmpty {
                            ContentUnavailableView("Search tasks", systemImage: "magnifyingglass", description: Text("Titles, descriptions and labels."))
                        } else {
                            ContentUnavailableView {
                                Label(emptyMessage.title, systemImage: "checkmark.circle")
                            } description: {
                                Text(emptyMessage.detail)
                            } actions: {
                                if search.isEmpty && canAddHere {
                                    Button { addHere() } label: { Label("Add task", systemImage: "plus") }
                                        .buttonStyle(.borderedProminent).tint(Clean.accent)
                                }
                                if let project = groupedProject {
                                    Button { askForHeading(in: project) } label: { Label("Add heading", systemImage: "text.badge.plus") }
                                }
                                if let waiting = waitingInToday {
                                    Button("\(waiting.count) waiting") { selection = "label:" + waiting.label }
                                }
                            }
                        }
                    }
                    // The column stacks from the top left, so the empty state claims the width to sit centered,
                    // near the top as on the web.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 24)
                } else {
                    List {
                        if let goal = groupedProject, goal.isGoal {
                            GoalHeader(goal: goal)
                                .padding(.vertical, 4)
                                .listRowBackground(Clean.page)
                                .listRowSeparator(.hidden)
                        }
                        groupedContent
                        if addsInline && groupedProject == nil {
                            AddTaskInlineRow { addHere() }
                                .listRowBackground(Clean.page)
                                .listRowSeparator(.hidden)
                        }
                        if let waiting = waitingInToday { waitingRow(waiting) }
                    }.listStyle(.plain).scrollContentBackground(.hidden).refreshable { await store.perform { try await store.refresh() } }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background { Clean.page.ignoresSafeArea() }
                .overlay(alignment: .bottom) {
                    if let line = store.completionLine {
                        CompletionLineBanner(line: line).transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: store.completionLine)
                .navigationTitle(search.isEmpty ? title : "Search results")
                .navigationSubtitle(subtitle)
                .searchable(when: searchable, text: $search, prompt: "Search tasks")
                .toolbar {
                    Button { addHere() } label: { Label("Add task", systemImage: "plus") }.keyboardShortcut("n", modifiers: .command)
                    if voiceAvailable {
                        Button { voiceCapture = true } label: { Label("Add by voice", systemImage: "mic") }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                            .help("Add by voice")
                    }
                    // Phones have no modifier keys, so selecting starts here or from a task's menu. Lists pull to refresh.
                    Menu {
                        Button { startSelection() } label: { Label("Select tasks", systemImage: "checkmark.circle") }.disabled(selecting || filtered.isEmpty)
                        if let project = groupedProject { pageActions(project) }
                        Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(store.busy)
                    } label: { Label("More", systemImage: "ellipsis") }
                }
                .toolbar {
                    // Any project page can open a plan conversation. Lists are for packing and gifts, not goals.
                    if let project = groupedProject, !project.isList, !selecting {
                        ToolbarItem(placement: .primaryAction) {
                            let target = DeepThinkTarget.plan(project)
                            Button { deepThink = target } label: { Label(store.deepThinkTitle(target), systemImage: "target") }
                                .help(store.deepThinkTitle(target))
                                .accessibilityIdentifier("project-deep-think")
                        }
                    }
                    // A list's page shows its progress beside the title.
                    if let list = groupedProject, list.isList {
                        ToolbarItem(placement: .navigation) {
                            let progress = store.progress(for: list)
                            ListProgressIcon(done: progress.done, total: progress.total, color: Color(hex: list.color), size: 18)
                        }
                    }
                }
    }
    /// Under the title on iPhone and iPad: the date in Today, and how many tasks.
    var subtitle: String {
        guard let count = headerCount else { return "" }
        let tasks = count == 1 ? "1 task" : "\(count) tasks"
        return [headerDetail, tasks].compactMap { $0 }.joined(separator: " · ")
    }
    #if os(macOS)
    /// The Mac list: a top bar, a large title with its count, then the rows in a readable column, as in Todoist.
    var macDetail: some View {
        VStack(alignment: .leading, spacing: 0) {
            macTopBar
            UnreachableBanner()
            if selecting { selectionBar }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    macHeader.padding(.bottom, 10)
                    if let goal = groupedProject, goal.isGoal {
                        GoalHeader(goal: goal).padding(.bottom, 10)
                    }
                    if isEmpty {
                        if addsInline { AddTaskInlineRow { addHere() } }
                        VStack(spacing: 6) {
                            Text(emptyMessage.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Clean.text)
                            Text(emptyMessage.detail).font(.system(size: 13)).foregroundStyle(Clean.textSecondary)
                            if let project = groupedProject {
                                Button { askForHeading(in: project) } label: { Label("Add heading", systemImage: "text.badge.plus") }
                                    .buttonStyle(.plain).foregroundStyle(Clean.accent).padding(.top, 6)
                            }
                            if let waiting = waitingInToday {
                                Button("\(waiting.count) waiting") { selection = "label:" + waiting.label }
                                    .buttonStyle(.plain).foregroundStyle(Clean.accent).padding(.top, 6)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 56)
                    } else {
                        groupedContent
                        if addsInline && groupedProject == nil { AddTaskInlineRow { addHere() }.padding(.top, 2) }
                        if let waiting = waitingInToday { waitingRow(waiting) }
                    }
                }
                .frame(maxWidth: Self.readableWidth, alignment: .leading)
                .padding(.horizontal, 48)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Clean.page)
        .overlay(alignment: .bottom) {
            if let line = store.completionLine {
                CompletionLineBanner(line: line).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: store.completionLine)
        .navigationTitle(search.isEmpty ? title : "Search")
    }
    /// The large title, or the search field on the Search page.
    @ViewBuilder var macHeader: some View {
        if selection == "search" {
            VStack(alignment: .leading, spacing: 14) {
                Text("Search").font(.system(size: 26, weight: .bold)).foregroundStyle(Clean.text).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Clean.textMuted)
                    TextField("Search tasks", text: $search).textFieldStyle(.plain).focused($searchFocused)
                        .accessibilityIdentifier("search-field")
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Clean.textMuted) }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .font(.system(size: 15))
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Clean.subtle, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous).stroke(searchFocused ? Clean.borderStrong : Clean.border))
                if !search.isEmpty {
                    Text(filtered.count == 1 ? "1 result" : "\(filtered.count) results").font(.system(size: 13)).foregroundStyle(Clean.textSecondary)
                }
            }
        } else {
            let progress = groupedProject.flatMap { list -> (done: Int, total: Int, color: Color)? in
                guard list.isList else { return nil }
                let value = store.progress(for: list)
                return (value.done, value.total, Color(hex: list.color))
            }
            ListHeader(title: title, count: headerCount, progress: progress)
        }
    }
    /// The strip above the title: the sidebar button when the sidebar is hidden, and the page's actions.
    var macTopBar: some View {
        HStack(spacing: 6) {
            if !sidebarShown {
                SidebarIconButton(symbol: "sidebar.left", label: "Show sidebar") { toggleSidebar() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                // With the sidebar hidden, Add task and Search move here so Command-N and Command-F keep working.
                SidebarIconButton(symbol: "plus", label: "Add task (⌘N)", tint: Clean.accent) {
                    addTask(in: canAddHere ? (selection ?? "inbox") : "inbox")
                }
                .keyboardShortcut("n", modifiers: .command)
                SidebarIconButton(symbol: "magnifyingglass", label: "Search (⌘F)") { select("search") }
                    .keyboardShortcut("f", modifiers: .command)
            }
            Spacer(minLength: 0)
            if let project = groupedProject, !project.isList, !selecting {
                let target = DeepThinkTarget.plan(project)
                Button { deepThink = target } label: {
                    Label(store.deepThinkTitle(target), systemImage: "target")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Clean.textSecondary)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Clean.hover, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.deepThinkTitle(target))
                .accessibilityIdentifier("project-deep-think")
            }
            Menu {
                Button { startSelection() } label: { Label("Select tasks", systemImage: "checkmark.circle") }.disabled(selecting || filtered.isEmpty)
                if let project = groupedProject { pageActions(project) }
                Divider()
                Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(store.busy)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)).foregroundStyle(Clean.textSecondary)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions")
        }
        // Lines the buttons up with the window's traffic lights, leaving room for them when the sidebar is hidden.
        .padding(.leading, sidebarShown ? 16 : 84)
        .padding(.trailing, 14)
        .frame(height: 28)
        .padding(.top, 1)
        .padding(.bottom, 9)
        .background {
            // Command-R refreshes, as the old toolbar button did.
            Button("Refresh", action: refresh).keyboardShortcut("r", modifiers: .command)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    func toggleSidebar() { withAnimation(.snappy(duration: 0.22)) { sidebarShown.toggle() } }
    func select(_ list: String) {
        selection = list
        if list == "search" { Task { try? await Task.sleep(for: .milliseconds(50)); searchFocused = true } }
    }
    /// The Mac sidebar: Add task, Search, the views with counts, then projects, lists and labels, and Settings at the foot.
    var macSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                SidebarIconButton(symbol: "sidebar.left", label: "Hide sidebar") { toggleSidebar() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .padding(.top, 1)
            .padding(.bottom, 9)
            SpacePicker(space: $store.space).padding(.horizontal, 12).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SidebarAddTask(add: { addTask(in: canAddHere ? (selection ?? "inbox") : "inbox") },
                                   voice: voiceAvailable ? { voiceCapture = true } : nil)
                    SidebarRow(title: "Search", selected: selection == "search", icon: {
                        Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Clean.textSecondary)
                    }) { select("search") }
                        .keyboardShortcut("f", modifiers: .command)
                    ForEach(SmartView.views) { view in
                        SidebarRow(title: view.name, count: ["completed", "upcoming"].contains(view.id) ? 0 : openCount(view.id),
                                   selected: selection == view.id, icon: { SmartViewIcon(view: view) }) { select(view.id) }
                            .contextMenu {
                                if view.id != "completed" { Button { addTask(in: view.id) } label: { Label("Add task", systemImage: "plus") } }
                            }
                    }
                    SidebarSectionHeader(title: "My projects", expanded: $projectsExpanded,
                                         add: { projectEditor = ProjectEditorSelection(project: nil) }, addLabel: "Add project")
                    if projectsExpanded {
                        ForEach(store.plainProjects) { project in
                            SidebarRow(title: project.name, count: openCount(project.id), selected: selection == project.id, icon: {
                                Text("#").font(.system(size: 16, weight: .medium)).foregroundStyle(Color(hex: project.color))
                            }) { select(project.id) }
                                .contextMenu { projectMenu(project) }
                        }
                        if store.plainProjects.isEmpty {
                            sidebarAddRow("Add project") { projectEditor = ProjectEditorSelection(project: nil) }
                        }
                    }
                    SidebarSectionHeader(title: "Lists", expanded: $listsExpanded,
                                         add: { projectEditor = ProjectEditorSelection(project: nil, kind: "list") }, addLabel: "Add list")
                    if listsExpanded {
                        ForEach(store.lists) { list in
                            let progress = store.progress(for: list)
                            SidebarRow(title: list.name, count: progress.total - progress.done, selected: selection == list.id, icon: {
                                ListProgressIcon(done: progress.done, total: progress.total, color: Color(hex: list.color), size: 15)
                            }) { select(list.id) }
                                .contextMenu { projectMenu(list) }
                        }
                        if store.lists.isEmpty {
                            sidebarAddRow("Add list") { projectEditor = ProjectEditorSelection(project: nil, kind: "list") }
                        }
                    }
                    let labels = Array(Set(store.tasks.flatMap(\.labels))).sorted()
                    if !labels.isEmpty {
                        SidebarSectionHeader(title: "Labels", expanded: $labelsExpanded)
                        if labelsExpanded {
                            ForEach(labels, id: \.self) { label in
                                SidebarRow(title: label, count: openCount("label:" + label), selected: selection == "label:" + label, icon: {
                                    Image(systemName: "tag").font(.system(size: 14)).foregroundStyle(Clean.textMuted)
                                }) { select("label:" + label) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            Rectangle().fill(Clean.rowDivider).frame(height: 1)
            SidebarRow(title: "Settings", selected: false, icon: {
                Image(systemName: "gearshape").font(.system(size: 15)).foregroundStyle(Clean.textSecondary)
            }) { showSettings = true }
                .keyboardShortcut(",", modifiers: .command)
                .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .frame(width: sidebarWidth)
        .background(Clean.sidebar)
    }
    /// A quiet "+ Add project" under an empty sidebar group.
    func sidebarAddRow(_ title: String, action: @escaping () -> Void) -> some View {
        SidebarRow(title: title, selected: false, icon: {
            Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(Clean.textMuted)
        }, action: action)
        .foregroundStyle(Clean.textMuted)
    }
    #endif
    #if os(iOS)
    /// iPhone: Inbox, Today and Upcoming as tabs, everything else under Browse.
    var tabs: some View {
        TabView(selection: Binding(get: { Self.tabLists.contains(selection ?? "") || selection == "search" ? selection ?? "today" : "browse" },
                                   set: { tab in
                                       if selection == "search" && tab != "search" { search = "" }
                                       selection = tab == "browse" ? browsePath.last ?? "browse" : tab
                                   })) {
            Tab("Inbox", systemImage: "tray", value: "inbox") { NavigationStack { detail(searchable: false) } }
            Tab("Today", systemImage: "sun.max", value: "today") { NavigationStack { detail(searchable: false) } }
            Tab("Upcoming", systemImage: "calendar", value: "upcoming") { NavigationStack { detail(searchable: false) } }
            Tab("Browse", systemImage: "list.bullet", value: "browse") {
                NavigationStack(path: $browsePath) {
                    sidebar(includeTabLists: false).navigationTitle("Browse")
                        .navigationDestination(for: String.self) { _ in detail(searchable: false) }
                }
            }
            Tab(value: "search", role: .search) { NavigationStack { detail() } }
        }
    }
    #endif
    @ViewBuilder var layout: some View {
        #if os(iOS)
        if sizeClass == .compact {
            tabs
        } else {
            NavigationSplitView { sidebar(includeTabLists: true).navigationTitle("").navigationBarTitleDisplayMode(.inline) } detail: { detail() }
        }
        #else
        // Drawn by hand rather than with a split view, so the sidebar runs the full height under the traffic lights
        // in its own warm color, with no stock selection or toolbar, as in Todoist.
        HStack(spacing: 0) {
            if sidebarShown {
                macSidebar
                    .overlay(alignment: .trailing) { SidebarResizeHandle(width: $sidebarWidth).offset(x: 4) }
                    .transition(.move(edge: .leading))
                Rectangle().fill(Clean.border).frame(width: 1)
            }
            // Keeps the window from squeezing the tasks out in favor of the sidebar.
            macDetail.frame(minWidth: 340)
        }
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.narrowWidth } action: { isNarrow in
            narrow = isNarrow
            sidebarShown = !isNarrow
        }
        .task(id: store.allTasks.isEmpty) {
            // Screenshots: open a list, wait for it to draw, save the window, and quit if asked.
            guard !store.allTasks.isEmpty else { return }
            if let list = WindowSnapshot.openList { select(list) }
            if WindowSnapshot.hidesSidebar { sidebarShown = false }
            guard let directory = WindowSnapshot.directory else { return }
            try? await Task.sleep(for: .seconds(2))
            DeepThinkStub.snapshot(to: directory)
            if WindowSnapshot.quits { NSApp.terminate(nil) }
        }
        #endif
    }
    var body: some View {
        layout
        .onChange(of: selection) { _, list in
            endSelection()
            #if os(iOS)
            // Lists without a tab open inside Browse, including Go to project from another tab.
            if sizeClass == .compact, let list, !Self.tabLists.contains(list), !["browse", "search"].contains(list), browsePath != [list] { browsePath = [list] }
            #else
            // In a narrow window the sidebar is opened to pick a list, so close it again to show that list.
            if narrow { withAnimation(.snappy(duration: 0.22)) { sidebarShown = false } }
            // Search lives on its own page on a Mac, so leaving it clears the words.
            if list != "search" { search = "" }
            #endif
        }
        #if os(iOS)
        .onChange(of: browsePath) { _, path in
            if path.isEmpty, !Self.tabLists.contains(selection ?? ""), selection != "search" { selection = "browse" }
        }
        .onChange(of: sizeClass) { _, size in
            if size != .compact, ["browse", "search"].contains(selection) { selection = "today" }
        }
        #endif
        .onChange(of: store.space) {
            endSelection()
            if let selection, selection.hasPrefix("label:") || store.allProjects.contains(where: { $0.id == selection }) { self.selection = "today" }
        }
        // Drop tasks that left the list: completed, deleted, moved or filtered out.
        .onChange(of: filtered.map(\.id)) { _, ids in
            let kept = selectedIDs.intersection(ids)
            guard kept != selectedIDs else { return }
            selectedIDs = kept
            if kept.isEmpty { endSelection() }
        }
        .confirmationDialog("Permanently delete \(count(chosen.count))?", isPresented: $pendingBulkDelete) {
            Button("Delete \(count(chosen.count))", role: .destructive) {
                let targets = chosen
                Task { await store.deleteMany(targets) }
            }
        }
        // Initial covers a tap that launched the app, which arrives before this view exists.
        .onChange(of: notifications.settingsRequested, initial: true) { _, requested in
            guard requested else { return }
            showSettings = true
            notifications.settingsRequested = false
        }
        .onChange(of: notifications.selectedTaskID, initial: true) { _, id in
            guard let id else { return }
            if let target = store.allTasks.first(where: { $0.id == id }) {
                store.space = target.inSpace
                editor = TaskEditorSelection(task: target)
            }
            notifications.selectedTaskID = nil
        }
        .sheet(item: $editor) { destination in
            if let task = destination.task {
                TaskDetailView(taskID: task.id, list: filtered.map(\.id), goToProject: { project in search = ""; selection = project ?? "inbox" })
                    #if os(iOS)
                    // A large sheet on iPad leaves room for the details column.
                    .presentationSizing(.page)
                    #endif
            } else {
                TaskEditorView(task: nil, initialProject: store.projects.contains(where: { $0.id == selection }) ? selection : nil, initialDate: selection == "today" ? Date() : nil,
                               initialHeading: destination.heading)
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .deepThinkSheet(item: $deepThink)
        .deepThinkStubLaunch($deepThink)
        // A check-in or stuck notification opens its conversation, over whatever was open.
        .onChange(of: notifications.conversationRequest, initial: true) { _, request in
            guard let request else { return }
            notifications.conversationRequest = nil
            if let id = request.taskID, let target = store.allTasks.first(where: { $0.id == id }) { store.space = target.inSpace }
            let covered = editor != nil || showSettings || projectEditor != nil || voiceCapture || deepThink != nil
            editor = nil; showSettings = false; projectEditor = nil; voiceCapture = false; deepThink = nil
            Task {
                // A sheet that is closing has to finish before another can open.
                if covered { try? await Task.sleep(for: .milliseconds(650)) }
                deepThink = request
            }
        }
        // An almost done notification opens its goal.
        .onChange(of: notifications.selectedProjectID, initial: true) { _, id in
            guard let id else { return }
            notifications.selectedProjectID = nil
            guard let project = store.allProjects.first(where: { $0.id == id }) else { return }
            editor = nil
            store.space = project.inSpace
            search = ""
            selection = project.id
        }
        .sheet(isPresented: $voiceCapture) { VoiceTaskView() }
        .task(id: store.server) { voiceAvailable = await store.voiceAvailable() }
        .sheet(item: $projectEditor) { ProjectEditorView(project: $0.project, newKind: $0.kind) }
        .alert(headingPrompt?.heading == nil ? "Add heading" : "Rename heading", isPresented: Binding(get: { headingPrompt != nil }, set: { if !$0 { headingPrompt = nil } }), presenting: headingPrompt) { prompt in
            TextField("Heading name", text: $headingName)
            Button("Cancel", role: .cancel) {}
            Button(prompt.heading == nil ? "Add" : "Save") { saveHeading(prompt) }
        }
        .tasksErrorAlert(active: editor == nil && projectEditor == nil && headingPrompt == nil && !showSettings && !voiceCapture && deepThink == nil, bannerShowsUnreachable: true)
        .confirmationDialog("Permanently delete this task?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { task in
            Button("Delete task", role: .destructive) { Task { await store.perform { try await store.delete(task) } } }
        }
        .confirmationDialog(pendingProjectDelete?.isList == true ? "Delete this list? Its items will move to Inbox." : "Delete this project? Its tasks will move to Inbox.", isPresented: Binding(get: { pendingProjectDelete != nil }, set: { if !$0 { pendingProjectDelete = nil } }), presenting: pendingProjectDelete) { project in
            Button("Delete \(project.noun)", role: .destructive) { Task { await store.perform {
                try await store.api.send("/api/v1/projects/\(project.id)", method: "DELETE")
                if selection == project.id { selection = "inbox" }
                try await store.refresh()
            } } }
        }
    }
}
/// Personal or Work. The app shows one space at a time.
/// Drawn by hand to match the web's space switch: a quiet track with a raised segment, not the system's bright pill.
struct SpacePicker: View {
    @Binding var space: Space
    @Namespace private var segment
    #if os(macOS)
    static let height: CGFloat = 28
    static let font = Font.body.weight(.medium)
    #else
    static let height: CGFloat = 34
    static let font = Font.subheadline.weight(.medium)
    #endif
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Space.allCases) { option in
                let isSelected = option == space
                Button { space = option } label: {
                    HStack(spacing: 6) {
                        Image(systemName: option.symbol).imageScale(.small)
                        Text(option.name)
                    }
                    .font(Self.font)
                    .foregroundStyle(isSelected ? Clean.text : Clean.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: Self.height - 4)
                    .padding(.vertical, 1)
                    .background {
                        if isSelected {
                            Capsule().fill(Clean.raised)
                                .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                                .matchedGeometryEffect(id: "selected", in: segment)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        // Only the switch animates; the lists change at once.
        .animation(.snappy(duration: 0.2), value: space)
        .padding(2)
        .frame(minHeight: Self.height)
        .background(Clean.track, in: Capsule())
        // Reads as the segmented control it replaces.
        .accessibilityRepresentation {
            Picker("Space", selection: $space) {
                ForEach(Space.allCases) { Text($0.name).tag($0) }
            }.pickerStyle(.segmented)
        }
    }
}
/// What a task row adds for goals: the goal line for a next step in Today, and the final task's mark.
struct PlanMarks {
    var goalLine: Project?
    var isFinal = false
}
/// Where a row's stuck chip is drawn.
struct StuckChipBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
/// Title, description and details of a task row, with where the task lives at the right, as in Todoist.
struct TaskSummary: View {
    let task: TodoTask
    let today: String
    var plan = PlanMarks()
    /// Reports where the "Pushed N times" chip is, so the row can lay a button over it.
    var marksStuckChip = false
    /// Shows the task's project, or Inbox, at the right of the details line.
    var showsPlace = false
    var place: Project? = nil
    #if os(macOS)
    static let titleFont = Font.system(size: 14)
    static let detailFont = Font.system(size: 12)
    #else
    static let titleFont = Font.body
    static let detailFont = Font.footnote
    #endif
    var hasDetails: Bool {
        task.due_date != nil || task.reminder_minutes != nil || task.snoozedInstant.map { $0 > Date() } == true
            || !task.checklist.isEmpty || !task.labels.isEmpty || plan.isFinal || task.isStuck
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let goal = plan.goalLine { GoalLine(goal: goal) }
            Text(task.title).font(Self.titleFont).strikethrough(task.completed).foregroundStyle(task.completed ? Clean.textMuted : Clean.text)
                .fixedSize(horizontal: false, vertical: true)
            if !task.description.isEmpty {
                Text(task.description).font(Self.detailFont).foregroundStyle(Clean.textSecondary).lineLimit(1)
            }
            if hasDetails || showsPlace {
                HStack(spacing: 10) {
                    if let due = task.due_date, let label = DueText.label(task, today: today) {
                        Label { Text(label) } icon: { Image(systemName: task.recurrence == nil ? "calendar" : "repeat") }
                            .labelStyle(.tight)
                            .foregroundStyle(DueText.color(due, today: today, completed: task.completed))
                    }
                    if task.reminder_minutes != nil {
                        Image(systemName: task.isAlarm ? "alarm" : "bell").foregroundStyle(Clean.textMuted)
                            .accessibilityLabel(task.isAlarm ? "Alarm set" : "Reminder set")
                    }
                    if let snoozed = task.snoozedInstant, snoozed > Date() {
                        Label(snoozed.formatted(date: .omitted, time: .shortened), systemImage: "zzz").labelStyle(.tight)
                            .foregroundStyle(Clean.textMuted).accessibilityLabel("Snoozed until \(snoozed.formatted(date: .omitted, time: .shortened))")
                    }
                    if !task.checklist.isEmpty {
                        Label("\(task.checklist.filter { $0.completed }.count)/\(task.checklist.count)", systemImage: "checklist").labelStyle(.tight)
                            .foregroundStyle(Clean.textMuted)
                            .accessibilityLabel("\(task.checklist.filter { $0.completed }.count) of \(task.checklist.count) checklist items completed")
                    }
                    ForEach(task.labels, id: \.self) { label in
                        Label(label, systemImage: "tag").labelStyle(.tight).foregroundStyle(Clean.textMuted)
                    }
                    if plan.isFinal { Label("Final", systemImage: "flag.checkered").labelStyle(.tight).foregroundStyle(Clean.textSecondary) }
                    if task.isStuck {
                        StuckChip(count: task.push_count ?? 0)
                            .anchorPreference(key: StuckChipBounds.self, value: .bounds) { marksStuckChip ? $0 : nil }
                    }
                    if showsPlace {
                        Spacer(minLength: 8)
                        ProjectTag(project: place)
                    }
                }
                .font(Self.detailFont)
                .lineLimit(1)
            }
            if let cue = task.cueText {
                Label(cue, systemImage: "arrow.turn.down.right").font(Self.detailFont).foregroundStyle(Clean.textSecondary).lineLimit(2)
                    .accessibilityLabel("Cue: \(cue)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
/// A label with its icon close to its text, as in the details line of a row.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}
extension LabelStyle where Self == TightLabelStyle {
    static var tight: TightLabelStyle { TightLabelStyle() }
}
/// Right-click and long-press actions for a task, matching the web menu.
struct TaskMenu: View {
    @EnvironmentObject var store: Store
    let task: TodoTask
    let edit: () -> Void
    let goToProject: () -> Void
    let delete: () -> Void
    let select: () -> Void
    /// Opens a deep think conversation about the task.
    var deepThink: ((DeepThinkTarget) -> Void)? = nil
    static func day(_ offset: Int) -> String {
        DateOnly.string(Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date())
    }
    var dates: [(String, String, String, Color)] { Self.dateChoices }
    static var dateChoices: [(String, String, String, Color)] {
        let weekday = Calendar.current.component(.weekday, from: Date()) // Sunday is 1
        let options = [(Self.day(0), "Today", "calendar", Clean.textMuted), (Self.day(1), "Tomorrow", "sunrise", Clean.textMuted),
                       (Self.day(weekday == 1 ? 0 : 7 - weekday), "This weekend", "sofa", Clean.textMuted),
                       (Self.day((9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7), "Next week", "arrow.right.to.line", Clean.textMuted)]
        // The weekend can be today or tomorrow; keep one choice per date.
        return options.filter { option in options.first { $0.0 == option.0 }?.1 == option.1 }
    }
    var body: some View {
        Button(action: edit) { Label("Edit", systemImage: "pencil") }
        if let deepThink, !task.completed {
            Button { deepThink(.plan(task)) } label: { Label(store.deepThinkTitle(.plan(task)), systemImage: "target") }
        }
        Button(action: goToProject) { Label("Go to project", systemImage: "list.bullet.indent") }
        GoalStepItems(task: task)
        Button { Task { await store.toggle(task) } } label: {
            Label(task.completed ? "Restore" : "Complete", systemImage: task.completed ? "arrow.uturn.backward.circle" : "checkmark.circle")
        }
        Button(action: select) { Label("Select", systemImage: "checkmark.square") }
        Divider()
        Section("Date") {
            Picker("Date", selection: Binding(get: { task.due_date ?? "" }, set: { value in
                Task { await store.update(task, value.isEmpty ? ["due_date": NSNull(), "due_time": NSNull(), "reminder_minutes": NSNull(), "recurrence": NSNull()] : ["due_date": value]) }
            })) {
                // Palette pickers color each symbol with its tint.
                ForEach(dates, id: \.0) { date, name, symbol, color in Label(name, systemImage: symbol).tint(color).tag(date) }
                Label("No date", systemImage: "circle.slash").tint(Clean.textMuted).tag("")
            }.pickerStyle(.palette).menuActionDismissBehavior(.enabled)
        }
        Section("Priority") {
            Picker("Priority", selection: Binding(get: { task.priority }, set: { value in Task { await store.update(task, ["priority": value]) } })) {
                ForEach([(1, "Urgent"), (2, "High"), (3, "Medium"), (4, "Normal")], id: \.0) { value, name in
                    Label(name, systemImage: value == 4 ? "flag" : "flag.fill").tint(Clean.priority(value)).tag(value)
                }
            }.pickerStyle(.palette).menuActionDismissBehavior(.enabled)
        }
        Divider()
        if task.due_time != nil {
            Picker(selection: Binding(get: { task.reminder_minutes ?? -1 }, set: { value in
                Task { await store.update(task, ["reminder_minutes": value < 0 ? NSNull() : value]) }
            })) {
                Text("None").tag(-1)
                Text("At due time").tag(0)
                ForEach([5, 15, 30], id: \.self) { Text("\($0) minutes before").tag($0) }
                Text("1 hour before").tag(60)
                Text("1 day before").tag(1440)
            } label: { Label("Reminder", systemImage: "bell") }.pickerStyle(.menu)
        }
        if !task.completed {
            Menu {
                Button("15 minutes") { Task { await store.snooze(task, minutes: 15) } }
                Button("1 hour") { Task { await store.snooze(task, minutes: 60) } }
                Button("3 hours") { Task { await store.snooze(task, minutes: 180) } }
                Button("Tomorrow 09:00") { Task { await store.snooze(task, until: TaskActions.tomorrowMorning()) } }
            } label: { Label("Snooze", systemImage: "zzz") }
        }
        Picker(selection: Binding(get: { task.project_id ?? "" }, set: { value in
            Task { await store.update(task, ["project_id": value.isEmpty ? NSNull() : value]) }
        })) {
            Label("Inbox", systemImage: "tray").tag("")
            ForEach(store.plainProjects) { project in Text("# " + project.name).tag(project.id) }
            if !store.lists.isEmpty {
                Section("Lists") { ForEach(store.lists) { list in Text(list.name).tag(list.id) } }
            }
        } label: { Label("Move to", systemImage: "folder") }.pickerStyle(.menu)
        Button { Task { await store.update(task, ["space": store.space.other.rawValue, "project_id": NSNull()]) } } label: {
            Label("Move to \(store.space.other.name)", systemImage: store.space.other.symbol)
        }
        Button { Task { await store.duplicate(task) } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button {
            let link = "\(store.server)/?task=\(task.id)"
            #if os(iOS)
            UIPasteboard.general.string = link
            #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
            #endif
        } label: { Label("Copy link to task", systemImage: "link") }
        Divider()
        Button(role: .destructive, action: delete) { Label("Delete task", systemImage: "trash") }
    }
}
struct TaskEditorView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let task: TodoTask?
    let initialProject: String?
    let initialDate: Date?
    /// A new task's heading in `initialProject`.
    var initialHeading: String? = nil
    @State private var draft = TaskDraft()
    @State private var date = Date()
    @State private var hasDate = false
    @State private var labels = ""
    @State private var deleteConfirmation = false
    @State private var smart = false
    @State private var parsed: ParsedTask?
    @State private var parsedInput = ""
    @State private var parsing = false
    @State private var parseError = ""
    @State private var clock = Date()
    @State private var hasTime = false
    @State private var alarmDenied = false
    var detected: ParsedTask? { smart && parsedInput == draft.title && !(parsed?.recognized.isEmpty ?? true) ? parsed : nil }
    /// Apple's list has no "UTC", the default for tasks from the API and MCP, so keep the task's own zone selectable.
    var timeZones: [String] {
        let known = TimeZone.knownTimeZoneIdentifiers
        return known.contains(draft.time_zone) ? known : [draft.time_zone] + known
    }
    func resolvedDraft() -> TaskDraft {
        var result = draft
        result.due_date = hasDate ? DateOnly.string(date) : nil
        let parts = Calendar.current.dateComponents([.hour, .minute], from: clock)
        result.due_time = hasDate && hasTime ? String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0) : nil
        if result.due_time == nil { result.reminder_minutes = nil }
        if !hasDate { result.recurrence = nil }
        result.labels = labels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let value = detected {
            result.title = value.title
            result.due_date = value.due_date ?? result.due_date
            result.due_time = value.due_time ?? result.due_time
            if value.due_time != nil { result.reminder_minutes = value.reminder_minutes }
            result.recurrence = value.recurrence ?? result.recurrence
            result.priority = value.priority ?? result.priority
            result.project_id = value.project_id ?? result.project_id
            // A heading belongs to one project.
            if result.project_id != draft.project_id { result.heading_id = nil }
            result.labels = Array(Set(result.labels + value.labels)).sorted()
        }
        return result
    }
    func headings(of project: String?) -> [Heading] { store.allProjects.first { $0.id == project }?.sortedHeadings ?? [] }
    /// Keeps the draft and adopts the latest version, so the next attempt succeeds on purpose.
    func conflict(_ retry: String) async throws -> APIError {
        try await store.refresh()
        guard let latest = store.allTasks.first(where: { $0.id == task?.id }) else {
            return APIError(message: "This task was deleted on another device.")
        }
        draft.version = latest.version
        return APIError(message: "This task changed on another device. " + retry)
    }
    func loadTime(_ value: String?) {
        hasTime = value != nil
        let parts = (value ?? "09:00").split(separator: ":").compactMap { Int($0) }
        clock = Calendar.current.date(bySettingHour: parts.first ?? 9, minute: parts.last ?? 0, second: 0, of: Date()) ?? Date()
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Task title, e.g. Order pizza Friday afternoon", text: $draft.title)
                Toggle("Detect dates, times and details", isOn: $smart).tint(Clean.success)
                if parsing { ProgressView("Reading details...") }
                if !parseError.isEmpty { Text(parseError + " Turn off detail detection to enter fields manually.").foregroundStyle(Clean.danger) }
                if let value = detected {
                    Section("Detected details") {
                        Text(value.title).font(.headline)
                        Text([value.due_date, value.due_time, value.due_time == nil ? nil : value.time_zone, value.recurrence, value.priority.map { "Priority \($0)" }, value.labels.isEmpty ? nil : value.labels.joined(separator: ", "), store.projects.first(where: { $0.id == value.project_id })?.name].compactMap { $0 }.joined(separator: " · "))
                        if value.due_time != nil { Text(value.reminder_minutes == 0 ? "Reminder at due time" : "Reminder \(value.reminder_minutes ?? 0) minutes before") }
                        Button("Use details and edit") {
                            draft = resolvedDraft(); hasDate = draft.due_date != nil
                            date = draft.due_date.map(DateOnly.date) ?? Date()
                            loadTime(draft.due_time); labels = draft.labels.joined(separator: ", "); smart = false
                        }
                    }
                }
                TextField("Description", text: $draft.description, axis: .vertical).lineLimit(3...6)
                Section("Checklist") {
                    ForEach($draft.checklist) { $item in
                        HStack {
                            Button { item.completed.toggle() } label: {
                                Image(systemName: item.completed ? "checkmark.square.fill" : "square")
                            }.buttonStyle(.plain).accessibilityLabel("Toggle \(item.title)")
                            TextField("Item title", text: $item.title).strikethrough(item.completed)
                            Button(role: .destructive) { draft.checklist.removeAll { $0.id == item.id } } label: {
                                Image(systemName: "xmark")
                            }.buttonStyle(.plain).accessibilityLabel("Remove \(item.title)")
                        }.disabled(task?.completed == true)
                    }
                    if task?.completed == true {
                        Text("Reopen this task to change its checklist.").font(.caption).foregroundStyle(Clean.textSecondary)
                    } else {
                        Button { draft.checklist.append(ChecklistItem()) } label: { Label("Add item", systemImage: "plus") }
                            .disabled(draft.checklist.count >= 100)
                    }
                }
                Section {
                Picker("Project", selection: $draft.project_id) {
                    Text("Inbox").tag(nil as String?)
                    ForEach(store.plainProjects) { Text($0.name).tag(Optional($0.id)) }
                    if !store.lists.isEmpty {
                        Section("Lists") { ForEach(store.lists) { Text($0.name).tag(Optional($0.id)) } }
                    }
                }
                .onChange(of: draft.project_id) { _, project in
                    // A heading belongs to one project, so moving the task leaves it behind.
                    if let heading = draft.heading_id, !headings(of: project).contains(where: { $0.id == heading }) { draft.heading_id = nil }
                }
                if !headings(of: draft.project_id).isEmpty {
                    Picker("Heading", selection: $draft.heading_id) {
                        Text("None").tag(nil as String?)
                        ForEach(headings(of: draft.project_id)) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                Toggle("Due date", isOn: $hasDate).tint(Clean.success)
                if hasDate {
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    Toggle("Due time", isOn: $hasTime).tint(Clean.success)
                    if hasTime {
                        DatePicker("Time", selection: $clock, displayedComponents: .hourAndMinute)
                        Picker("Time zone", selection: $draft.time_zone) {
                            ForEach(timeZones, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Reminder", selection: $draft.reminder_minutes) {
                            Text("None").tag(nil as Int?)
                            Text("At due time").tag(Optional(0))
                            ForEach([5, 15, 30, 60, 1440], id: \.self) { Text("\($0) minutes before").tag(Optional($0)) }
                            if let minutes = draft.reminder_minutes, ![0,5,15,30,60,1440].contains(minutes) { Text("\(minutes) minutes before").tag(Optional(minutes)) }
                        }
                        if draft.reminder_minutes != nil {
                            Picker("Alert", selection: $draft.alert_style) {
                                Text("Notification").tag("notification")
                                Text("Alarm on iPhone").tag("alarm")
                            }
                            .onChange(of: draft.alert_style) { _, style in
                                #if os(iOS)
                                guard style == "alarm" else { return }
                                Task { if !(await Alarms.shared.requestPermission()) { alarmDenied = true } }
                                #endif
                            }
                            #if os(iOS)
                            if alarmDenied && draft.alert_style == "alarm" {
                                Text("Alarms are off for this app in Settings. This device will show a notification instead.").font(.caption).foregroundStyle(Clean.textSecondary)
                            }
                            #endif
                        }
                    }
                    Picker("Repeat", selection: $draft.recurrence) {
                        Text("Does not repeat").tag(nil as String?)
                        Text("Every day").tag(Optional("daily"))
                        Text("Every week").tag(Optional("weekly"))
                        Text("Every month").tag(Optional("monthly"))
                    }
                }
                Picker("Priority", selection: $draft.priority) {
                    Text("Urgent").tag(1); Text("High").tag(2); Text("Medium").tag(3); Text("Normal").tag(4)
                }
                TextField("Labels, separated by commas", text: $labels)
                }.disabled(detected != nil)
                if task != nil { Button("Delete task", role: .destructive) { deleteConfirmation = true } }
            }.formStyle(.grouped).navigationTitle(task == nil ? "Add task" : "Edit task")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await store.perform {
                            do { try await store.save(resolvedDraft(), id: task?.id) }
                            catch let error as APIError where error.status == 409 {
                                throw try await conflict("Your edits are still here. Save again to replace that change, or cancel to keep it.")
                            }
                            dismiss()
                        } } }.disabled(store.busy || parsing || !parseError.isEmpty || (smart && parsedInput != draft.title) || draft.title.trimmingCharacters(in: .whitespaces).isEmpty || draft.checklist.contains { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    }
                }
        }.frame(idealWidth: 520, idealHeight: 560)
            .tasksErrorAlert()
            .onAppear {
                if let task {
                    draft = TaskDraft(title: task.title, description: task.description, project_id: task.project_id, heading_id: task.heading_id, due_date: task.due_date, due_time: task.due_time, time_zone: task.time_zone, reminder_minutes: task.reminder_minutes, priority: task.priority, labels: task.labels, checklist: task.checklist, recurrence: task.recurrence, alert_style: task.alert_style ?? "notification", version: task.version)
                    labels = task.labels.joined(separator: ", ")
                    loadTime(task.due_time)
                    hasDate = task.due_date != nil
                    date = task.due_date.map(DateOnly.date) ?? Date()
                } else { smart = true; draft.space = store.space.rawValue; draft.project_id = initialProject; draft.heading_id = initialProject == nil ? nil : initialHeading; hasDate = initialDate != nil; date = initialDate ?? Date() }
            }
            .task(id: draft.title + draft.time_zone + String(smart)) {
                parsed = nil; parsedInput = ""; parseError = ""
                guard smart, !draft.title.trimmingCharacters(in: .whitespaces).isEmpty else { parsing = false; return }
                parsing = true
                let input = draft.title
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    let value: ParsedTask = try await store.api.request("/api/v1/tasks/parse", method: "POST", body: API.body(["text": input, "time_zone": draft.time_zone]))
                    try Task.checkCancellation()
                    parsed = value; parsedInput = input; parsing = false
                } catch {
                    if !Task.isCancelled { parseError = error.localizedDescription; parsing = false }
                }
            }
            .confirmationDialog("Permanently delete this task?", isPresented: $deleteConfirmation) {
                Button("Delete task", role: .destructive) { if let task { Task { await store.perform {
                    var target = task
                    target.version = draft.version ?? task.version
                    do { try await store.delete(target) }
                    catch let error as APIError where error.status == 409 {
                        throw try await conflict("Confirm delete again to remove it anyway.")
                    }
                    dismiss()
                } } } }
            }
    }
}
struct ProjectEditorView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let project: Project?
    /// What a new one starts as: "project" or "list".
    var newKind = "project"
    @State private var name = ""
    @State private var color = "#2563eb"
    @State private var space = Space.personal
    @State private var kind = "project"
    /// Deep think: "" for a plain project, or active, someday or dropped.
    @State private var goalState = ""
    @State private var outcome = ""
    @State private var why = ""
    @State private var confirmDelete = false
    /// "list" or "project", for the copy.
    var noun: String { kind == "list" ? "list" : "project" }
    /// Only the goal fields that changed, so another client's edit is not overwritten.
    var goalChanges: [String: Any] {
        // A goal turned into a list stops being a goal.
        guard kind == "project" else { return project?.state != nil ? ["state": NSNull()] : [:] }
        var fields: [String: Any] = [:]
        func text(_ value: String) -> Any {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? NSNull() : trimmed
        }
        if goalState != (project?.state ?? "") { fields["state"] = goalState.isEmpty ? NSNull() : goalState }
        if !goalState.isEmpty {
            if outcome.trimmingCharacters(in: .whitespacesAndNewlines) != (project?.outcome ?? "") { fields["outcome"] = text(outcome) }
            if why.trimmingCharacters(in: .whitespacesAndNewlines) != (project?.why ?? "") { fields["why"] = text(why) }
        }
        return fields
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField(kind == "list" ? "List name" : "Project name", text: $name)
                Picker("Type", selection: $kind) {
                    Text("Project").tag("project")
                    Text("List").tag("list")
                }.pickerStyle(.segmented)
                Picker("Color", selection: $color) {
                    ForEach(["#2563eb", "#9eafa0", "#ceae7b", "#c98277", "#7babc1"], id: \.self) { value in
                        Label(value, systemImage: "circle.fill").foregroundStyle(Color(hex: value)).tag(value)
                    }
                }
                if kind == "project" {
                    Section("Goal") {
                        Picker("Goal", selection: $goalState) {
                            Text("Not a goal").tag("")
                            Text("Active").tag("active")
                            Text("Someday").tag("someday")
                            Text("Dropped").tag("dropped")
                        }
                        if !goalState.isEmpty {
                            TextField("Done when", text: $outcome, axis: .vertical)
                            TextField("Why", text: $why, axis: .vertical)
                        }
                    }
                }
                Section {
                    LabeledContent("Space") { SpacePicker(space: $space).frame(maxWidth: 240) }
                } footer: {
                    if let project, project.inSpace != space { Text("Its tasks move with it.") }
                }
                if let project { LinksSection(owner: "/api/v1/projects/\(project.id)") }
                if project != nil { Button("Delete \(noun)", role: .destructive) { confirmDelete = true } }
            }.formStyle(.grouped).navigationTitle(project == nil ? "Add \(noun)" : "Edit \(noun)")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save \(noun)") { Task { await store.perform {
                            var fields: [String: Any] = ["name": name, "color": color, "space": space.rawValue, "kind": kind]
                            fields.merge(goalChanges) { $1 }
                            let _: Project = try await store.api.request(project.map { "/api/v1/projects/\($0.id)" } ?? "/api/v1/projects", method: project == nil ? "POST" : "PATCH", body: API.body(fields))
                            try await store.refresh(); dismiss()
                        } } }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
                    }
                }
        }.frame(idealWidth: 450, idealHeight: 340)
            .tasksErrorAlert()
            .onAppear {
                name = project?.name ?? ""; color = project?.color ?? "#2563eb"; space = project?.inSpace ?? store.space
                kind = project.map { $0.isList ? "list" : "project" } ?? newKind
                goalState = project?.state ?? ""; outcome = project?.outcome ?? ""; why = project?.why ?? ""
            }
            .confirmationDialog(kind == "list" ? "Delete this list? Its items will move to Inbox." : "Delete this project? Its tasks will move to Inbox.", isPresented: $confirmDelete) {
                Button("Delete \(noun)", role: .destructive) { if let project { Task { await store.perform {
                    try await store.api.send("/api/v1/projects/\(project.id)", method: "DELETE")
                    try await store.refresh(); dismiss()
                } } } }
            }
    }
}
struct SettingsView: View {
    @ObservedObject private var notifications = Notifications.shared
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var tokenName = ""
    @State private var newToken = ""
    @State private var tokens: [PersonalToken] = []
    @State private var sessions: [DeviceSession] = []
    @State private var confirmation = ""
    @State private var preferences: NotificationPreferences?
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    static func clock(_ value: String) -> Date {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: parts.first ?? 8, minute: parts.last ?? 0, second: 0, of: Date()) ?? Date()
    }
    /// HH:mm on this device, as the server stores summary and check-in times.
    static func clockText(_ value: Date) -> String {
        value.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", timeZone: .current, calendar: .current))
    }
    /// Saves at once. The summary uses this device's time zone.
    func savePreferences(_ change: (inout NotificationPreferences) -> Void) {
        guard var next = preferences else { return }
        change(&next)
        next.summary_zone = TimeZone.current.identifier
        preferences = next
        Task { await store.perform {
            preferences = try await store.api.request("/api/v1/notifications/settings", method: "PUT", body: JSONEncoder().encode(next))
        } }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    Text(store.profile?.email ?? "")
                    HStack {
                        Text(store.server).font(.caption).foregroundStyle(Clean.textMuted)
                        Spacer()
                        // Borderless, so tapping the address does not count as tapping the button.
                        Button("Change server") { dismiss(); store.changeServer() }.buttonStyle(.borderless)
                    }
                    Button("Sign out") { Task { await store.perform { try await store.signOut(); dismiss() } } }
                    // Best effort on the server. Unregistering below makes APNs retire this device's token anyway.
                    Button("Remove local session") { Task { await store.perform { try? await notifications.disable(); try store.forgetSession(); dismiss() } } }
                }
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section("Reminders & notifications") {
                    Text("Set a due time and reminder on a task, then enable notifications on each device.").font(.caption)
                    Button("Enable notifications") { Task { await store.perform { try await notifications.enable() } } }
                    Button("Disable on this device") { Task { await store.perform { try await notifications.disable() } } }
                    if !notifications.status.isEmpty { Text(notifications.status).font(.caption) }
                }
                if let loaded = preferences {
                    Section {
                        Toggle("Daily check-in", isOn: Binding(get: { loaded.summary_time != nil }, set: { on in
                            savePreferences {
                                $0.summary_time = on ? "08:00" : nil
                                // An older check-in switch may have turned the check-in kind off.
                                if on, $0.followups != nil { $0.followups?["checkin", default: FollowUpPreference()].on = true }
                            }
                        })).tint(Clean.success).accessibilityIdentifier("dailyCheckin")
                        if let time = loaded.summary_time {
                            DatePicker("Check-in time", selection: Binding(get: { Self.clock(time) }, set: { value in
                                savePreferences { $0.summary_time = Self.clockText(value) }
                            }), displayedComponents: .hourAndMinute).accessibilityIdentifier("dailyCheckinTime")
                            if let kinds = loaded.followups { followUpPaused("checkin", kinds) }
                        }
                        // Only servers with follow-ups report them.
                        if let kinds = loaded.followups {
                            followUpToggle("start", "Start checks", kinds)
                            followUpToggle("stuck", "Stuck", kinds)
                            followUpToggle("almost", "Almost done", kinds)
                        }
                    } footer: {
                        Text("The check-in leads with each goal's next step and opens deep think. Start checks come at a next step's time, Stuck when a task is pushed back 3 times, Almost done when 2 steps are left.")
                    }
                    Section {
                        Picker("Overdue follow-up", selection: Binding(get: { loaded.overdue_minutes ?? 0 }, set: { value in
                            savePreferences { $0.overdue_minutes = value == 0 ? nil : value }
                        })) {
                            Text("Off").tag(0)
                            Text("30 minutes after").tag(30)
                            Text("1 hour after").tag(60)
                            Text("2 hours after").tag(120)
                            Text("4 hours after").tag(240)
                        }
                        Picker("Time Sensitive", selection: Binding(get: { loaded.time_sensitive_priority }, set: { value in
                            savePreferences { $0.time_sensitive_priority = value }
                        })) {
                            Text("Urgent").tag(1)
                            Text("Urgent and high").tag(2)
                            Text("Off").tag(0)
                        }
                    } footer: {
                        Text("Overdue follow-ups apply to tasks with a reminder. Time Sensitive reminders can break through Focus.")
                    }
                }
                Section("Signed-in devices") {
                    ForEach(sessions) { session in
                        HStack {
                            Text(session.current ? "This device" : session.kind == "web" ? "Browser" : "Apple app")
                            Spacer()
                            if !session.current {
                                Button("End session", role: .destructive) { Task { await store.perform {
                                    try await store.api.send("/api/v1/sessions/\(session.id)", method: "DELETE")
                                    try await loadSessions()
                                } } }
                            }
                        }
                    }
                }
                Section("API & MCP access") {
                    Text("Tokens expire after 90 days. Keep them private.").font(.caption)
                    if let reference = URL(string: store.server + "/docs"), ["https", "http"].contains(reference.scheme ?? "") {
                        Link("API reference", destination: reference)
                    }
                    TextField("Token name", text: $tokenName)
                    Button("Create token") { Task { await store.perform {
                        let result: CreatedToken = try await store.api.request("/api/v1/tokens", method: "POST", body: API.body(["name": tokenName]))
                        newToken = result.token; tokenName = ""
                        try await loadTokens()
                    } } }.disabled(tokenName.isEmpty || store.busy)
                    if !newToken.isEmpty {
                        Text("Copy now. This token is only shown once.").font(.caption)
                        Text(newToken).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        ShareLink("Copy or share token securely", item: newToken)
                    }
                    ForEach(tokens) { token in
                        HStack { Text(token.name); Spacer(); Button("Revoke", role: .destructive) { Task { await store.perform {
                            try await store.api.send("/api/v1/tokens/\(token.id)", method: "DELETE")
                            try await loadTokens()
                        } } } }
                    }
                }
                Section("Delete account") {
                    Text("Permanently remove all tasks, projects, credentials, and Apple authorization. Type DELETE to confirm.").font(.caption)
                    TextField("Confirmation", text: $confirmation)
                    Button("Delete my account", role: .destructive) { Task { await store.perform { try await store.deleteAccount(); dismiss() } } }.disabled(confirmation != "DELETE" || store.busy)
                }
            }.formStyle(.grouped).navigationTitle("Your workspace")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.frame(idealWidth: 530, idealHeight: 600)
            .tasksErrorAlert()
            .task {
                do {
                    preferences = try await store.api.request("/api/v1/notifications/settings")
                    try await loadTokens(); try await loadSessions()
                } catch { store.report(error) }
            }
    }
    /// A follow-up kind's switch, with its pause when it has one.
    @ViewBuilder func followUpToggle(_ kind: String, _ label: String, _ kinds: [String: FollowUpPreference]) -> some View {
        let on = kinds[kind]?.on ?? true
        Toggle(label, isOn: Binding(get: { on }, set: { value in
            savePreferences { $0.followups?[kind, default: FollowUpPreference()].on = value }
        })).tint(Clean.success).accessibilityIdentifier("followUp" + kind.capitalized)
        if on { followUpPaused(kind, kinds) }
    }
    /// Shown after 3 follow-ups of a kind go unanswered in a row. Resume turns that kind back on.
    @ViewBuilder func followUpPaused(_ kind: String, _ kinds: [String: FollowUpPreference]) -> some View {
        if kinds[kind]?.paused == true {
            HStack {
                Text("Paused after 3 unanswered").font(.caption).foregroundStyle(Clean.textMuted)
                Spacer()
                Button("Resume") {
                    savePreferences {
                        $0.followups?[kind, default: FollowUpPreference()].on = true
                        $0.followups?[kind]?.paused = false
                    }
                }.buttonStyle(.borderless).accessibilityIdentifier("followUpResume" + kind.capitalized)
            }
        }
    }
    func loadTokens() async throws { tokens = try await store.api.request("/api/v1/tokens") }
    func loadSessions() async throws { sessions = try await store.api.request("/api/v1/sessions") }
}
/// Asks the server's agent to work on the task, then shows what it changed. Hidden when the server has no agent.
struct AgentSection: View {
    @EnvironmentObject var store: Store
    let taskID: String
    /// Called when the agent finished changing the task.
    let changed: () -> Void
    /// Outside a form: a heading over the controls instead of a form section.
    var plain = false
    @State private var availability: AgentAvailability?
    @State private var run: AgentRun?
    @State private var instruction = ""
    var body: some View {
        if let availability, availability.available {
            if plain {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Flesh out").font(.subheadline.weight(.semibold)).foregroundStyle(Clean.text)
                    controls
                    if !availability.servers.isEmpty {
                        Text("Uses \(availability.servers.joined(separator: ", "))").font(.caption).foregroundStyle(Clean.textMuted)
                    }
                }
            } else {
                Section {
                    controls
                } header: {
                    Text("Flesh out")
                } footer: {
                    if !availability.servers.isEmpty { Text("Uses \(availability.servers.joined(separator: ", "))") }
                }
            }
        } else {
            EmptyView().task(id: taskID) { await load() }
        }
    }
    @ViewBuilder var controls: some View {
        TextField("Optional instruction", text: $instruction).disabled(run?.active == true)
        Button { start() } label: {
            Label(run?.active == true ? "Working..." : "Flesh out", systemImage: "sparkles")
        }.disabled(run?.active == true)
        if let run, !run.active {
            if let error = run.error { Text(error).foregroundStyle(Clean.danger) }
            if !run.summary.isEmpty { Text(run.summary) }
            if !run.actions.isEmpty {
                DisclosureGroup("\(run.actions.count) steps") {
                    ForEach(Array(run.actions.enumerated()), id: \.offset) { _, action in
                        Text("\(action.server): \(action.tool)").foregroundStyle(action.ok ? Clean.textMuted : Clean.danger)
                    }
                }
            }
        }
    }
    func load() async {
        guard let value: AgentAvailability = try? await store.api.request("/api/v1/agent"), value.available else { return }
        let runs: [AgentRun] = (try? await store.api.request("/api/v1/tasks/\(taskID)/agent-runs")) ?? []
        // Stuck runs show in their own section.
        run = runs.first { ($0.mode ?? "flesh_out") == "flesh_out" }
        availability = value
        if run?.active == true { await follow() }
    }
    func start() {
        let text = instruction.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                run = try await store.api.request("/api/v1/tasks/\(taskID)/agent-runs", method: "POST", body: API.body(["instruction": text]))
                instruction = ""
                await follow()
            } catch { store.report(error) }
        }
    }
    /// Polls until the run ends. Stops when the editor closes, because the view's tasks are cancelled.
    func follow() async {
        while let current = run, current.active, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard let next: AgentRun = try? await store.api.request("/api/v1/agent-runs/\(current.id)") else { continue }
            run = next
            if next.status == "done" { changed() }
        }
    }
}
/// Links save as soon as they are added or removed, separately from the task's other fields.
struct LinksSection: View {
    @EnvironmentObject var store: Store
    /// The owner's API path, such as /api/v1/tasks/<id>.
    let owner: String
    @State private var links: [ItemLink] = []
    @State private var target = ""
    @State private var title = ""
    var body: some View {
        Section("Links") {
            ForEach(links) { link in
                HStack {
                    if let address = link.url, let url = URL(string: address) {
                        Link(destination: url) { Label(link.title, systemImage: "link") }
                    } else {
                        Label(link.title, systemImage: "link").help(link.ref ?? "")
                    }
                    Spacer()
                    Button(role: .destructive) { remove(link) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Remove link \(link.title)")
                }
            }
            TextField("Note or web address", text: $target)
                .autocorrectionDisabled()
            TextField("Title", text: $title)
            Button { add() } label: { Label("Add link", systemImage: "plus") }
                .disabled(target.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
        }
        .task(id: owner) {
            do { links = try await store.api.request(owner + "/links") } catch { store.report(error) }
        }
    }
    func add() {
        let value = target.trimmingCharacters(in: .whitespaces)
        let name = title.trimmingCharacters(in: .whitespaces)
        Task { await store.perform {
            let link: ItemLink = try await store.api.request(owner + "/links", method: "POST", body: API.body([value.hasPrefix("pc://") ? "ref" : "url": value, "title": name]))
            links.removeAll { $0.id == link.id }
            links.append(link)
            target = ""; title = ""
        } }
    }
    func remove(_ link: ItemLink) {
        Task { await store.perform {
            try await store.api.send(owner + "/links/\(link.id)", method: "DELETE")
            links.removeAll { $0.id == link.id }
        } }
    }
}

/// A list's progress: a circle in the list's color, filled like a pie as its items are checked.
struct ListProgressIcon: View {
    let done: Int
    let total: Int
    let color: Color
    var size: CGFloat = 14
    var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }
    var body: some View {
        ZStack {
            Circle().strokeBorder(color, lineWidth: max(1.2, size / 10))
            PieWedge(fraction: fraction).fill(color).padding(size * 0.2)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("\(done) of \(total) done")
    }
}
/// The filled part of a pie, clockwise from twelve o'clock.
struct PieWedge: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard fraction > 0 else { return path }
        let radius = min(rect.width, rect.height) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if fraction >= 1 {
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            return path
        }
        path.move(to: center)
        path.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        path.closeSubpath()
        return path
    }
}
