import SwiftUI

/// Adding a task, as in Todoist and the web's quick add: a large name field, a description line,
/// chips for date, priority, reminder, labels and checklist, and the project in the footer.
/// Dates, times, priorities, #projects and @labels typed in the name are read by the server and
/// shown on the chips; a chip changed by hand wins over what the text said.
struct TaskComposerView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let initialProject: String?
    let initialDate: Date?
    /// A new task's heading in `initialProject`.
    var initialHeading: String? = nil

    struct Due: Equatable {
        var date: String?
        var time: String?
        var recurrence: String?
    }
    enum Field: Hashable { case notes, item(String) }

    @State private var title = ""
    @State private var notes = ""
    @State private var checklist: [ChecklistItem] = []
    @State private var timeZone = TimeZone.current.identifier
    @State private var alertStyle = "notification"
    @State private var headingID: String?

    // Values picked on a chip. nil means "as the text says, or the default".
    @State private var dueOverride: Due?
    @State private var priorityOverride: Int?
    @State private var projectOverride: String??
    @State private var reminderOverride: Int??
    @State private var addedLabels: [String] = []
    @State private var removedLabels: Set<String> = []

    // Reading the name for details.
    @State private var keepText = false
    @State private var parsed: ParsedTask?
    @State private var parsedInput = ""
    @State private var parseFailed = false

    @State private var showDate = false
    @State private var showLabels = false
    @State private var newLabel = ""
    @State private var saving = false
    @FocusState private var focus: Field?
    /// Changing this focuses the name, which is a platform text view outside FocusState.
    @State private var titleFocus = 0

    // MARK: What will be saved

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The latest reading, while every word it picked out is still in the name. Keeping the last
    /// reading while a new one is on its way stops the highlights and chips flickering as you type.
    var detected: ParsedTask? { tokens.isEmpty ? nil : parsed }
    /// Where the words the server picked out are in the name, and what each one set.
    var tokens: [NameToken] {
        guard !keepText, let parsed, !parsed.recognized.isEmpty else { return [] }
        let words = parsed.tokens?.map { ($0.text, NameToken.Kind(kind: $0.kind, word: $0.text)) }
            ?? parsed.recognized.map { ($0, NameToken.Kind($0)) }
        var found: [NameToken] = []
        for (word, kind) in words {
            var start = title.startIndex
            var match: Range<String.Index>?
            while let range = title.range(of: word, options: .caseInsensitive, range: start..<title.endIndex) {
                if !found.contains(where: { $0.range.overlaps(range) }) { match = range; break }
                start = range.upperBound
            }
            guard let match else { return [] }
            found.append(NameToken(range: match, kind: kind))
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
    /// The name without the words that set details, as the server saves it.
    var savedTitle: String {
        let spans = tokens
        guard !spans.isEmpty else { return trimmedTitle }
        // The server's title also drops the commas and full stop that went with the words.
        if let parsed, parsedInput == title, !parsed.title.isEmpty { return parsed.title }
        var text = "", at = title.startIndex
        for token in spans {
            text += title[at..<token.range.lowerBound] + " "
            at = token.range.upperBound
        }
        text += title[at...]
        let result = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        return result.isEmpty ? trimmedTitle : result
    }
    var due: Due {
        if let dueOverride { return dueOverride }
        if let detected, detected.due_date != nil || detected.due_time != nil || detected.recurrence != nil {
            return Due(date: detected.due_date ?? initialDate.map(DateOnly.string) ?? DateOnly.string(Date()), time: detected.due_time, recurrence: detected.recurrence)
        }
        return Due(date: initialDate.map(DateOnly.string))
    }
    var priority: Int { priorityOverride ?? detected?.priority ?? 4 }
    var projectID: String? {
        if let projectOverride { return projectOverride }
        return detected?.project_id ?? initialProject
    }
    var project: Project? { store.allProjects.first { $0.id == projectID } }
    var headings: [Heading] { project?.sortedHeadings ?? [] }
    var labels: [String] {
        let all = (detected?.labels ?? []) + addedLabels
        var seen = Set<String>()
        return all.filter { !removedLabels.contains($0) && seen.insert($0).inserted }
    }
    var reminder: Int? {
        guard due.date != nil, due.time != nil else { return nil }
        if let reminderOverride { return reminderOverride }
        return detected?.due_time != nil ? detected?.reminder_minutes : nil
    }
    var knownLabels: [String] { Array(Set(store.allTasks.flatMap(\.labels) + addedLabels)).sorted() }
    var waitingForReading: Bool { !keepText && !parseFailed && !trimmedTitle.isEmpty && parsedInput != title }
    var canSave: Bool {
        !trimmedTitle.isEmpty && !saving && !store.busy
    }

    func draft() -> TaskDraft {
        var result = TaskDraft()
        result.title = savedTitle.isEmpty ? trimmedTitle : savedTitle
        result.description = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        result.project_id = projectID
        result.heading_id = headings.contains { $0.id == headingID } ? headingID : nil
        result.due_date = due.date
        result.due_time = due.date == nil ? nil : due.time
        result.recurrence = due.date == nil ? nil : due.recurrence
        result.time_zone = timeZone
        result.reminder_minutes = reminder
        result.alert_style = alertStyle
        result.priority = priority
        result.labels = labels
        // Items added and left empty are dropped rather than blocking the save.
        result.checklist = checklist.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        result.space = store.space.rawValue
        return result
    }

    // MARK: Layout

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            content
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 14)
            Rectangle().fill(Clean.border).frame(height: 1)
            footer.padding(.horizontal, 14).padding(.vertical, 12)
        }
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .background(Clean.surface)
        .presentationBackground(Clean.surface)
        .modifier(lifecycle)
        #else
        VStack(spacing: 0) {
            ScrollView {
                content.padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer.padding(.horizontal, 14).padding(.vertical, 10)
                .overlay(alignment: .top) { Rectangle().fill(Clean.border).frame(height: 1) }
        }
        .background(Clean.surface)
        .presentationBackground(Clean.surface)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .modifier(lifecycle)
        #endif
    }

    /// Starts on the name, and reads the name for details a moment after typing stops.
    var lifecycle: some ViewModifier { ComposerLifecycle(start: start, read: { await read(title) }, key: title + "\u{0}" + timeZone) }

    var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Words that set a date, priority, label or project are tinted in the name, as in Todoist.
            NameField(text: $title, highlights: tokens.map { (NSRange($0.range, in: title), tint($0.kind)) },
                      focusRequest: titleFocus, onSubmit: submit, onCancel: { dismiss() })
            TextField("Description", text: $notes, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Self.bodyFont)
                .foregroundStyle(Clean.textSecondary)
                .lineLimit(1...6)
                .focused($focus, equals: .notes)
                .padding(.top, 6)
                .accessibilityLabel("Description")
            readingNote.padding(.top, 8)
            if !checklist.isEmpty { checklistItems.padding(.top, 12) }
            chips.padding(.top, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Token colors: dates in the date chip's color, priority in its flag's color, labels purple, projects blue, reminders orange.
    func tint(_ kind: NameToken.Kind) -> Color {
        switch kind {
        case .date: Self.dueTone(due.date) ?? Clean.green
        case .priority: Clean.priority(priority)
        case .label: Clean.purple
        case .project: Clean.blue
        case .reminder: Clean.orange
        }
    }

    /// A way to keep the detected words in the name, or read them again.
    @ViewBuilder var readingNote: some View {
        if detected != nil {
            Button("Keep text as typed") { keepText = true }
                .buttonStyle(.plain).font(Self.noteFont).foregroundStyle(Clean.textMuted)
                .accessibilityIdentifier("composerKeepText")
        } else if keepText && !trimmedTitle.isEmpty {
            Button("Read dates and details from the name") { keepText = false }
                .buttonStyle(.plain).font(Self.noteFont).foregroundStyle(Clean.textMuted)
        } else if parseFailed {
            Text("Dates could not be read from the name. It will be saved as typed.")
                .font(Self.noteFont).foregroundStyle(Clean.textMuted)
        }
    }

    var checklistItems: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach($checklist) { $item in
                HStack(spacing: 10) {
                    Button { item.completed.toggle() } label: {
                        Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.completed ? Clean.inverse : Clean.borderControl)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.completed ? "Uncheck \(item.title)" : "Check \(item.title)")
                    TextField("Item", text: $item.title)
                        .textFieldStyle(.plain)
                        .font(Self.bodyFont)
                        .strikethrough(item.completed)
                        .foregroundStyle(item.completed ? Clean.textMuted : Clean.text)
                        .focused($focus, equals: .item(item.id))
                        .onSubmit { addItem(after: item.id) }
                    Button { removeItem(item.id) } label: { Image(systemName: "xmark").font(.caption) }
                        .buttonStyle(.plain).foregroundStyle(Clean.textMuted)
                        .accessibilityLabel("Remove \(item.title)")
                }
                .padding(.vertical, 3)
            }
        }
    }

    var chips: some View {
        FlowLayout(spacing: 6) {
            Button { showDate = true } label: {
                ComposerChip(symbol: "calendar", text: due.date.map { Self.dueText(due, date: $0) } ?? "Date",
                             set: due.date != nil, tint: Self.dueTone(due.date), trailing: due.recurrence == nil ? nil : "repeat")
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showDate, arrowEdge: .bottom) {
                ComposerDueEditor(due: Binding(get: { due }, set: { dueOverride = $0 }), timeZone: $timeZone)
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityLabel("Date, \(due.date.map { Self.dueText(due, date: $0) } ?? "none")")

            Menu {
                Picker("Priority", selection: Binding(get: { priority }, set: { priorityOverride = $0 })) {
                    ForEach([(1, "Urgent"), (2, "High"), (3, "Medium"), (4, "Normal")], id: \.0) { value, name in
                        Label(name, systemImage: value == 4 ? "flag" : "flag.fill").tag(value)
                    }
                }.pickerStyle(.inline)
            } label: {
                ComposerChip(symbol: priority == 4 ? "flag" : "flag.fill", text: priority == 4 ? "Priority" : TaskDetailView.priorityName(priority),
                             set: priority < 4, symbolTint: priority < 4 ? Clean.priority(priority) : nil)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Priority, \(TaskDetailView.priorityName(priority))")

            if due.date != nil && due.time != nil {
                Menu {
                    Picker("Reminder", selection: Binding(get: { reminder ?? -1 }, set: { reminderOverride = .some($0 < 0 ? nil : $0) })) {
                        Text("None").tag(-1)
                        ForEach(TaskDetailView.reminderChoices, id: \.0) { minutes, name in Text(name).tag(minutes) }
                        if let minutes = reminder, !TaskDetailView.reminderChoices.contains(where: { $0.0 == minutes }) {
                            Text("\(minutes) minutes before").tag(minutes)
                        }
                    }.pickerStyle(.inline)
                    if reminder != nil {
                        Picker("Alert", selection: $alertStyle) {
                            Text("Notification").tag("notification")
                            Text("Alarm on iPhone").tag("alarm")
                        }.pickerStyle(.inline)
                    }
                } label: {
                    ComposerChip(symbol: alertStyle == "alarm" && reminder != nil ? "alarm" : "bell", text: reminderText, set: reminder != nil)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Reminder, \(reminderText)")
            }

            Button { showLabels = true } label: {
                ComposerChip(symbol: "tag", text: labels.isEmpty ? "Labels" : labels.joined(separator: ", "), set: !labels.isEmpty)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showLabels, arrowEdge: .bottom) { labelEditor.presentationCompactAdaptation(.popover) }
            .accessibilityLabel(labels.isEmpty ? "Labels" : "Labels, \(labels.joined(separator: ", "))")

            Button { addItem(after: nil) } label: {
                ComposerChip(symbol: "checklist", text: checklist.isEmpty ? "Checklist" : "Add item", set: false)
            }
            .buttonStyle(.plain)
            .disabled(checklist.count >= 100)
            .accessibilityLabel("Add checklist item")
        }
    }

    var reminderText: String {
        guard let reminder else { return "Reminder" }
        if reminder == 0 { return "At due time" }
        return TaskDetailView.reminderChoices.first { $0.0 == reminder }?.1 ?? "\(reminder) minutes before"
    }

    var labelEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("New label", text: $newLabel)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { addLabel(newLabel) }
                .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(knownLabels, id: \.self) { label in
                        Button { toggleLabel(label) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "tag").foregroundStyle(Clean.textMuted)
                                Text(label).foregroundStyle(Clean.text)
                                Spacer(minLength: 12)
                                if labels.contains(label) { Image(systemName: "checkmark").foregroundStyle(Clean.text) }
                            }
                            .padding(.vertical, 6).padding(.horizontal, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(Self.bodyFont)
        .padding(14)
        .frame(width: 260)
    }

    var footer: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Project", selection: Binding(get: { projectID ?? "" }, set: { projectOverride = .some($0.isEmpty ? nil : $0) })) {
                    Label("Inbox", systemImage: "tray").tag("")
                    ForEach(store.plainProjects) { project in ProjectMenuLabel(project: project).tag(project.id) }
                    if !store.lists.isEmpty {
                        Section("Lists") { ForEach(store.lists) { list in ProjectMenuLabel(project: list).tag(list.id) } }
                    }
                }.pickerStyle(.inline)
            } label: {
                ComposerFooterPill { ProjectName(project: project) }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Project, \(project?.name ?? "Inbox")")

            if !headings.isEmpty {
                let current = headings.first { $0.id == headingID }
                Menu {
                    Picker("Heading", selection: Binding(get: { headingID ?? "" }, set: { headingID = $0.isEmpty ? nil : $0 })) {
                        Text("No heading").tag("")
                        ForEach(headings) { heading in Text(heading.name).tag(heading.id) }
                    }.pickerStyle(.inline)
                } label: {
                    ComposerFooterPill {
                        Text(current?.name ?? "No heading").foregroundStyle(current == nil ? Clean.textMuted : Clean.text)
                    }
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Heading, \(current?.name ?? "none")")
            }
            Spacer(minLength: 8)
            #if os(macOS)
            Button("Cancel") { dismiss() }
                .buttonStyle(ComposerButtonStyle(primary: false))
                .keyboardShortcut(.cancelAction)
            Button("Add task") { submit() }
                .buttonStyle(ComposerButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .accessibilityIdentifier("composerSubmit")
            #else
            Button { submit() } label: {
                Image(systemName: "arrow.up").font(.body.weight(.bold))
                    .foregroundStyle(Clean.textInverse)
                    .frame(width: 36, height: 36)
                    .background(Clean.inverse, in: Circle())
                    .opacity(canSave ? 1 : 0.35)
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .accessibilityLabel("Add task")
            .accessibilityIdentifier("composerSubmit")
            #endif
        }
    }

    // MARK: Actions

    func addItem(after id: String?) {
        guard checklist.count < 100 else { return }
        let item = ChecklistItem()
        if let id, let index = checklist.firstIndex(where: { $0.id == id }) {
            checklist.insert(item, at: index + 1)
        } else {
            checklist.append(item)
        }
        focusSoon(.item(item.id))
    }
    /// Focuses a field once it exists: a field added in this update is not there yet.
    func focusSoon(_ field: Field) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            focus = field
        }
    }
    func removeItem(_ id: String) {
        checklist.removeAll { $0.id == id }
        focus = nil
        if checklist.isEmpty { titleFocus += 1 }
    }
    func addLabel(_ raw: String) {
        let label = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "@", with: "")
        newLabel = ""
        guard !label.isEmpty else { return }
        removedLabels.remove(label)
        if !labels.contains(label) { addedLabels.append(label) }
    }
    func toggleLabel(_ label: String) {
        if labels.contains(label) {
            removedLabels.insert(label)
            addedLabels.removeAll { $0 == label }
        } else {
            addLabel(label)
        }
    }

    func submit() {
        guard canSave else { return }
        saving = true
        Task {
            // Wait for the name to be read, so a date typed just before Return is not lost.
            if waitingForReading { await read(title) }
            await store.perform {
                try await store.save(draft(), id: nil)
                dismiss()
            }
            saving = false
        }
    }

    /// Asks the server what the name says. Sets parsed for exactly this text.
    func read(_ input: String) async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { parsed = nil; parsedInput = input; parseFailed = false; return }
        do {
            let value: ParsedTask = try await store.api.request("/api/v1/tasks/parse", method: "POST", body: API.body(["text": input, "time_zone": timeZone]))
            guard input == title else { return }
            parsed = value; parsedInput = input; parseFailed = false
        } catch {
            if !Task.isCancelled && input == title { parseFailed = true }
        }
    }

    func start() {
        headingID = initialProject == nil ? nil : initialHeading
        titleFocus += 1
    }

    // MARK: Formatting

    #if os(macOS)
    static let titleFont = Font.system(size: 18, weight: .semibold)
    static let bodyFont = Font.system(size: 13)
    static let noteFont = Font.system(size: 12)
    #else
    static let titleFont = Font.title3.weight(.semibold)
    static let bodyFont = Font.body
    static let noteFont = Font.footnote
    #endif

    static func dueText(_ due: Due, date: String) -> String {
        let today = DateOnly.string(Date())
        let offset = Calendar.current.dateComponents([.day], from: DateOnly.date(today), to: DateOnly.date(date)).day ?? 0
        var text: String
        switch offset {
        case 0: text = "Today"
        case 1: text = "Tomorrow"
        case -1: text = "Yesterday"
        case 2..<7: text = DateOnly.date(date).formatted(.dateTime.weekday(.wide))
        default:
            let value = DateOnly.date(date)
            let sameYear = Calendar.current.component(.year, from: value) == Calendar.current.component(.year, from: Date())
            text = sameYear ? value.formatted(.dateTime.month(.abbreviated).day()) : value.formatted(.dateTime.month(.abbreviated).day().year())
        }
        if let time = due.time { text += " " + DueEditor.clock(time).formatted(date: .omitted, time: .shortened) }
        return text
    }
    /// The list's date colors: overdue red, today green, tomorrow orange, this week purple; later dates stay plain.
    static func dueTone(_ date: String?) -> Color? {
        guard let date else { return nil }
        let today = DateOnly.string(Date())
        let color = DueText.color(date, today: today, completed: false)
        return color == Clean.textMuted ? nil : color
    }
}

private struct ComposerLifecycle: ViewModifier {
    let start: () -> Void
    let read: () async -> Void
    let key: String
    func body(content: Content) -> some View {
        content
            .tasksErrorAlert()
            .onAppear(perform: start)
            .task(id: key) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await read()
            }
    }
}

/// A word in the name that set a detail.
struct NameToken {
    enum Kind {
        case date, priority, label, project, reminder
        init(_ word: String) {
            let lower = word.lowercased()
            if lower.hasPrefix("@") { self = .label }
            else if lower.hasPrefix("#") { self = .project }
            else if lower.hasPrefix("!") || lower.hasPrefix("remind") { self = .reminder }
            else if lower.count == 2, lower.hasPrefix("p"), let level = Int(lower.dropFirst()), (1...4).contains(level) { self = .priority }
            else { self = .date }
        }
        init(kind: String, word: String) {
            switch kind {
            case "priority": self = .priority
            case "label": self = .label
            case "project": self = .project
            case "reminder": self = .reminder
            case "date", "time", "recurrence": self = .date
            default: self = Kind(word)
            }
        }
    }
    let range: Range<String.Index>
    let kind: Kind
}

/// A chip under the name, like the web's .qa-chip: outlined when empty, filled when set.
struct ComposerChip: View {
    let symbol: String
    let text: String
    let set: Bool
    var tint: Color? = nil
    var symbolTint: Color? = nil
    var trailing: String? = nil
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(symbolTint ?? tint ?? (set ? Clean.text : Clean.textMuted))
            Text(text).lineLimit(1).truncationMode(.tail)
            if let trailing { Image(systemName: trailing).imageScale(.small) }
        }
        .font(ComposerChip.font)
        .foregroundStyle(tint ?? (set ? Clean.text : Clean.textSecondary))
        .padding(.horizontal, 10)
        .frame(height: ComposerChip.height)
        .frame(maxWidth: 240)
        .background(set ? Clean.muted : Color.clear, in: Capsule())
        .overlay { if !set { Capsule().strokeBorder(Clean.border) } }
        .contentShape(Capsule())
    }
    #if os(macOS)
    static let font = Font.system(size: 12, weight: .medium)
    static let height: CGFloat = 26
    #else
    static let font = Font.subheadline.weight(.medium)
    static let height: CGFloat = 32
    #endif
}

/// The project and heading in the footer, like the web's .qa-project.
struct ComposerFooterPill<Label: View>: View {
    @ViewBuilder let label: Label
    var body: some View {
        HStack(spacing: 4) {
            label
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Clean.textMuted)
        }
        .font(ComposerChip.font)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: ComposerChip.height + 4)
        .background(Clean.subtle, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
    }
}

/// Cancel and Add task in the Mac footer: compact versions of the Clean buttons.
struct ComposerButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? Clean.textInverse : Clean.text)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(primary ? Clean.inverse : (configuration.isPressed ? Clean.muted : Clean.subtle), in: shape)
            .opacity(isEnabled ? (configuration.isPressed && primary ? 0.85 : 1) : 0.4)
            .contentShape(shape)
    }
}

/// The date popover: quick choices, a calendar, an optional time and repeat.
struct ComposerDueEditor: View {
    @Binding var due: TaskComposerView.Due
    @Binding var timeZone: String
    var timeZones: [String] {
        let known = TimeZone.knownTimeZoneIdentifiers
        return known.contains(timeZone) ? known : [timeZone] + known
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ForEach(TaskMenu.dateChoices, id: \.0) { date, name, symbol, _ in
                    quick(name, symbol: symbol, detail: DateOnly.date(date).formatted(.dateTime.weekday(.abbreviated))) {
                        due.date = date
                    }
                }
                if due.date != nil {
                    quick("No date", symbol: "circle.slash", detail: nil) { due = TaskComposerView.Due() }
                }
            }
            Rectangle().fill(Clean.border).frame(height: 1)
            DatePicker("Date", selection: Binding(get: { due.date.map(DateOnly.date) ?? Date() }, set: { due.date = DateOnly.string($0) }), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .focusEffectDisabled()
                .frame(maxWidth: .infinity)
            if due.date != nil {
                Rectangle().fill(Clean.border).frame(height: 1)
                Toggle("Time", isOn: Binding(get: { due.time != nil }, set: { due.time = $0 ? "09:00" : nil }))
                    .tint(Clean.inverse)
                if let time = due.time {
                    DatePicker("At", selection: Binding(get: { DueEditor.clock(time) }, set: { value in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: value)
                        due.time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
                    }), displayedComponents: .hourAndMinute)
                    if timeZone != TimeZone.current.identifier {
                        Picker("Time zone", selection: $timeZone) { ForEach(timeZones, id: \.self) { Text($0).tag($0) } }
                    }
                }
                Picker("Repeat", selection: Binding(get: { due.recurrence ?? "" }, set: { due.recurrence = $0.isEmpty ? nil : $0 })) {
                    Text("Does not repeat").tag("")
                    Text("Every day").tag("daily")
                    Text("Every week").tag("weekly")
                    Text("Every month").tag("monthly")
                }
            }
        }
        .font(TaskComposerView.bodyFont)
        .padding(14)
        .frame(width: 260)
    }
    func quick(_ name: String, symbol: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(Clean.textSecondary)
                Text(name).foregroundStyle(Clean.text)
                Spacer()
                if let detail { Text(detail).foregroundStyle(Clean.textMuted) }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
