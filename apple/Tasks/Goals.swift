import Accessibility
import SwiftUI

/// Deep think in the everyday app: a goal's next step in Today, its progress toward the final task,
/// and the line after completing a step. Always on: plain tasks and projects look as before. Copy and rules match the web app.

/// How far a goal is from its final task, over the project's tasks (planning steps included).
struct GoalProgress: Equatable {
    let done: Int
    let total: Int
    /// Open tasks other than the final one.
    let left: Int
    let finalTitle: String?
    /// "3 of 9 done" until half are done, then "2 left, then: Submit the return". `finalTitle` is set while the final task is open.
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
    /// This space's active goals, which put their next step in Today.
    var activeGoals: [Project] { projects.filter(\.isActiveGoal) }
    func goal(of task: TodoTask) -> Project? {
        guard let id = task.project_id else { return nil }
        return allProjects.first { $0.id == id && $0.isGoal }
    }
    func progress(ofGoal goal: Project) -> GoalProgress {
        let items = allTasks.filter { $0.project_id == goal.id && !$0.isSuperseded }
        let final = goal.final_task_id.flatMap { id in items.first { $0.id == id } }
        return GoalProgress(done: items.filter(\.completed).count, total: items.count,
                            left: items.filter { !$0.completed && $0.id != final?.id }.count,
                            finalTitle: final?.completed == false ? final?.title : nil)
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
        activeGoals.compactMap { goal in nextStep(of: goal).map { (goal, $0) } }
    }
    /// "Tax return: 4 of 9 done. Next: Gather the 1099s", read after the completion has been saved.
    func completionText(for taskID: String) -> String? {
        guard let task = allTasks.first(where: { $0.id == taskID }), let goal = goal(of: task) else { return nil }
        if task.id == goal.final_task_id { return "\(goal.name): done" }
        let progress = progress(ofGoal: goal)
        guard let next = nextStep(of: goal) else { return "\(goal.name): \(progress.done) of \(progress.total) done" }
        return "\(goal.name): \(progress.done) of \(progress.total) done. Next: \(next.title)"
    }
    /// Makes the task its goal's next step or final task, or clears that when it already is.
    func toggleGoalStep(_ task: TodoTask, field: String) async {
        guard let goal = goal(of: task) else { return }
        let current = field == "next_task_id" ? goal.next_task_id : goal.final_task_id
        await perform {
            let value: Any = current == task.id ? NSNull() : task.id
            let _: Project = try await self.api.request("/api/v1/projects/\(goal.id)", method: "PATCH", body: API.body([field: value]))
            try await self.refresh()
        }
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
}

/// Menu items for a task in a goal: Make next step and Make final task, checked when it already is.
struct GoalStepItems: View {
    @EnvironmentObject var store: Store
    let task: TodoTask
    var body: some View {
        if !task.completed, let goal = store.goal(of: task) {
            Toggle(isOn: Binding(get: { goal.next_task_id == task.id }, set: { _ in Task { await store.toggleGoalStep(task, field: "next_task_id") } })) {
                Label("Make next step", systemImage: "arrow.forward.circle")
            }
            Toggle(isOn: Binding(get: { goal.final_task_id == task.id }, set: { _ in Task { await store.toggleGoalStep(task, field: "final_task_id") } })) {
                Label("Make final task", systemImage: "flag.checkered")
            }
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

/// Under a goal's title: the pie, the distance to the final task, a pill for a goal set aside, then what done means and why.
struct GoalHeader: View {
    @EnvironmentObject var store: Store
    let goal: Project
    var body: some View {
        let progress = store.progress(ofGoal: goal)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ListProgressIcon(done: progress.done, total: progress.total, color: Color(hex: goal.color), size: 16)
                Text(progress.text).font(.subheadline.weight(.medium)).foregroundStyle(Clean.text)
                if let state = goal.state, state != "active" {
                    Text(state.capitalized).font(.caption.weight(.medium)).foregroundStyle(Clean.textSecondary)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Clean.muted, in: Capsule())
                }
            }
            if let outcome = goal.outcomeLine { Text("Done when \(outcome)").font(.caption).foregroundStyle(Clean.textMuted) }
            if let why = goal.whyLine { Text("Why \(why)").font(.caption).foregroundStyle(Clean.textMuted) }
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
