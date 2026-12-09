import SwiftUI
#if os(macOS)
import AppKit
#endif

// The pieces of the main window, laid out as Todoist lays out its own: a warm sidebar with Add task and counts,
// and a list with a large title, sections, colored checkboxes and dates, the project on the right and Add task inline.

/// A built-in view in the sidebar.
struct SmartView: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let color: Color
    static let inbox = SmartView(id: "inbox", name: "Inbox", symbol: "tray", color: Clean.blue)
    static let today = SmartView(id: "today", name: "Today", symbol: "calendar", color: Clean.green)
    static let upcoming = SmartView(id: "upcoming", name: "Upcoming", symbol: "calendar.day.timeline.left", color: Clean.purple)
    static let all = SmartView(id: "all", name: "All tasks", symbol: "square.stack", color: Clean.orange)
    static let completed = SmartView(id: "completed", name: "Completed", symbol: "checkmark.circle", color: Clean.textMuted)
    static let views = [inbox, today, upcoming, all, completed]
}

/// Today's icon: a small calendar page with today's date on it.
struct TodayIcon: View {
    var color: Color = Clean.green
    var size: CGFloat = 17
    var body: some View {
        let day = Calendar.current.component(.day, from: Date())
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).strokeBorder(color, lineWidth: 1.4)
            Rectangle().fill(color).frame(height: size * 0.2)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: size * 0.22, topTrailingRadius: size * 0.22, style: .continuous))
            Text("\(day)").font(.system(size: size * 0.5, weight: .bold, design: .rounded)).foregroundStyle(color)
                .monospacedDigit()
                .padding(.top, size * 0.24)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The icon of a sidebar entry.
struct SmartViewIcon: View {
    let view: SmartView
    var size: CGFloat = 17
    var body: some View {
        if view.id == "today" {
            TodayIcon(color: view.color, size: size)
        } else {
            Image(systemName: view.symbol).font(.system(size: size * 0.9, weight: .regular)).foregroundStyle(view.color)
        }
    }
}

/// The round checkbox of a task, tinted by priority as in Todoist. A check shows under the pointer and once done.
struct TaskCheck: View {
    let priority: Int
    let completed: Bool
    #if os(macOS)
    var size: CGFloat = 18
    #else
    var size: CGFloat = 22
    #endif
    @State private var hovering = false
    var body: some View {
        let color = Clean.priority(priority)
        let plain = priority >= 4
        ZStack {
            Circle().fill(completed ? color : (plain ? Color.clear : color.opacity(0.12)))
            Circle().strokeBorder(color, lineWidth: plain ? 1.2 : 1.6)
            if completed || hovering {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(completed ? Clean.page : color)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// How a due date reads in a row: Today, Tomorrow, a weekday this week, otherwise the date.
enum DueText {
    static func day(_ due: String, today: String) -> String {
        let date = DateOnly.date(due)
        let calendar = Calendar.current
        let start = DateOnly.date(today)
        let days = calendar.dateComponents([.day], from: start, to: date).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2...6: return date.formatted(.dateTime.weekday(.wide))
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: start)
            return sameYear ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
        }
    }
    /// Overdue red, today green, tomorrow orange, this week purple, later gray.
    static func color(_ due: String, today: String, completed: Bool) -> Color {
        if completed { return Clean.textMuted }
        if due < today { return Clean.danger }
        let days = Calendar.current.dateComponents([.day], from: DateOnly.date(today), to: DateOnly.date(due)).day ?? 0
        switch days {
        case 0: return Clean.green
        case 1: return Clean.orange
        case 2...6: return Clean.purple
        default: return Clean.textMuted
        }
    }
    /// The due time in this device's time zone, such as 7:00 AM.
    static func time(_ task: TodoTask) -> String? {
        guard let raw = task.due_time else { return nil }
        if let instant = task.dueInstant { return instant.formatted(date: .omitted, time: .shortened) }
        return raw
    }
    /// The day and time together, such as "Tomorrow 7:00 AM".
    static func label(_ task: TodoTask, today: String) -> String? {
        guard let due = task.due_date else { return nil }
        return [day(due, today: today), time(task)].compactMap { $0 }.joined(separator: " ")
    }
}

/// The large title of a list and the line under it, such as "9 tasks".
struct ListHeader: View {
    let title: String
    var detail: String? = nil
    var count: Int? = nil
    var progress: (done: Int, total: Int, color: Color)? = nil
    /// A chosen icon, shown by the title. A list with one shows its pie on the line under it instead.
    var icon: (symbol: String, color: Color)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let icon {
                    Image(systemName: icon.symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(icon.color)
                        .frame(width: 26, height: 26)
                } else if let progress {
                    ListProgressIcon(done: progress.done, total: progress.total, color: progress.color, size: 22)
                }
                Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(Clean.text)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
            }
            if count != nil || detail != nil {
                HStack(spacing: 6) {
                    if let count {
                        if icon != nil, let progress {
                            Label {
                                Text(count == 1 ? "1 task" : "\(count) tasks")
                            } icon: {
                                ListProgressIcon(done: progress.done, total: progress.total, color: progress.color, size: 12)
                            }
                        } else {
                            Label(count == 1 ? "1 task" : "\(count) tasks", systemImage: "checkmark.circle")
                        }
                    }
                    if count != nil && detail != nil { Text("·").accessibilityHidden(true) }
                    if let detail { Text(detail) }
                }
                .font(.system(size: 13))
                .foregroundStyle(Clean.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A day or group title in a list: bold name, a quieter detail, and a line beneath on a Mac.
struct ListSectionTitle: View {
    let title: String
    var detail: String? = nil
    var tone: Color = Clean.text
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(tone)
                if let detail {
                    Text("·").foregroundStyle(Clean.textMuted).accessibilityHidden(true)
                    Text(detail).font(.system(size: 13)).foregroundStyle(Clean.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 8)
            #if os(macOS)
            Rectangle().fill(Clean.rowDivider).frame(height: 1)
            #endif
        }
        #if os(macOS)
        .padding(.top, 20)
        #else
        .padding(.top, 6)
        #endif
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// "+ Add task" at the end of a list. The plus fills with the accent under the pointer, as in Todoist.
struct AddTaskInlineRow: View {
    var title = "Add task"
    /// The plus and the hover color: the accent for tasks, a quiet gray for headings.
    var tint: Color = Clean.accent
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(hovering ? tint : Color.clear)
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(hovering ? Clean.page : tint)
                }
                #if os(macOS)
                .frame(width: 18, height: 18)
                #else
                .frame(width: 22, height: 22)
                #endif
                Text(title).foregroundStyle(hovering ? tint : Clean.textMuted)
                Spacer(minLength: 0)
            }
            .font(.system(size: 14))
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityIdentifier("inline-add-task")
    }
}

/// Where a task lives, at the right of its row: "# Errands" in the project's color, or Inbox.
struct ProjectTag: View {
    let project: Project?
    var body: some View {
        HStack(spacing: 4) {
            Text(project?.name ?? "Inbox").lineLimit(1)
            if let project {
                ProjectMark(project: project, weight: .semibold, pie: false)
            } else {
                Image(systemName: "tray").foregroundStyle(Clean.blue)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Clean.textMuted)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("In \(project?.name ?? "Inbox")")
    }
}

#if os(macOS)
/// One entry in the Mac sidebar: icon, name and count, with a tinted fill when selected and a soft one under the pointer.
struct SidebarRow<Icon: View>: View {
    let title: String
    var count: Int = 0
    let selected: Bool
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon().frame(width: 20, height: 20)
                Text(title).lineLimit(1).truncationMode(.tail)
                    .fontWeight(selected ? .medium : .regular)
                    .foregroundStyle(selected ? Clean.accent : Clean.text)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(selected ? Clean.accent : Clean.textMuted)
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Clean.accentSoft : hovering ? Clean.hover : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(count > 0 ? "\(count)" : "")
    }
}

/// A group title in the Mac sidebar, such as My projects, with add and collapse buttons that show under the pointer.
struct SidebarSectionHeader: View {
    let title: String
    @Binding var expanded: Bool
    var add: (() -> Void)? = nil
    var addLabel = "Add"
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 2) {
            Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Clean.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if let add {
                SidebarIconButton(symbol: "plus", label: addLabel, action: add).opacity(hovering ? 1 : 0)
            }
            SidebarIconButton(symbol: "chevron.down", label: expanded ? "Collapse \(title)" : "Expand \(title)") {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            }
            .rotationEffect(.degrees(expanded ? 0 : -90))
            .opacity(hovering || !expanded ? 1 : 0)
        }
        .padding(.leading, 8)
        .frame(height: 30)
        .padding(.top, 16)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// A small square icon button for the sidebar and the list's top bar.
struct SidebarIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 26
    var tint: Color = Clean.textSecondary
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Clean.hover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The red Add task entry at the top of the Mac sidebar, with the voice button beside it.
struct SidebarAddTask: View {
    let add: () -> Void
    var voice: (() -> Void)? = nil
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 4) {
            Button(action: add) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Clean.accent)
                        Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Clean.page)
                    }
                    .frame(width: 20, height: 20)
                    Text("Add task").font(.system(size: 14, weight: .semibold)).foregroundStyle(Clean.accent)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Clean.hover : Color.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .keyboardShortcut("n", modifiers: .command)
            .help("Add task (⌘N)")
            .accessibilityIdentifier("sidebar-add-task")
            if let voice {
                SidebarIconButton(symbol: "waveform", label: "Add by voice", size: 30, tint: Clean.accent, action: voice)
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
    }
}

/// Lets the sidebar be dragged wider or narrower by its edge.
struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var start: Double?
    var body: some View {
        Rectangle().fill(Color.clear).frame(width: 8).contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let base = start ?? width
                    if start == nil { start = width }
                    width = min(380, max(210, base + drag.translation.width))
                }
                .onEnded { _ in start = nil })
            .accessibilityHidden(true)
    }
}

/// A Mac task row: a hairline beneath, a tint when selected, and schedule and menu buttons at the right under the pointer.
struct MacTaskRowChrome<Actions: View>: ViewModifier {
    let selected: Bool
    let showsActions: Bool
    @ViewBuilder let actions: () -> Actions
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Clean.accentSoft : Color.clear)
                    .padding(.horizontal, -8)
            }
            .overlay(alignment: .topTrailing) {
                if showsActions && hovering {
                    HStack(spacing: 0) { actions() }
                        .font(.system(size: 13, weight: .medium))
                        .padding(.top, 4)
                        .padding(.leading, 6)
                        .background(Clean.page)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Clean.rowDivider).frame(height: 1) }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.1), value: hovering)
    }
}

/// Launch arguments for screenshots of the main window: -open-list today, -sidebar hidden, -edit-project <id or name>,
/// -snapshot-dir <dir>, -snapshot-quit.
enum WindowSnapshot {
    static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    static var openList: String? { argument("-open-list") }
    /// -sidebar hidden starts with the sidebar closed, to check the top bar on its own.
    static var hidesSidebar: Bool { argument("-sidebar") == "hidden" }
    /// -edit-project opens the editor of a project or list, by id or name, or of a new one with "new" or "new-list".
    static var editProject: String? { argument("-edit-project") }
    /// Snapshots run here only when no deep think conversation is opened at launch, which takes its own.
    static var directory: String? { argument("-deep-think-open") == nil ? argument("-snapshot-dir") : nil }
    static var quits: Bool { ProcessInfo.processInfo.arguments.contains("-snapshot-quit") }
}
#endif
