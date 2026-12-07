import Accessibility
import SwiftUI

/// Deep think in the everyday app: a goal's next step in Today, its progress toward the final task,
/// the line after completing a step, and Stuck. Copy and rules match the web app.
struct PlanningSettings: Codable { var phase: Int }

/// How far a goal is from its final task, over the project's tasks (planning steps included).
struct GoalProgress: Equatable {
    let done: Int
    let total: Int
    /// Open tasks other than the final one.
    let left: Int
    let finalTitle: String?
    /// "3 of 9 done" until half are done, then "2 left, then: Submit the return".
    var text: String {
        if total > 0 && done == total { return "All done" }
        guard done * 2 >= total, total > 0 else { return "\(done) of \(total) done" }
        guard let finalTitle else { return "\(left) left" }
        return left == 0 ? "Last step: \(finalTitle)" : "\(left) left, then: \(finalTitle)"
    }
}

/// The line shown after completing a step of a goal, with Undo.
struct CompletionLine: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let taskID: String
}

extension Store {
    /// The deep think views show from phase 2 on, so each phase's effect can be seen on its own.
    var showsPlan: Bool { planningPhase >= 2 }
    /// This space's active goals.
    var goals: [Project] { projects.filter(\.isGoal) }
    func goal(of task: TodoTask) -> Project? {
        guard let id = task.project_id else { return nil }
        return allProjects.first { $0.id == id && $0.isGoal }
    }
    func progress(ofGoal goal: Project) -> GoalProgress {
        let items = allTasks.filter { $0.project_id == goal.id && !$0.isSuperseded }
        let final = goal.final_task_id.flatMap { id in items.first { $0.id == id } }
        return GoalProgress(done: items.filter(\.completed).count, total: items.count,
                            left: items.filter { !$0.completed && $0.id != final?.id }.count,
                            finalTitle: final?.title)
    }
    /// The goal's one startable step: the marked next step while it is open and not waiting, otherwise the first
    /// such task in project order, and the final task only when nothing else is left.
    func nextStep(of goal: Project) -> TodoTask? {
        let open = allTasks.filter { $0.project_id == goal.id && !$0.completed && !$0.isWaiting }
        if let id = goal.next_task_id, let marked = open.first(where: { $0.id == id }) { return marked }
        let ordered = Store.projectOrder(open, in: goal)
        return ordered.first { $0.id != goal.final_task_id } ?? ordered.first
    }
    /// Tasks without a heading first, then headings by position; inside each, due date, time, priority, then created.
    static func projectOrder(_ tasks: [TodoTask], in project: Project) -> [TodoTask] {
        let rank = Dictionary(project.sortedHeadings.sorted { $0.position < $1.position }.enumerated().map { ($1.id, $0 + 1) }) { first, _ in first }
        func key(_ task: TodoTask) -> (Int, String, String, Int, String) {
            (task.heading_id.flatMap { rank[$0] } ?? 0, task.due_date ?? "9999", task.due_time ?? "99:99", task.priority, task.created_at ?? "")
        }
        return tasks.sorted { key($0) < key($1) }
    }
    /// Each goal's next step, for Today, in goal order.
    var nextSteps: [(goal: Project, task: TodoTask)] {
        goals.compactMap { goal in nextStep(of: goal).map { (goal, $0) } }
    }
    /// "Tax return: 4 of 9 done. Next: Gather the 1099s", read after the completion has been saved.
    func completionText(for taskID: String) -> String? {
        guard let task = allTasks.first(where: { $0.id == taskID }), let goal = goal(of: task) else { return nil }
        if task.id == goal.final_task_id { return "\(goal.name): done" }
        let progress = progress(ofGoal: goal)
        guard let next = nextStep(of: goal) else { return "\(goal.name): \(progress.done) of \(progress.total) done" }
        return "\(goal.name): \(progress.done) of \(progress.total) done. Next: \(next.title)"
    }
    /// Reopens the task the last completion line named.
    func undoCompletion(_ line: CompletionLine) async {
        completionLine = nil
        guard let task = allTasks.first(where: { $0.id == line.taskID }), task.completed else { return }
        await perform {
            let _: TodoTask = try await self.api.request("/api/v1/tasks/\(task.id)", method: "PATCH", body: API.body(["version": task.version, "completed": false]))
            try await self.refresh()
        }
    }
    /// The planning phase: 0 on servers without one, nil when it could not be read this time.
    nonisolated static func planningPhase(_ client: API) async -> Int? {
        do {
            let settings: PlanningSettings = try await client.request("/api/v1/planning/settings")
            return settings.phase
        } catch let error as APIError where error.status == 404 {
            return 0
        } catch {
            return nil
        }
    }
}

/// The goal line in a next-step row: target, goal name, then the why.
struct GoalLine: View {
    let goal: Project
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "target").foregroundStyle(Color(hex: goal.color))
            Text(goal.whyLine.map { "\(goal.name) · \($0)" } ?? goal.name).lineLimit(1)
        }
        .font(.caption).foregroundStyle(Clean.textSecondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(goal.whyLine.map { "Goal \(goal.name), \($0)" } ?? "Goal \(goal.name)")
    }
}

/// Under a goal's title: the pie, the distance to the final task, and the why.
struct GoalHeader: View {
    @EnvironmentObject var store: Store
    let goal: Project
    var body: some View {
        let progress = store.progress(ofGoal: goal)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ListProgressIcon(done: progress.done, total: progress.total, color: Color(hex: goal.color), size: 16)
                Text(progress.text).font(.subheadline.weight(.medium)).foregroundStyle(Clean.text)
            }
            if let why = goal.whyLine { Text(why).font(.caption).foregroundStyle(Clean.textMuted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("goal-progress")
    }
}

/// The factual line after completing a step of a goal, with Undo. Leaves after 7 seconds.
struct CompletionLineBanner: View {
    @EnvironmentObject var store: Store
    let line: CompletionLine
    var body: some View {
        HStack(spacing: 12) {
            Text(line.text).font(.subheadline).foregroundStyle(Clean.textInverse).lineLimit(2)
            Spacer(minLength: 4)
            Button("Undo") { Task { await store.undoCompletion(line) } }
                .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Clean.textInverse)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Clean.inverse, in: RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .frame(maxWidth: 520)
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("completion-line")
        .task(id: line.id) {
            AccessibilityNotification.Announcement(line.text).post()
            try? await Task.sleep(for: .seconds(7))
            if store.completionLine?.id == line.id { store.completionLine = nil }
        }
    }
}

/// For an open task pushed back 3 or more times: split it, draft the message, or set a time limit.
/// Runs the server's agent, which proposes a change that nothing applies until it is accepted.
struct StuckSection: View {
    @EnvironmentObject var store: Store
    let task: TodoTask
    @State private var available = false
    @State private var run: AgentRun?
    @State private var starting = false
    static let modes = [("split", "Split it", "scissors"), ("draft", "Draft the message", "square.and.pencil"), ("time_limit", "Set a time limit", "timer")]
    var working: Bool { starting || run?.active == true }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stuck").font(.subheadline.weight(.semibold)).foregroundStyle(Clean.text)
            Text("Pushed back \(task.push_count ?? 0) times").font(.caption).foregroundStyle(Clean.textMuted)
            if available {
                FlowLayout(spacing: 8) {
                    ForEach(Self.modes, id: \.0) { mode, name, symbol in
                        Button { start(mode) } label: { Label(name, systemImage: symbol) }
                            .buttonStyle(.bordered).disabled(working)
                    }
                }
                if working { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                if let run, !run.active { result(run) }
            } else {
                Text("Needs the server's agent, which is not set up.").font(.caption).foregroundStyle(Clean.textMuted)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stuck-section")
        .task(id: task.id) { await load() }
    }
    @ViewBuilder func result(_ run: AgentRun) -> some View {
        if let error = run.error { Text(error).font(.callout).foregroundStyle(Clean.danger) }
        if !run.summary.isEmpty { Text(run.summary).font(.callout).foregroundStyle(Clean.textSecondary) }
        if let proposal = run.pendingProposal {
            VStack(alignment: .leading, spacing: 6) {
                if let hard = proposal.hard_part, !hard.isEmpty { Text("Hard part: \(hard)").font(.callout) }
                if let steps = proposal.steps, !steps.isEmpty {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        Text("\(index + 1). \(step.title)" + (step.effort_minutes.map { " (about \($0) min)" } ?? "")).font(.callout)
                    }
                }
                if let draft = proposal.draft, !draft.isEmpty {
                    Text(draft).font(.callout).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Clean.subtle, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                }
                if let minutes = proposal.minutes { Text("Time limit: \(minutes) minutes").font(.callout) }
                if let cue = proposal.cue, !cue.isEmpty { Label(cue, systemImage: "arrow.turn.down.right").font(.callout) }
                HStack(spacing: 8) {
                    Button("Accept") { decide(run, accept: true) }.buttonStyle(.borderedProminent)
                    Button("Discard") { decide(run, accept: false) }.buttonStyle(.bordered)
                }.disabled(starting)
            }
            .foregroundStyle(Clean.text)
        } else if run.proposal_status == "accepted" {
            Text("Applied.").font(.caption).foregroundStyle(Clean.textMuted)
        }
    }
    func load() async {
        guard let value: AgentAvailability = try? await store.api.request("/api/v1/agent") else { available = false; return }
        available = value.available
        guard value.available else { return }
        let runs: [AgentRun] = (try? await store.api.request("/api/v1/tasks/\(task.id)/agent-runs")) ?? []
        run = runs.first { run in Self.modes.contains { $0.0 == run.mode } }
        if run?.active == true { await follow() }
    }
    func start(_ mode: String) {
        starting = true
        Task {
            defer { starting = false }
            do {
                run = try await store.api.request("/api/v1/tasks/\(task.id)/agent-runs", method: "POST", body: API.body(["mode": mode, "instruction": ""]))
                starting = false
                await follow()
            } catch { store.report(error) }
        }
    }
    /// Polls until the run ends. Stops when the task closes, because the view's tasks are cancelled.
    func follow() async {
        while let current = run, current.active, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard let next: AgentRun = try? await store.api.request("/api/v1/agent-runs/\(current.id)") else { continue }
            run = next
        }
    }
    func decide(_ current: AgentRun, accept: Bool) {
        starting = true
        Task {
            defer { starting = false }
            do {
                if accept {
                    struct Accepted: Decodable { let run: AgentRun }
                    let result: Accepted = try await store.api.request("/api/v1/agent-runs/\(current.id)/accept", method: "POST", body: API.body([:]))
                    run = result.run
                    await store.perform { try await store.refresh() }
                } else {
                    run = try await store.api.request("/api/v1/agent-runs/\(current.id)/reject", method: "POST")
                }
            } catch { store.report(error) }
        }
    }
}
