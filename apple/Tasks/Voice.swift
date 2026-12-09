import AVFoundation
import Speech
import SwiftUI

/// What GET /api/v1/voice reports. The apps transcribe on device, so they only need parse.
struct VoiceConfig: Decodable { let parse: Bool }
struct VoiceChecklistItem: Codable, Hashable { var title: String; var completed = false }
/// A task read from speech by POST /api/v1/voice/parse. Nothing is saved until the person adds it.
struct VoiceDraft: Codable, Identifiable, Hashable {
    /// Chosen here, so a retried save returns the same task instead of a second one.
    var id = UUID().uuidString
    var included = true
    var title: String
    var description = ""
    var project_id: String?
    var space: String?
    var due_date: String?
    var due_time: String?
    var time_zone = TimeZone.current.identifier
    var reminder_minutes: Int?
    var recurrence: String?
    var priority = 4
    var labels: [String] = []
    var checklist: [VoiceChecklistItem] = []
    enum CodingKeys: String, CodingKey {
        case title, description, project_id, space, due_date, due_time, time_zone, reminder_minutes, recurrence, priority, labels, checklist
    }
    var task: TaskDraft {
        TaskDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines), description: description, project_id: project_id,
                  due_date: due_date, due_time: due_time, time_zone: time_zone, reminder_minutes: due_time == nil ? nil : reminder_minutes,
                  priority: priority, labels: labels, checklist: checklist.map { ChecklistItem(title: $0.title, completed: $0.completed) },
                  recurrence: due_date == nil ? nil : recurrence, space: space, id: id)
    }
}
struct VoiceParse: Decodable {
    var tasks: [VoiceDraft]
    var note = ""
}

/// Lets UI tests run without a microphone, a speech model or a model key on the server.
enum VoiceStub {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-voice-stub")
    static let transcript = "Call the dentist today and buy stamps"
    static func parse(_ text: String, space: Space) -> VoiceParse {
        let today = DateOnly.string(Date())
        return VoiceParse(tasks: [VoiceDraft(title: "Call the dentist", space: space.rawValue, due_date: today),
                                  VoiceDraft(title: "Buy stamps", space: space.rawValue, due_date: today)])
    }
}

extension Store {
    /// Whether this server can turn speech into tasks.
    func voiceAvailable() async -> Bool {
        if VoiceStub.enabled { return true }
        let config: VoiceConfig? = try? await api.request("/api/v1/voice")
        return config?.parse ?? false
    }
    func parseVoice(_ transcript: String) async throws -> VoiceParse {
        if VoiceStub.enabled { return VoiceStub.parse(transcript, space: space) }
        return try await api.request("/api/v1/voice/parse", method: "POST", body: API.body([
            "transcript": transcript, "time_zone": TimeZone.current.identifier, "space": space.rawValue]))
    }
    /// Creates the tasks in one request, then refreshes. Returns the ids that were not saved, with the first reason.
    func create(_ drafts: [TaskDraft]) async throws -> (failed: Set<String>, reason: String?) {
        struct Batch: Encodable { let tasks: [TaskDraft] }
        struct Result: Decodable { let index: Int; let ok: Bool; let error: String? }
        struct Outcome: Decodable { let results: [Result] }
        var client = api
        client.client = "voice"
        let outcome: Outcome = try await client.request("/api/v1/tasks/create", method: "POST", body: JSONEncoder().encode(Batch(tasks: drafts)))
        try await refresh()
        let failures = outcome.results.filter { !$0.ok && drafts.indices.contains($0.index) }
        return (Set(failures.compactMap { drafts[$0.index].id }), failures.first?.error)
    }
}

/// Records from the microphone and transcribes on device with SpeechAnalyzer, showing text as it is heard.
@MainActor final class VoiceRecorder: ObservableObject {
    enum Phase: Equatable { case idle, preparing, downloading(Double), recording, finishing }
    @Published var phase = Phase.idle
    /// Text the transcriber has settled on.
    @Published var settled = ""
    /// The latest guess for what is being said now. It may still change.
    @Published var pending = ""
    @Published var error: String?
    var transcript: String { (settled + pending).trimmingCharacters(in: .whitespacesAndNewlines) }

    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var reading: Task<Void, Never>?
    /// Bumped by every teardown, so a start() that resumes after a cancel knows to stop.
    private var generation = 0
    #if os(iOS)
    /// The audio session's setup before recording, put back when recording ends.
    private var savedSession: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    #endif

    static var settingsName: String {
        #if os(macOS)
        "System Settings"
        #else
        "Settings"
        #endif
    }

    func start() async {
        guard phase == .idle else { return }
        error = nil
        settled = ""
        pending = ""
        if VoiceStub.enabled { settled = VoiceStub.transcript; phase = .recording; return }
        phase = .preparing
        let current = generation
        /// Throws once cancel() or a dismissed view has ended this attempt. Whatever was already
        /// stored on self has been torn down by then, so the attempt only has to stop.
        func checkCurrent() throws {
            if current != generation || Task.isCancelled { throw CancellationError() }
        }
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw APIError(message: "Microphone access is off. Turn it on in \(Self.settingsName) to add tasks by voice.")
            }
            try checkCurrent()
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
                throw APIError(message: "On-device speech recognition does not support your language.")
            }
            try checkCurrent()
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try checkCurrent()
                phase = .downloading(0)
                let watch = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.phase = .downloading(request.progress.fractionCompleted)
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
                defer { watch.cancel() }
                try await request.downloadAndInstall()
                try checkCurrent()
                phase = .preparing
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw APIError(message: "Speech recognition is not available on this device.")
            }
            try checkCurrent()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer
            try await analyzer.prepareToAnalyze(in: format)
            try checkCurrent()
            reading = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        guard let self else { return }
                        if result.isFinal { self.settled += text; self.pending = "" } else { self.pending = text }
                    }
                } catch {
                    self?.error = "Transcription stopped: \(error.localizedDescription)"
                }
            }
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            savedSession = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.record, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            #endif
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let natural = node.outputFormat(forBus: 0)
            guard natural.sampleRate > 0, let converter = AVAudioConverter(from: natural, to: format) else {
                throw APIError(message: "No microphone is available.")
            }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            self.input = continuation
            node.installTap(onBus: 0, bufferSize: 4096, format: natural, block: Self.tap(converter: converter, format: format, into: continuation))
            self.engine = engine
            engine.prepare()
            try engine.start()
            try await analyzer.start(inputSequence: stream)
            try checkCurrent()
            phase = .recording
        } catch {
            // A cancelled attempt was already torn down, and a newer one may be running.
            guard current == generation else { return }
            await teardown(finish: false)
            if !(error is CancellationError) {
                self.error = (error as? APIError)?.message ?? "Could not start recording. \(error.localizedDescription)"
            }
        }
    }
    /// Stops listening and waits for the last words to be transcribed.
    func stop() async -> String {
        guard phase == .recording else { return transcript }
        phase = .finishing
        await teardown(finish: true)
        return transcript
    }
    func cancel() async { await teardown(finish: false) }

    private func teardown(finish: Bool) async {
        generation += 1
        let mine = generation
        // Take everything first, so a second teardown running at the same time finds nothing to undo.
        let engine = engine, analyzer = analyzer, input = input, reading = reading
        self.engine = nil
        self.analyzer = nil
        self.input = nil
        self.reading = nil
        #if os(iOS)
        let saved = savedSession
        savedSession = nil
        #endif
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        input?.finish()
        if let analyzer {
            if finish { try? await analyzer.finalizeAndFinishThroughEndOfInput() } else { await analyzer.cancelAndFinishNow() }
        }
        if finish { await reading?.value } else { reading?.cancel() }
        #if os(iOS)
        if let saved {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(saved.category, mode: saved.mode, options: saved.options)
        }
        #endif
        // A later cancel or start owns the state now.
        guard mine == generation else { return }
        if finish { settled = transcript; pending = "" }
        phase = .idle
    }

    /// Runs on the audio thread, so it must not touch the main actor.
    nonisolated private static func tap(converter: AVAudioConverter, format: AVAudioFormat,
                                        into continuation: AsyncStream<AnalyzerInput>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var supplied = false
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return buffer
            }
            guard status != .error, output.frameLength > 0 else { return }
            continuation.yield(AnalyzerInput(buffer: output))
        }
    }
}

/// Speak, then review the tasks read from what was said before adding them.
struct VoiceTaskView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = VoiceRecorder()
    @State private var transcript = ""
    @State private var drafts: [VoiceDraft] = []
    @State private var note = ""
    /// Shown once speech has been read, even if nothing was found.
    @State private var reviewing = false
    @State private var parsing = false
    @State private var saving = false
    @State private var error: String?

    var chosen: [VoiceDraft] { drafts.filter { $0.included && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    var addTitle: String { chosen.count == 1 ? "Add 1 task" : "Add \(chosen.count) tasks" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if reviewing { review } else { listening }
                    if let message = error ?? recorder.error {
                        Text(message).font(.callout).foregroundStyle(Clean.danger).accessibilityIdentifier("Voice error")
                    }
                }
                .padding(20)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Clean.canvas)
            .navigationTitle(reviewing ? "Review tasks" : "Add by voice")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { Task { await recorder.cancel(); dismiss() } }
                }
                if reviewing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(addTitle) { save() }.disabled(chosen.isEmpty || saving || parsing)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
        .interactiveDismissDisabled(recorder.phase == .recording || !drafts.isEmpty)
        .task { await recorder.start() }
        .onDisappear { Task { await recorder.cancel() } }
    }

    // MARK: Listening

    @ViewBuilder var listening: some View {
        HStack(spacing: 8) {
            switch recorder.phase {
            case .recording:
                Image(systemName: "waveform").foregroundStyle(Clean.danger).symbolEffect(.variableColor.iterative)
                Text("Listening").foregroundStyle(Clean.textSecondary)
            case .downloading(let fraction):
                ProgressView(value: fraction).frame(maxWidth: 120)
                Text("Downloading speech model").foregroundStyle(Clean.textSecondary)
            case .preparing:
                ProgressView().controlSize(.small)
                Text("Starting").foregroundStyle(Clean.textSecondary)
            case .finishing:
                ProgressView().controlSize(.small)
                Text("Finishing").foregroundStyle(Clean.textSecondary)
            case .idle:
                if parsing {
                    ProgressView().controlSize(.small)
                    Text("Reading tasks").foregroundStyle(Clean.textSecondary)
                }
            }
        }.font(.subheadline)
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if recorder.settled.isEmpty && recorder.pending.isEmpty {
                        Text("Say one task or several. Include dates, times and projects if you like.")
                            .foregroundStyle(Clean.textMuted)
                    } else {
                        Text("\(Text(recorder.settled).foregroundStyle(Clean.text))\(Text(recorder.pending).foregroundStyle(Clean.textMuted))")
                            .accessibilityIdentifier("Live transcript")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                Color.clear.frame(height: 1).id("end")
            }
            .frame(minHeight: 180, maxHeight: 360)
            .onChange(of: recorder.settled + recorder.pending) { proxy.scrollTo("end", anchor: .bottom) }
        }
        .padding(14)
        .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous).stroke(Clean.border))
        HStack {
            if recorder.phase == .recording {
                Button { finishListening() } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(CleanPrimaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
            } else if recorder.phase == .idle && !parsing {
                Button { Task { await recorder.start() } } label: { Label("Try again", systemImage: "mic") }
                    .buttonStyle(CleanSecondaryButtonStyle())
            }
        }
    }

    func finishListening() {
        Task {
            let text = await recorder.stop()
            transcript = text
            guard !text.isEmpty else { error = "Nothing was heard. Try again."; return }
            await read()
        }
    }

    /// Sends the transcript to the server and shows what it found. Replaces any earlier drafts.
    func read() async {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        parsing = true
        error = nil
        defer { parsing = false }
        do {
            let result = try await store.parseVoice(text)
            drafts = result.tasks
            note = result.note
            reviewing = true
        } catch {
            self.error = store.message(for: error)
            // Leaves the transcript in view so it can be edited and read again.
            reviewing = true
        }
    }

    // MARK: Review

    @ViewBuilder var review: some View {
        if drafts.isEmpty && !parsing {
            Text(note.isEmpty ? "No tasks found." : note).foregroundStyle(Clean.textSecondary)
        } else {
            if !note.isEmpty { Text(note).font(.callout).foregroundStyle(Clean.textSecondary) }
            VStack(spacing: 0) {
                ForEach($drafts) { $draft in
                    DraftRow(draft: $draft, projects: store.allProjects)
                    if draft.id != drafts.last?.id { Rectangle().fill(Clean.border).frame(height: 1).padding(.leading, 44) }
                }
            }
            .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous).stroke(Clean.border))
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Transcript").font(.subheadline.weight(.medium)).foregroundStyle(Clean.textSecondary)
            TextEditor(text: $transcript)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 100, maxHeight: 220)
                .padding(8)
                .background(Clean.surface, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous).stroke(Clean.borderStrong))
                .accessibilityLabel("Transcript")
            HStack(spacing: 12) {
                Button { Task { await read() } } label: { Label("Read again", systemImage: "arrow.clockwise") }
                    .buttonStyle(CleanSecondaryButtonStyle())
                    .disabled(parsing || saving || transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if parsing || saving { ProgressView().controlSize(.small) }
            }
        }
    }

    func save() {
        let targets = chosen
        guard !targets.isEmpty else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let outcome = try await store.create(targets.map(\.task))
                if outcome.failed.isEmpty { dismiss(); return }
                // Keep only what did not save, so it can be fixed and added again.
                let saved = Set(targets.map(\.id)).subtracting(outcome.failed)
                drafts.removeAll { saved.contains($0.id) }
                error = outcome.reason.map { "Some tasks were not added: \($0)" } ?? "Some tasks were not added."
            } catch {
                self.error = store.message(for: error)
            }
        }
    }
}

/// One draft: a toggle to keep it, its title, and its details on one line.
private struct DraftRow: View {
    @Binding var draft: VoiceDraft
    let projects: [Project]

    var details: [(String, String, Color)] {
        var result: [(String, String, Color)] = []
        if let date = draft.due_date {
            let day = DateOnly.date(date).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            result.append(("calendar", [day, draft.due_time].compactMap { $0 }.joined(separator: " "), Clean.textSecondary))
        }
        if let recurrence = draft.recurrence, draft.due_date != nil { result.append(("repeat", recurrence.capitalized, Clean.textSecondary)) }
        if draft.reminder_minutes != nil, draft.due_time != nil { result.append(("bell", draft.reminder_minutes == 0 ? "At time" : "\(draft.reminder_minutes ?? 0) min before", Clean.textSecondary)) }
        if draft.priority < 4 { result.append(("flag.fill", "P\(draft.priority)", Clean.priority(draft.priority))) }
        let project = projects.first(where: { $0.id == draft.project_id })
        result.append((project?.symbol ?? "number", project?.name ?? "Inbox", Clean.textSecondary))
        for label in draft.labels { result.append(("tag", label, Clean.textSecondary)) }
        if !draft.checklist.isEmpty { result.append(("checklist", "\(draft.checklist.count)", Clean.textSecondary)) }
        return result
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { draft.included.toggle() } label: {
                Image(systemName: draft.included ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(draft.included ? Clean.inverse : Clean.borderControl)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(draft.included ? "Leave out \(draft.title)" : "Include \(draft.title)")
            VStack(alignment: .leading, spacing: 4) {
                TextField("Task title", text: $draft.title)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(draft.included ? Clean.text : Clean.textMuted)
                    .strikethrough(!draft.included, color: Clean.textMuted)
                    .accessibilityIdentifier("Draft title")
                if !draft.description.isEmpty {
                    Text(draft.description).font(.footnote).foregroundStyle(Clean.textSecondary).lineLimit(2)
                }
                // One Text, so the details wrap on a narrow screen.
                details.enumerated().reduce(Text("")) { line, entry in
                    let (symbol, name, color) = entry.element
                    let item = Text("\(Image(systemName: symbol)) \(name)").foregroundStyle(color)
                    return Text("\(line)\(entry.offset == 0 ? "" : "   ")\(item)")
                }
                .font(.caption)
            }
        }
        .padding(12)
        .opacity(draft.included ? 1 : 0.7)
    }
}
