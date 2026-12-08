import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Deep think: one conversation, opened from a project, a task, a stuck task or the daily check-in.
// The shared design is docs/deep-think-ui.md; copy and rules match the web app.

// MARK: - Models

/// A direct change the assistant made, which Undo reverts.
struct ConversationChange: Codable, Identifiable, Hashable {
    let id: String
    var summary: String
    var undone: Bool
}
struct ConversationScale: Codable, Hashable {
    var min: Int
    var max: Int
}
struct ConversationMessage: Codable, Identifiable, Hashable {
    let id: String
    /// "assistant" or "you".
    var role: String
    var text: String
    var created_at: String? = nil
    /// Up to four quick replies, on the latest assistant message only.
    var choices: [String]? = nil
    /// A confidence question answered on a 0 to 10 row.
    var scale: ConversationScale? = nil
    /// A drafted message to copy.
    var copy_text: String? = nil
    var changes: [ConversationChange]? = nil
    var isYou: Bool { role == "you" }
}
struct Conversation: Codable, Identifiable, Hashable {
    let id: String
    /// "plan", "unstick" or "checkin".
    var kind: String
    /// "thinking", "your_turn", "closed" or "failed".
    var status: String
    var error: String? = nil
    var title: String
    var space: String? = nil
    var project_id: String? = nil
    var task_id: String? = nil
    var updated_at: String? = nil
    /// The plan stage: done, why, obstacle, steps, first_step or review.
    var stage: String? = nil
    var draft_id: String? = nil
    var messages: [ConversationMessage]
    var thinking: Bool { status == "thinking" }
    var yourTurn: Bool { status == "your_turn" }
}
/// An open conversation, so entry points can read "Resume deep think".
struct ConversationSummary: Codable, Identifiable, Hashable {
    let id: String
    var kind: String
    var title: String
    var project_id: String? = nil
    var task_id: String? = nil
    var space: String? = nil
    var updated_at: String? = nil
}
/// One item of a plan draft: a step, the final task, or a later milestone.
struct PlanItem: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var description: String? = nil
    /// "step", "final" or "milestone".
    var kind: String
    var milestone: String? = nil
    var cue: String? = nil
    /// A guess, labeled as one.
    var effort_minutes: Int? = nil
    /// proposed, accepted, edited or rejected.
    var status: String? = nil
    /// Set once the item is in the list.
    var task_id: String? = nil
}
struct PlanDraft: Codable, Identifiable, Hashable {
    let id: String
    var kind: String? = nil
    var project_id: String? = nil
    var name: String? = nil
    var space: String? = nil
    var outcome: String? = nil
    var why: String? = nil
    var items: [PlanItem]
    var status: String? = nil
}
struct PlanApplied: Decodable {
    let draft: PlanDraft
    /// nil only for a split of an Inbox task.
    let project: Project?
    let next_task_id: String?
}

/// What an entry point opens. The server resumes the open conversation for the same kind and target.
struct DeepThinkTarget: Identifiable, Hashable {
    enum Kind: String { case plan, unstick, checkin }
    var kind: Kind
    var projectID: String? = nil
    var taskID: String? = nil
    var id: String { [kind.rawValue, projectID ?? "", taskID ?? ""].joined(separator: ":") }
    static func plan(_ project: Project) -> DeepThinkTarget { DeepThinkTarget(kind: .plan, projectID: project.id) }
    /// A plan that turns the task into a goal.
    static func plan(_ task: TodoTask) -> DeepThinkTarget { DeepThinkTarget(kind: .plan, taskID: task.id) }
    static func unstick(_ task: TodoTask) -> DeepThinkTarget { DeepThinkTarget(kind: .unstick, taskID: task.id) }
    static let checkin = DeepThinkTarget(kind: .checkin)
    var body: [String: Any] {
        var value: [String: Any] = ["kind": kind.rawValue]
        if let projectID { value["project_id"] = projectID }
        if let taskID { value["task_id"] = taskID }
        return value
    }
    func matches(_ open: ConversationSummary) -> Bool {
        guard open.kind == kind.rawValue else { return false }
        if kind == .checkin { return true }
        if let taskID { return open.task_id == taskID }
        return projectID != nil && open.project_id == projectID && open.task_id == nil
    }
}

extension Store {
    func openConversation(for target: DeepThinkTarget) -> ConversationSummary? { openConversations.first(where: target.matches) }
    /// "Resume deep think" when an open conversation exists for the same target.
    func deepThinkTitle(_ target: DeepThinkTarget) -> String {
        openConversation(for: target) == nil ? "Deep think" : "Resume deep think"
    }
    func reloadOpenConversations() async {
        if let open = await Store.openConversations(api) { openConversations = open }
    }
    /// nil when they could not be read this time, such as from a server without conversations.
    nonisolated static func openConversations(_ client: API) async -> [ConversationSummary]? {
        if DeepThinkStub.enabled { return await DeepThinkStub.shared.summaries() }
        return try? await client.request("/api/v1/conversations?open=true")
    }
}

// MARK: - Server

/// The conversation routes and the plan draft routes, or the stub UI tests and screenshots use.
@MainActor struct DeepThinkClient {
    let store: Store
    var api: API { store.api }
    func available() async throws -> Bool {
        if DeepThinkStub.enabled { return DeepThinkStub.available }
        let value: AgentAvailability = try await api.request("/api/v1/agent")
        return value.available
    }
    func open(_ target: DeepThinkTarget) async throws -> Conversation {
        if DeepThinkStub.enabled { return DeepThinkStub.shared.open(target, store: store) }
        return try await api.request("/api/v1/conversations", method: "POST", body: API.body(target.body))
    }
    func get(_ id: String) async throws -> Conversation {
        if DeepThinkStub.enabled { return try DeepThinkStub.shared.get(id) }
        return try await api.request("/api/v1/conversations/\(id)")
    }
    func send(_ id: String, text: String) async throws -> Conversation {
        if DeepThinkStub.enabled { return try DeepThinkStub.shared.send(id, text: text) }
        return try await api.request("/api/v1/conversations/\(id)/messages", method: "POST", body: API.body(["text": text]))
    }
    func undo(_ id: String, change: String) async throws -> Conversation {
        if DeepThinkStub.enabled { return try DeepThinkStub.shared.undo(id, change: change) }
        return try await api.request("/api/v1/conversations/\(id)/changes/\(change)/undo", method: "POST")
    }
    func close(_ id: String) async throws -> Conversation {
        if DeepThinkStub.enabled { return try DeepThinkStub.shared.close(id) }
        return try await api.request("/api/v1/conversations/\(id)/close", method: "POST")
    }
    func draft(_ id: String) async throws -> PlanDraft {
        if DeepThinkStub.enabled { return try DeepThinkStub.shared.draft(id) }
        return try await api.request("/api/v1/plans/\(id)")
    }
    func apply(_ id: String, decisions: [[String: Any]], next: String?) async throws -> PlanApplied {
        if DeepThinkStub.enabled { return try DeepThinkStub.shared.apply(id, decisions: decisions, store: store) }
        var body: [String: Any] = ["decisions": decisions]
        if let next { body["next_item_id"] = next }
        return try await api.request("/api/v1/plans/\(id)/apply", method: "POST", body: API.body(body))
    }
}

// MARK: - Session

/// One open conversation sheet: the conversation, its plan draft, and the edits made to the plan before adding it.
@MainActor final class DeepThinkSession: ObservableObject {
    let target: DeepThinkTarget
    @Published var conversation: Conversation?
    @Published var draft: PlanDraft?
    /// nil while checking; false when the server has no assistant.
    @Published var available: Bool?
    @Published var failure: String?
    @Published var applying = false
    /// The Plan segment's dot: the draft changed while the conversation was on screen.
    @Published var planChanged = false
    /// The line after adding a plan, like the completion line.
    @Published var toast: String?
    // Edits to the plan, by item id. Items start included. Kept per draft while the app runs, so closing and
    // reopening the sheet keeps them.
    @Published var excluded: Set<String> = [] { didSet { keepEdits() } }
    @Published var removed: Set<String> = [] { didSet { keepEdits() } }
    @Published var titles: [String: String] = [:] { didSet { keepEdits() } }
    struct Edits { var excluded: Set<String> = []; var removed: Set<String> = []; var titles: [String: String] = [:] }
    static var kept: [String: Edits] = [:]
    func keepEdits() {
        guard let id = draft?.id else { return }
        Self.kept[id] = Edits(excluded: excluded, removed: removed, titles: titles)
    }
    /// Set by the view while the plan is visible, so changes there need no dot.
    var planVisible = false
    /// False once the sheet closes, so polling started by a reply stops with it.
    var active = true
    private var draftStamp: Int?

    init(target: DeepThinkTarget) { self.target = target }

    func start(_ store: Store) async {
        let client = DeepThinkClient(store: store)
        do {
            available = try await client.available()
        } catch {
            failure = store.message(for: error)
            return
        }
        guard available == true else { return }
        do {
            var opened = try await client.open(target)
            if DeepThinkStub.enabled, opened.messages.count == 1 { opened = DeepThinkStub.shared.play(opened.id) }
            conversation = opened
            await loadDraft(client, initial: true)
            await store.reloadOpenConversations()
            await follow(client, store: store)
        } catch let error as APIError where error.status == 503 {
            // The server has no assistant: the same line as when /agent says so.
            available = false
        } catch {
            failure = store.message(for: error)
        }
    }
    func send(_ text: String, store: Store) async {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let current = conversation, current.yourTurn else { return }
        let client = DeepThinkClient(store: store)
        // Shows the message and the typing indicator at once; the server's copy replaces both.
        conversation?.messages.append(ConversationMessage(id: "pending-" + UUID().uuidString, role: "you", text: words))
        conversation?.status = "thinking"
        failure = nil
        do {
            await accept(try await client.send(current.id, text: words), client: client, store: store)
            await follow(client, store: store)
        } catch {
            if let error = error as? APIError, error.status == 503 { available = false; return }
            failure = store.message(for: error)
            conversation = (try? await client.get(current.id)) ?? current
        }
    }
    /// Polls about once a second while the assistant works. Gives up after half a minute of failed reads.
    func follow(_ client: DeepThinkClient, store: Store) async {
        var failures = 0
        while let current = conversation, current.thinking, active, !Task.isCancelled, failures < 30 {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            do {
                await accept(try await client.get(current.id), client: client, store: store)
                failures = 0
            } catch { failures += 1 }
        }
    }
    func accept(_ next: Conversation, client: DeepThinkClient, store: Store) async {
        let previous = conversation
        conversation = next
        if next.draft_id != previous?.draft_id || next.updated_at != previous?.updated_at { await loadDraft(client) }
        // A direct change moved tasks, so the lists behind the sheet follow.
        if Self.changeCount(next) != Self.changeCount(previous) || Self.undoneCount(next) != Self.undoneCount(previous) {
            await store.perform { try await store.refresh() }
        }
    }
    static func changeCount(_ value: Conversation?) -> Int { value?.messages.reduce(0) { $0 + ($1.changes?.count ?? 0) } ?? 0 }
    static func undoneCount(_ value: Conversation?) -> Int {
        value?.messages.reduce(0) { $0 + ($1.changes?.filter(\.undone).count ?? 0) } ?? 0
    }
    /// A draft that appears or changes after opening marks the Plan segment, unless the plan is on screen.
    func loadDraft(_ client: DeepThinkClient, initial: Bool = false) async {
        guard let id = conversation?.draft_id else { return }
        guard let next = try? await client.draft(id) else { return }
        let stamp = next.hashValue
        if !initial, stamp != draftStamp, !planVisible { planChanged = true }
        draftStamp = stamp
        let fresh = draft?.id != next.id
        draft = next
        guard fresh else { return }
        if let edits = Self.kept[next.id] {
            excluded = edits.excluded; removed = edits.removed; titles = edits.titles
        } else {
            excluded = []; removed = []; titles = [:]
            // A goal with an open final task refuses a second one, so the draft's final item starts unchecked.
            let project = next.project_id.flatMap { id in client.store.allProjects.first { $0.id == id } }
            let openFinal = project?.final_task_id.flatMap { id in client.store.allTasks.first { $0.id == id && !$0.completed } }
            if openFinal != nil, let final = next.items.first(where: { $0.kind == "final" && $0.task_id == nil }) { excluded.insert(final.id) }
        }
    }
    func undo(_ change: ConversationChange, store: Store) async {
        guard let id = conversation?.id else { return }
        let client = DeepThinkClient(store: store)
        do {
            await accept(try await client.undo(id, change: change.id), client: client, store: store)
        } catch { failure = store.message(for: error) }
    }

    // MARK: Plan

    /// Items not removed or turned down. Items already in the list stay, marked Added, so the column never empties.
    var items: [PlanItem] { draft?.items.filter { $0.status != "rejected" && !removed.contains($0.id) } ?? [] }
    var finalItem: PlanItem? { items.first { $0.kind == "final" } }
    /// The milestone the next apply writes from: steps without one first, then the earliest that still has steps
    /// waiting. Unchecked steps stay in place, so the section does not jump while you choose.
    var currentMilestone: String? {
        let waiting = items.filter { $0.kind == "step" && pending($0) }
        let order = [""] + waiting.compactMap(\.milestone)
        return order.first { name in waiting.contains { ($0.milestone ?? "") == name } }
    }
    /// Next steps: steps already added, and the waiting steps of the current milestone.
    var steps: [PlanItem] {
        items.filter { $0.kind == "step" && (!pending($0) || ($0.milestone ?? "") == currentMilestone) }
    }
    /// Later: milestones, then steps of later milestones.
    var later: [PlanItem] {
        let shown = Set(steps.map(\.id))
        return items.filter { $0.kind == "milestone" } + items.filter { $0.kind == "step" && !shown.contains($0.id) }
    }
    /// Not yet in the list.
    func pending(_ item: PlanItem) -> Bool { item.task_id == nil }
    func included(_ item: PlanItem) -> Bool { pending(item) && !excluded.contains(item.id) }
    func title(_ item: PlanItem) -> String { titles[item.id] ?? item.title }
    func edited(_ item: PlanItem) -> Bool {
        item.status == "edited" || titles[item.id].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) != item.title } == true
    }
    /// What adding writes now, as the server's apply does: the included steps of the earliest milestone that has any
    /// (steps without one belong to the first), at most 10, and the final task. Milestone items stay in the draft.
    var batch: [PlanItem] {
        var result = Array(steps.filter(included).prefix(10))
        if let final = finalItem, included(final) { result.append(final) }
        return result
    }
    /// The first step added now becomes the goal's next step.
    var nextItemID: String? { batch.first { $0.kind == "step" }?.id }
    var addCount: Int { batch.count }
    var addTitle: String { addCount == 1 ? "Add 1 task" : "Add \(addCount) tasks" }
    func toggle(_ item: PlanItem) {
        if excluded.contains(item.id) { excluded.remove(item.id) } else { excluded.insert(item.id) }
    }
    func remove(_ item: PlanItem) { removed.insert(item.id) }

    /// Writes the included items, makes the project a goal and marks the next step, then says so.
    func apply(store: Store) async {
        guard let draft, addCount > 0, !applying else { return }
        applying = true
        defer { applying = false }
        let client = DeepThinkClient(store: store)
        var decisions: [[String: Any]] = []
        for item in draft.items where item.task_id == nil {
            let typed = titles[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if removed.contains(item.id) || excluded.contains(item.id) {
                decisions.append(["item_id": item.id, "decision": "reject"])
            } else if !typed.isEmpty && typed != item.title {
                decisions.append(["item_id": item.id, "decision": "edit", "changes": ["title": typed]])
            } else {
                decisions.append(["item_id": item.id, "decision": "accept"])
            }
        }
        let batchSize = addCount
        do {
            let result = try await client.apply(draft.id, decisions: decisions, next: nextItemID)
            self.draft = result.draft
            draftStamp = result.draft.hashValue
            excluded = []; removed = []; titles = [:]
            Self.kept[draft.id] = nil
            await store.perform { try await store.refresh() }
            let next = result.next_task_id.flatMap { id in store.allTasks.first { $0.id == id } }
            let added = batchSize
            let nextLine = next.map { ". Next: \($0.title)" } ?? ""
            if target.kind == .plan, let project = result.project {
                toast = "\(project.name): goal set" + nextLine
            } else {
                toast = (added == 1 ? "Added 1 task" : "Added \(added) tasks") + nextLine
            }
            // The conversation stays open; the server adds a short closing message.
            if let id = conversation?.id, let latest = try? await client.get(id) {
                await accept(latest, client: client, store: store)
                await follow(client, store: store)
            }
        } catch {
            failure = store.message(for: error)
        }
    }
    /// "New goal in Personal" or "Adds to Taxes 2026".
    func destination(_ store: Store) -> String {
        if let id = draft?.project_id, let project = store.allProjects.first(where: { $0.id == id }) { return "Adds to \(project.name)" }
        let space = Space(rawValue: draft?.space ?? conversation?.space ?? "") ?? store.space
        return "New goal in \(space.name)"
    }
}

// MARK: - Sheet

extension View {
    /// The conversation: a full-screen sheet on iPhone, a sheet elsewhere.
    func deepThinkSheet(item: Binding<DeepThinkTarget?>) -> some View { modifier(DeepThinkPresenter(item: item)) }
}
private struct DeepThinkPresenter: ViewModifier {
    @Binding var item: DeepThinkTarget?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    func body(content: Content) -> some View {
        #if os(iOS)
        if sizeClass == .compact {
            content.fullScreenCover(item: $item) { DeepThinkView(target: $0) }
        } else {
            content.sheet(item: $item) { DeepThinkView(target: $0).presentationSizing(.page) }
        }
        #else
        content.sheet(item: $item) { DeepThinkView(target: $0) }
        #endif
    }
}

struct DeepThinkView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: DeepThinkSession
    @StateObject private var recorder = VoiceRecorder()
    @State private var text = ""
    @State private var pane = Pane.conversation
    @FocusState private var composing: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    enum Pane: Hashable { case conversation, plan }
    static let stages = [("done", "Done"), ("why", "Why"), ("obstacle", "Obstacle"), ("steps", "Steps"), ("first_step", "First step")]

    init(target: DeepThinkTarget) { _session = StateObject(wrappedValue: DeepThinkSession(target: target)) }

    var target: DeepThinkTarget { session.target }
    var conversation: Conversation? { session.conversation }
    /// Plan conversations always have the Plan; an unstick shows it once it proposes a split.
    var hasPlan: Bool {
        switch target.kind {
        case .plan: true
        case .unstick: conversation?.draft_id != nil
        case .checkin: false
        }
    }
    var twoColumns: Bool {
        #if os(iOS)
        sizeClass == .regular
        #else
        true
        #endif
    }
    var task: TodoTask? { (target.taskID ?? conversation?.task_id).flatMap { id in store.allTasks.first { $0.id == id } } }
    var project: Project? { (target.projectID ?? conversation?.project_id).flatMap { id in store.allProjects.first { $0.id == id } } }
    /// The target's name: the project, the task, or the check-in.
    var targetName: String {
        if let title = conversation?.title, !title.isEmpty { return title }
        switch target.kind {
        case .checkin: return "Check-in"
        case .unstick, .plan: return (target.taskID != nil ? task?.title : project?.name) ?? ""
        }
    }
    /// The check-in covers both spaces, so it has no space label.
    var space: Space? {
        guard target.kind != .checkin else { return nil }
        if let value = conversation?.space { return Space(rawValue: value) }
        return task?.inSpace ?? project?.inSpace
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if hasPlan && !twoColumns && session.available == true {
                PaneSwitch(pane: $pane, planCount: session.addCount, planChanged: session.planChanged)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            Rectangle().fill(Clean.border).frame(height: 1)
            content
        }
        .background(Clean.surface)
        #if os(macOS)
        .frame(minWidth: hasPlan ? 880 : 640, idealWidth: hasPlan ? 880 : 640, minHeight: 560, idealHeight: 620)
        #endif
        .overlay(alignment: .bottom) {
            if let line = session.toast {
                DeepThinkToast(text: line) { session.toast = nil }
                    .padding(.bottom, 76)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: session.toast)
        .task { await session.start(store) }
        .onChange(of: pane) { _, value in
            session.planVisible = value == .plan
            if value == .plan { session.planChanged = false }
        }
        .onAppear { session.planVisible = twoColumns }
        .onDisappear {
            session.active = false
            Task { await recorder.cancel() }
        }
        // Contain keeps each control's own identifier; without it the sheet's identifier replaces them all.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deep-think")
    }

    // MARK: Header

    var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: target.kind == .checkin ? "sun.horizon" : "target")
                .font(.title3).foregroundStyle(project.map { Color(hex: $0.color) } ?? Clean.textSecondary)
                .frame(width: 28, height: 28)
                .background(Clean.subtle, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(targetName.isEmpty ? "Deep think" : "Deep think: \(targetName)")
                        .font(.headline).foregroundStyle(Clean.text).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    if let space {
                        Label(space.name, systemImage: space.symbol)
                            .font(.caption.weight(.medium)).foregroundStyle(Clean.textMuted)
                            .labelStyle(.titleAndIcon).imageScale(.small)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Clean.subtle, in: Capsule())
                            .fixedSize()
                    }
                }
                if target.kind == .plan, session.available == true { stageLine }
            }
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Clean.textSecondary)
                    .frame(width: 28, height: 28).background(Clean.muted, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
    }
    /// Done, Why, Obstacle, Steps, First step: the current stage in normal text and the rest muted.
    var stageLine: some View {
        let current = conversation?.stage
        return HStack(spacing: 6) {
            ForEach(Array(Self.stages.enumerated()), id: \.offset) { index, stage in
                if index > 0 {
                    Image(systemName: "chevron.compact.right").font(.caption2).foregroundStyle(Clean.borderStrong)
                }
                Text(stage.1)
                    .font(.caption.weight(stage.0 == current ? .semibold : .regular))
                    .foregroundStyle(stage.0 == current ? Clean.text : Clean.textMuted)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.stages.first { $0.0 == current }.map { "Stage: \($0.1)" } ?? "Stages")
        .accessibilityIdentifier("deep-think-stage")
    }

    // MARK: Layout

    @ViewBuilder var content: some View {
        if session.available == false {
            VStack {
                Text("Deep think needs the assistant set up on the server.")
                    .font(.callout).foregroundStyle(Clean.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                Spacer()
            }
        } else if twoColumns && hasPlan {
            HStack(spacing: 0) {
                conversationColumn.frame(maxWidth: .infinity)
                Rectangle().fill(Clean.border).frame(width: 1)
                planColumn.frame(width: 340).background(Clean.subtle)
            }
        } else if hasPlan && pane == .plan {
            planColumn
        } else {
            conversationColumn
        }
    }

    // MARK: Conversation

    var conversationColumn: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if let conversation {
                            let latest = conversation.messages.lastIndex { !$0.isYou }
                            ForEach(Array(conversation.messages.enumerated()), id: \.element.id) { index, message in
                                MessageView(message: message,
                                            answering: index == latest && conversation.yourTurn && index == conversation.messages.count - 1,
                                            reply: reply, undo: undo)
                            }
                            if conversation.thinking { TypingIndicator() }
                            if conversation.status == "failed" {
                                Text(conversation.error ?? "The assistant could not answer. Try again.")
                                    .font(.callout).foregroundStyle(Clean.danger)
                            }
                        } else if session.failure == nil {
                            TypingIndicator()
                        }
                        if let failure = session.failure {
                            Text(failure).font(.callout).foregroundStyle(Clean.danger).accessibilityIdentifier("deep-think-error")
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 20).padding(.vertical, 18)
                    .frame(maxWidth: 680, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: conversation?.messages.count) { scrollToEnd(proxy) }
                .onChange(of: conversation?.thinking) { scrollToEnd(proxy) }
            }
            composer
        }
    }
    func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
    }
    var canSend: Bool {
        conversation?.yourTurn == true && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && recorder.phase == .idle
    }
    /// Text field, mic and send. The field stays usable while the assistant works; send waits for your turn.
    @ViewBuilder var composer: some View {
        if conversation?.status == "closed" {
            VStack(spacing: 0) {
                Rectangle().fill(Clean.border).frame(height: 1)
                Text("This conversation is closed.")
                    .font(.subheadline).foregroundStyle(Clean.textMuted)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
                    .accessibilityIdentifier("conversation-closed")
            }
        } else {
            openComposer
        }
    }
    var openComposer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Clean.border).frame(height: 1)
            HStack(alignment: .bottom, spacing: 6) {
                Group {
                    if recorder.phase != .idle {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform").foregroundStyle(Clean.danger).symbolEffect(.variableColor.iterative)
                            Text(recorder.transcript.isEmpty ? "Listening" : recorder.transcript)
                                .foregroundStyle(recorder.transcript.isEmpty ? Clean.textMuted : Clean.text).lineLimit(1...5)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("Reply", text: $text, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...6)
                            .focused($composing)
                            .onSubmit(send)
                            .accessibilityIdentifier("deep-think-input")
                    }
                }
                .font(.body)
                .padding(.vertical, 9).padding(.leading, 12)
                Button(action: toggleListening) {
                    Image(systemName: recorder.phase == .recording ? "stop.fill" : "mic")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(recorder.phase == .recording ? Clean.danger : Clean.textSecondary)
                        .frame(width: 34, height: 34).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(session.available != true || [.preparing, .finishing].contains(recorder.phase))
                .accessibilityLabel(recorder.phase == .recording ? "Stop dictation" : "Dictate")
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Clean.textInverse)
                        .frame(width: 34, height: 34)
                        .background(Clean.inverse, in: Circle())
                        .opacity(canSend ? 1 : 0.3)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
            }
            .padding(3)
            .background(Clean.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(composing ? Clean.borderControl : Clean.borderStrong))
            .frame(maxWidth: 680)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .disabled(session.available != true || conversation == nil || conversation?.status == "closed")
            if let message = recorder.error {
                Text(message).font(.caption).foregroundStyle(Clean.danger).padding(.horizontal, 20).padding(.bottom, 8)
            }
        }
        .background(Clean.surface)
    }
    func send() {
        guard canSend else { return }
        let words = text
        text = ""
        Task { await session.send(words, store: store) }
    }
    func reply(_ words: String) {
        guard conversation?.yourTurn == true else { return }
        Task { await session.send(words, store: store) }
    }
    func undo(_ change: ConversationChange) { Task { await session.undo(change, store: store) } }
    /// Dictation fills the field; nothing sends until you press send.
    func toggleListening() {
        if recorder.phase == .recording {
            Task {
                let heard = await recorder.stop()
                if !heard.isEmpty { text = text.isEmpty ? heard : text + " " + heard }
                composing = true
            }
        } else {
            Task { await recorder.start() }
        }
    }

    // MARK: Plan

    var planColumn: some View {
        VStack(spacing: 0) {
            if session.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet.indent").font(.title2).foregroundStyle(Clean.borderStrong)
                    Text("The plan appears here as you talk.")
                        .font(.callout).foregroundStyle(Clean.textMuted).multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("plan-empty")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if let final = session.finalItem {
                            PlanSection(title: "Done when") { PlanItemRow(session: session, item: final, isNext: false) }
                        }
                        if !session.steps.isEmpty {
                            PlanSection(title: "Next steps") {
                                ForEach(session.steps) { item in PlanItemRow(session: session, item: item, isNext: item.id == session.nextItemID) }
                            }
                        }
                        if !session.later.isEmpty {
                            PlanSection(title: "Later") {
                                ForEach(session.later) { item in PlanItemRow(session: session, item: item, isNext: false) }
                            }
                        }
                    }
                    .padding(18)
                }
                // Once everything is in the list, the column keeps the plan and drops the button.
                if session.items.contains(where: { $0.task_id == nil && $0.kind != "milestone" }) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(session.destination(store)).font(.caption).foregroundStyle(Clean.textMuted)
                            .accessibilityIdentifier("plan-destination")
                        Button { Task { await session.apply(store: store) } } label: {
                            HStack(spacing: 8) {
                                if session.applying { ProgressView().controlSize(.small).tint(Clean.textInverse) }
                                Text(session.addTitle)
                            }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CleanPrimaryButtonStyle())
                        .disabled(session.addCount == 0 || session.applying)
                        .accessibilityIdentifier("plan-add")
                    }
                    // The same inset as the plan above, so the button lines up with the cards.
                    .padding(.horizontal, 18).padding(.vertical, 16)
                    .background(Clean.surface)
                    .overlay(alignment: .top) { Rectangle().fill(Clean.border).frame(height: 1) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan-column")
    }
}

// MARK: - Pieces

/// Conversation and Plan (N) on iPhone, drawn like the space switch. A dot marks a plan that changed unseen.
private struct PaneSwitch: View {
    @Binding var pane: DeepThinkView.Pane
    let planCount: Int
    let planChanged: Bool
    @Namespace private var segment
    var body: some View {
        HStack(spacing: 2) {
            option(.conversation, "Conversation")
            option(.plan, planCount > 0 ? "Plan (\(planCount))" : "Plan")
        }
        .animation(.snappy(duration: 0.2), value: pane)
        .padding(2)
        .frame(minHeight: 34)
        .background(Clean.track, in: Capsule())
        .accessibilityRepresentation {
            Picker("View", selection: $pane) {
                Text("Conversation").tag(DeepThinkView.Pane.conversation)
                Text(planCount > 0 ? "Plan (\(planCount))" : "Plan").tag(DeepThinkView.Pane.plan)
            }.pickerStyle(.segmented)
        }
    }
    func option(_ value: DeepThinkView.Pane, _ title: String) -> some View {
        let selected = value == pane
        return Button { pane = value } label: {
            HStack(spacing: 6) {
                Text(title)
                if value == .plan && planChanged && !selected {
                    Circle().fill(Clean.accent).frame(width: 6, height: 6).accessibilityLabel("Changed")
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(selected ? Clean.text : Clean.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background {
                if selected {
                    Capsule().fill(Clean.raised).shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                        .matchedGeometryEffect(id: "selected", in: segment)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// One turn. Assistant text sits on the surface; yours sits in a quiet bubble on the right.
private struct MessageView: View {
    let message: ConversationMessage
    /// The latest assistant message while it is your turn: its quick replies or scale can be tapped.
    let answering: Bool
    let reply: (String) -> Void
    let undo: (ConversationChange) -> Void
    var body: some View {
        if message.isYou {
            HStack {
                Spacer(minLength: 56)
                Text(message.text)
                    .font(.body).foregroundStyle(Clean.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Clean.muted, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("You: \(message.text)")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body).foregroundStyle(Clean.text)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let copy = message.copy_text, !copy.isEmpty { CopyBlock(text: copy) }
                ForEach(message.changes ?? []) { change in ChangeLine(change: change, undo: { undo(change) }) }
                if answering {
                    if let scale = message.scale {
                        ScaleRow(scale: scale, reply: reply)
                    } else if let choices = message.choices, !choices.isEmpty {
                        FlowLayout(spacing: 8) {
                            ForEach(choices.prefix(4), id: \.self) { choice in
                                Button(choice) { reply(choice) }.buttonStyle(QuickReplyStyle())
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Quick replies")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A quick reply: a quiet capsule that sends its text when tapped.
private struct QuickReplyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Clean.text)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(configuration.isPressed ? Clean.muted : Clean.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Clean.borderStrong))
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Capsule())
    }
}

/// 0 to 10, in place of quick replies, for the confidence question.
private struct ScaleRow: View {
    let scale: ConversationScale
    let reply: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(scale.min...max(scale.min, scale.max), id: \.self) { value in
                    Button { reply("\(value)") } label: {
                        Text("\(value)").font(.subheadline.weight(.medium)).monospacedDigit()
                            .foregroundStyle(Clean.text)
                            .frame(maxWidth: 40, minHeight: 34)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ScaleButtonStyle())
                    .accessibilityLabel("\(value) of \(scale.max)")
                }
            }
            HStack {
                Text("Not at all")
                Spacer()
                Text("Certain")
            }
            .font(.caption2).foregroundStyle(Clean.textMuted)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: 480)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("confidence-scale")
    }
}
private struct ScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Clean.radiusSM, style: .continuous)
        configuration.label
            .background(configuration.isPressed ? Clean.muted : Clean.surface, in: shape)
            .overlay(shape.stroke(Clean.borderStrong))
            .contentShape(shape)
    }
}

/// A drafted message as a quoted block, with Copy.
private struct CopyBlock: View {
    let text: String
    @State private var copied = false
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(Clean.borderStrong).frame(width: 3)
            VStack(alignment: .leading, spacing: 10) {
                Text(text).font(.body).foregroundStyle(Clean.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: copy) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(copied ? Clean.success : Clean.text)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusSM, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Clean.radiusSM, style: .continuous).stroke(Clean.borderStrong))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("copy-draft")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Clean.subtle)
        .clipShape(RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
        .accessibilityElement(children: .contain)
    }
    func copy() {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// "Changed: moved Email the landlord to tomorrow", with Undo.
private struct ChangeLine: View {
    let change: ConversationChange
    let undo: () -> Void
    var summary: String {
        change.summary.lowercased().hasPrefix("changed") ? change.summary : "Changed: \(change.summary)"
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: change.undone ? "arrow.uturn.backward" : "checkmark")
                .font(.caption.weight(.semibold)).foregroundStyle(Clean.textMuted)
            Text(summary).strikethrough(change.undone).foregroundStyle(Clean.textSecondary)
            if change.undone {
                Text("Undone").foregroundStyle(Clean.textMuted)
            } else {
                Button("Undo", action: undo).buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Clean.accent)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("change-line")
    }
}

/// Three dots where the assistant's answer will appear.
private struct TypingIndicator: View {
    @State private var phase = 0
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { index in
                Circle().fill(Clean.textMuted).frame(width: 7, height: 7)
                    .opacity(phase == index ? 1 : 0.35)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Clean.subtle, in: Capsule())
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(320))
                withAnimation(.easeInOut(duration: 0.25)) { phase = (phase + 1) % 3 }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Thinking")
        .accessibilityIdentifier("typing-indicator")
    }
}

private struct PlanSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).tracking(0.6).foregroundStyle(Clean.textMuted)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// An item of the plan: include box, editable title, cue and effort guess, and remove.
private struct PlanItemRow: View {
    @ObservedObject var session: DeepThinkSession
    let item: PlanItem
    let isNext: Bool
    var included: Bool { session.included(item) }
    var titleBinding: Binding<String> {
        Binding(get: { session.title(item) }, set: { session.titles[item.id] = $0 })
    }
    var added: Bool { !session.pending(item) }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if added {
                Image(systemName: "checkmark.circle.fill").font(.body).foregroundStyle(Clean.textMuted)
                    .frame(width: 20, height: 22).accessibilityHidden(true)
            } else {
                Button { session.toggle(item) } label: {
                    Image(systemName: included ? "checkmark.square.fill" : "square")
                        .font(.body).foregroundStyle(included ? Clean.inverse : Clean.borderControl)
                        .frame(width: 20, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(included ? "Leave out \(session.title(item))" : "Include \(session.title(item))")
            }
            VStack(alignment: .leading, spacing: 5) {
                if isNext || added || session.edited(item) {
                    HStack(spacing: 6) {
                        if isNext { tag("Next", Clean.accent, Clean.accentSoft) }
                        if added { tag("Added", Clean.success, Clean.success.opacity(0.12)) }
                        if session.edited(item) && !added { tag("Edited", Clean.textSecondary, Clean.muted) }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if item.kind == "final" {
                        Image(systemName: "flag.checkered").font(.subheadline).foregroundStyle(Clean.textSecondary)
                    }
                    if added {
                        Text(item.title).font(.body).foregroundStyle(Clean.textSecondary)
                    } else {
                        TextField("Title", text: titleBinding, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(item.kind == "milestone" ? .subheadline : .body)
                            .foregroundStyle(included ? (item.kind == "milestone" ? Clean.textSecondary : Clean.text) : Clean.textMuted)
                            .strikethrough(!included)
                            .accessibilityLabel("Title")
                    }
                }
                if item.kind != "milestone", let cue = item.cue?.trimmingCharacters(in: .whitespacesAndNewlines), !cue.isEmpty {
                    Label(cue, systemImage: "arrow.turn.down.right")
                        .font(.caption).foregroundStyle(Clean.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if item.kind != "milestone", let minutes = item.effort_minutes {
                    Text("about \(Self.effort(minutes)) (guess)").font(.caption).foregroundStyle(Clean.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !added {
                Button { session.remove(item) } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Clean.textMuted)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(session.title(item))")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, item.kind == "milestone" ? 8 : 11)
        .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous).stroke(isNext && included ? Clean.borderStrong : Clean.border))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan-item")
    }
    func tag(_ text: String, _ color: Color, _ fill: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(fill, in: Capsule())
    }
    /// "20 min", "1 hr", "1 hr 30 min".
    static func effort(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }
}

/// The line after adding a plan, styled like the completion line. Leaves after 7 seconds.
private struct DeepThinkToast: View {
    let text: String
    let done: () -> Void
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Clean.textInverse).lineLimit(2)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Clean.inverse, in: RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .frame(maxWidth: 520)
            .padding(.horizontal, 16)
            .accessibilityIdentifier("plan-toast")
            .task(id: text) {
                AccessibilityNotification.Announcement(text).post()
                try? await Task.sleep(for: .seconds(7))
                done()
            }
    }
}

/// The chip on a task pushed back 3 or more times. Opens the unstick conversation.
struct StuckChip: View {
    let count: Int
    var body: some View {
        Label("Pushed \(count) times", systemImage: "arrow.uturn.right")
            .foregroundStyle(Clean.warning)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Clean.warning.opacity(0.1), in: Capsule())
    }
}

/// Task detail of a stuck task: how often it moved, and Talk it through.
struct StuckLine: View {
    let task: TodoTask
    let talk: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.right").foregroundStyle(Clean.warning).accessibilityHidden(true)
            Text("Stuck: pushed back \(task.push_count ?? 0) times").font(.subheadline).foregroundStyle(Clean.text)
            Spacer(minLength: 8)
            Button(action: talk) {
                Text("Talk it through").font(.subheadline.weight(.medium)).foregroundStyle(Clean.text)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous).stroke(Clean.borderStrong))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("talk-it-through")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Clean.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stuck-line")
    }
}

// MARK: - Stub

extension View {
    /// With the stub, -deep-think-open opens a conversation at launch, and on a Mac -snapshot-dir saves each window
    /// as a PNG a few seconds later, so screenshots need no clicking.
    func deepThinkStubLaunch(_ target: Binding<DeepThinkTarget?>) -> some View { modifier(DeepThinkStubLaunch(target: target)) }
}
private struct DeepThinkStubLaunch: ViewModifier {
    @EnvironmentObject var store: Store
    @Binding var target: DeepThinkTarget?
    @State private var done = false
    func body(content: Content) -> some View {
        if DeepThinkStub.enabled, DeepThinkStub.launchRequest != nil {
            content.task(id: store.allTasks.count) {
                guard !done, let request = DeepThinkStub.launchRequest, let next = DeepThinkStub.target(request, store: store) else { return }
                done = true
                try? await Task.sleep(for: .milliseconds(500))
                target = next
                #if os(macOS)
                if let directory = DeepThinkStub.argument("-snapshot-dir") {
                    try? await Task.sleep(for: .seconds(4))
                    DeepThinkStub.snapshot(to: directory)
                }
                #endif
            }
        } else {
            content
        }
    }
}

/// An in-memory stand-in for the conversation server, for UI tests and screenshots: launch with -deep-think-stub.
/// -deep-think-unavailable shows the state of a server without the assistant.
@MainActor final class DeepThinkStub {
    nonisolated static let enabled = ProcessInfo.processInfo.arguments.contains("-deep-think-stub")
    nonisolated static let available = !ProcessInfo.processInfo.arguments.contains("-deep-think-unavailable")
    static let shared = DeepThinkStub()
    private struct Entry {
        var conversation: Conversation
        var turn = 0
        var readyAt: Date?
        var pending: ((inout Entry) -> Void)?
        var taskTitle = ""
        var pushes = 0
        var outcome: String?
    }
    private var entries: [String: Entry] = [:]
    private var drafts: [String: PlanDraft] = [:]
    private var order: [String] = []
    static let delay: TimeInterval = 1.2
    static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    /// "project:<name>", "task:<title>", "unstick:<title>" or "checkin".
    static var launchRequest: String? { argument("-deep-think-open") }
    /// Replies sent as soon as the conversation opens, separated by |, such as "Filed|Want to|7|Not enough time".
    static var launchReplies: [String] { argument("-deep-think-replies")?.split(separator: "|").map(String.init) ?? [] }
    static func target(_ request: String, store: Store) -> DeepThinkTarget? {
        if request == "checkin" { return .checkin }
        let parts = request.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "project": return store.allProjects.first { $0.name == parts[1] }.map { .plan($0) }
        case "task": return store.allTasks.first { $0.title == parts[1] }.map { .plan($0) }
        case "unstick": return store.allTasks.first { $0.title == parts[1] }.map { .unstick($0) }
        default: return nil
        }
    }
    /// Plays the launch replies at once.
    func play(_ id: String) -> Conversation {
        for reply in Self.launchReplies {
            guard (try? send(id, text: reply)) != nil else { break }
            entries[id]?.readyAt = Date()
            _ = try? get(id)
        }
        return entries[id]!.conversation
    }
    #if os(macOS)
    /// Writes every visible window, sheets included, without the screen recording permission screencapture needs.
    static func snapshot(to directory: String) {
        for (index, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: image)
            let name = window.isSheet ? "sheet" : "window-\(index)"
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
    }
    #endif

    func summaries() -> [ConversationSummary] {
        order.compactMap { entries[$0]?.conversation }.filter { $0.status != "closed" }.map {
            ConversationSummary(id: $0.id, kind: $0.kind, title: $0.title, project_id: $0.project_id, task_id: $0.task_id, space: $0.space)
        }
    }
    func open(_ target: DeepThinkTarget, store: Store) -> Conversation {
        if let existing = order.first(where: { id in entries[id].map { target.matches(Self.summary($0.conversation)) } ?? false }),
           let entry = entries[existing] { return entry.conversation }
        let task = target.taskID.flatMap { id in store.allTasks.first { $0.id == id } }
        let project = target.projectID.flatMap { id in store.allProjects.first { $0.id == id } }
        let id = UUID().uuidString.lowercased()
        let title: String
        switch target.kind {
        case .checkin: title = "Check-in"
        case .unstick, .plan: title = task?.title ?? project?.name ?? "Goal"
        }
        var entry = Entry(conversation: Conversation(id: id, kind: target.kind.rawValue, status: "your_turn", title: title,
                                                     space: target.kind == .checkin ? nil : (task?.inSpace ?? project?.inSpace ?? store.space).rawValue,
                                                     project_id: project?.id ?? task?.project_id, task_id: task?.id,
                                                     updated_at: Self.now(), stage: target.kind == .plan ? "done" : nil, messages: []))
        entry.taskTitle = task?.title ?? ""
        entry.pushes = task?.push_count ?? 3
        switch target.kind {
        case .plan:
            entry.conversation.messages = [Self.assistant("What will be true when this is finished?",
                                                          choices: task == nil ? [] : ["\(task!.title) is done"])]
        case .unstick:
            entry.conversation.messages = [Self.assistant("This has moved \(entry.pushes) times. What's the hard part?",
                                                          choices: ["It's too big", "Not sure what to say", "It could take forever", "I just don't want to"])]
        case .checkin:
            let done = store.allTasks.filter { $0.completed }.count
            let lines = Space.allCases.compactMap { space -> String? in
                let next = store.allProjects.filter { $0.inSpace == space && $0.isActiveGoal }.compactMap { store.nextStep(of: $0)?.title }
                return next.isEmpty ? nil : "\(space.name): next, \(next.joined(separator: "; "))."
            }
            entry.conversation.messages = [Self.assistant((["\(done) done since the last check-in."] + lines + ["Anything to move or reprioritize?"]).joined(separator: " "),
                                                          choices: ["All good", "Move something", "Something's stuck"])]
        }
        entries[id] = entry
        order.append(id)
        return entry.conversation
    }
    static func summary(_ value: Conversation) -> ConversationSummary {
        ConversationSummary(id: value.id, kind: value.kind, title: value.title, project_id: value.kind == "plan" && value.task_id != nil ? nil : value.project_id,
                            task_id: value.task_id, space: value.space)
    }
    func get(_ id: String) throws -> Conversation {
        guard var entry = entries[id] else { throw APIError(message: "Resource not found", status: 404) }
        if let readyAt = entry.readyAt, readyAt <= Date(), let pending = entry.pending {
            pending(&entry)
            entry.pending = nil
            entry.readyAt = nil
            entry.conversation.status = "your_turn"
            entry.conversation.updated_at = Self.now()
            entries[id] = entry
        }
        return entry.conversation
    }
    func send(_ id: String, text: String) throws -> Conversation {
        guard var entry = entries[id] else { throw APIError(message: "Resource not found", status: 404) }
        guard entry.conversation.status == "your_turn" else { throw APIError(message: "Wait for the answer first.", status: 409) }
        entry.conversation.messages.append(ConversationMessage(id: UUID().uuidString, role: "you", text: text))
        entry.conversation.status = "thinking"
        entry.readyAt = Date().addingTimeInterval(Self.delay)
        entry.turn += 1
        entry.pending = respond(to: text, in: entry)
        entries[id] = entry
        return entry.conversation
    }
    func undo(_ id: String, change: String) throws -> Conversation {
        guard var entry = entries[id] else { throw APIError(message: "Resource not found", status: 404) }
        for index in entry.conversation.messages.indices {
            if let at = entry.conversation.messages[index].changes?.firstIndex(where: { $0.id == change }) {
                entry.conversation.messages[index].changes?[at].undone = true
            }
        }
        entries[id] = entry
        return entry.conversation
    }
    func close(_ id: String) throws -> Conversation {
        guard entries[id] != nil else { throw APIError(message: "Resource not found", status: 404) }
        entries[id]?.conversation.status = "closed"
        return entries[id]!.conversation
    }
    func draft(_ id: String) throws -> PlanDraft {
        guard let draft = drafts[id] else { throw APIError(message: "Resource not found", status: 404) }
        return draft
    }
    /// Marks the included items as added without touching the list, and names the goal.
    func apply(_ id: String, decisions: [[String: Any]], store: Store) throws -> PlanApplied {
        guard var draft = drafts[id] else { throw APIError(message: "Resource not found", status: 404) }
        for decision in decisions {
            guard let item = decision["item_id"] as? String, let index = draft.items.firstIndex(where: { $0.id == item }) else { continue }
            switch decision["decision"] as? String {
            case "reject": draft.items[index].status = "rejected"
            case "edit":
                draft.items[index].status = "edited"
                if let title = (decision["changes"] as? [String: Any])?["title"] as? String { draft.items[index].title = title }
                if draft.items[index].kind != "milestone" { draft.items[index].task_id = UUID().uuidString }
            default:
                draft.items[index].status = "accepted"
                if draft.items[index].kind != "milestone" { draft.items[index].task_id = UUID().uuidString }
            }
        }
        draft.status = "applied"
        drafts[id] = draft
        let existing = draft.project_id.flatMap { id in store.allProjects.first { $0.id == id } }
        let project = existing ?? Project(id: UUID().uuidString, name: draft.name ?? draft.outcome ?? "Goal", color: "#2563eb", space: draft.space, state: "active")
        if let conversation = entries.first(where: { $0.value.conversation.draft_id == id })?.key {
            entries[conversation]?.conversation.stage = "review"
            entries[conversation]?.conversation.messages.append(Self.assistant("The tasks are in \(project.name). Start with the first step when its moment comes."))
            entries[conversation]?.conversation.updated_at = Self.now()
        }
        return PlanApplied(draft: draft, project: project, next_task_id: nil)
    }

    // The scripted assistant.
    private func respond(to text: String, in entry: Entry) -> (inout Entry) -> Void {
        let conversation = entry.conversation
        switch conversation.kind {
        case "plan": return planTurn(entry.turn, text: text, title: conversation.title, space: conversation.space, project: conversation.task_id == nil ? conversation.project_id : nil)
        case "unstick": return unstickTurn(text, title: entry.taskTitle)
        default: return checkinTurn(text)
        }
    }
    private func planTurn(_ turn: Int, text: String, title: String, space: String?, project: String?) -> (inout Entry) -> Void {
        { entry in
            switch turn {
            case 1:
                entry.conversation.stage = "why"
                entry.outcome = text
                entry.conversation.messages.append(Self.assistant("Good. In one line, why does it matter? And is it something you want to do, or feel you should?",
                                                                  choices: ["Want to", "Feel I should"]))
            case 2:
                entry.conversation.stage = "why"
                entry.conversation.messages.append(ConversationMessage(id: UUID().uuidString, role: "assistant",
                    text: "How sure are you that you'll finish it, from 0 to 10?", scale: ConversationScale(min: 0, max: 10)))
            case 3:
                entry.conversation.stage = "obstacle"
                entry.conversation.messages.append(Self.assistant("What's most likely to get in the way?",
                                                                  choices: ["Finding the documents", "Not enough time", "It feels too big"]))
            case 4:
                entry.conversation.stage = "steps"
                let id = UUID().uuidString.lowercased()
                self.drafts[id] = PlanDraft(id: id, kind: "deep_think", project_id: project, name: title, space: space, outcome: entry.outcome, items: [
                    PlanItem(id: "final", title: "Submit the return", kind: "final"),
                    PlanItem(id: "s1", title: "List the missing documents", kind: "step", cue: "After lunch, I open the tax folder", effort_minutes: 20),
                    PlanItem(id: "s2", title: "Email the accountant for the 1099s", kind: "step", effort_minutes: 15),
                    PlanItem(id: "s3", title: "Download the bank statements", kind: "step", effort_minutes: 30),
                    PlanItem(id: "m1", title: "Fill in the forms", kind: "milestone"),
                    PlanItem(id: "m2", title: "Review with the accountant", kind: "milestone"),
                ])
                entry.conversation.draft_id = id
                entry.conversation.messages.append(Self.assistant("Here's a plan with only the next three steps spelled out. The first one is small on purpose: twenty minutes, and you can see when it's done. Does it look right?",
                                                                  choices: ["Looks right", "Make the first step smaller"]))
            case 5:
                entry.conversation.stage = "first_step"
                entry.conversation.messages.append(Self.assistant("When will you do the first step? Tie it to a moment you already have.",
                                                                  choices: ["After lunch", "Before dinner", "Tomorrow morning"]))
            default:
                entry.conversation.stage = "review"
                entry.conversation.messages.append(Self.assistant("The plan is ready. Add the tasks when it looks right."))
            }
        }
    }
    private func unstickTurn(_ text: String, title: String) -> (inout Entry) -> Void {
        { entry in
            switch text {
            case "Not sure what to say":
                entry.conversation.messages.append(ConversationMessage(id: UUID().uuidString, role: "assistant",
                    text: "Here's a short version you can send as it is.", choices: ["Set a cue", "That's enough"],
                    copy_text: "Hi, quick one: could we move our call to Thursday at 10? Thanks."))
            case "It could take forever":
                entry.conversation.messages.append(ConversationMessage(id: UUID().uuidString, role: "assistant",
                    text: "Done. It's now a 10-minute version before dinner, so it has an end.",
                    changes: [ConversationChange(id: UUID().uuidString, summary: "renamed \(title) to 10 minutes on \(title.lowercased())", undone: false)]))
            default:
                entry.conversation.messages.append(Self.assistant("What moment do you already have today that it could follow?",
                                                                  choices: ["After lunch", "Before dinner"]))
            }
        }
    }
    private func checkinTurn(_ text: String) -> (inout Entry) -> Void {
        { entry in
            if text == "All good" {
                entry.conversation.messages.append(Self.assistant("Noted. Nothing changed."))
            } else {
                entry.conversation.messages.append(ConversationMessage(id: UUID().uuidString, role: "assistant",
                    text: "Moved it.", changes: [ConversationChange(id: UUID().uuidString, summary: "moved Email the landlord to tomorrow", undone: false)]))
            }
        }
    }
    static func assistant(_ text: String, choices: [String] = []) -> ConversationMessage {
        ConversationMessage(id: UUID().uuidString, role: "assistant", text: text, created_at: now(), choices: choices)
    }
    static func now() -> String { Date().formatted(.iso8601) }
}
