import SwiftUI
import TracyCore

enum SessionAction: String, Identifiable {
    case checkIn = "Check in"
    case checkOut = "Check out"
    case switchProject = "Switch project"
    case prepend = "Prepend time"
    var id: String { rawValue }
}

struct SessionActionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let action: SessionAction
    @State private var projectId: Int?
    @State private var time = Date()
    @State private var nextDay = false
    @State private var duration = "30"
    @State private var saveError: String?

    private var entry: WorkEntry { store.entry(store.today) }
    private var currentProject: Int? {
        entry.sessions != nil ? entry.sessions?.last?.projectId : entry.defaultProjectId
    }
    private var projects: [Project] {
        store.projects.filter { project in
            if action == .switchProject { return !project.archived && project.id != currentProject }
            return !project.archived || project.id == projectId
        }
    }

    private var prepended: Result<EntryPayload, Error> {
        Result { try entry.payload.prependingSession(minutes: Int(duration) ?? 0, projectId: projectId) }
    }

    private var canSave: Bool {
        switch action {
        case .switchProject: return projectId != currentProject && entry.checkIn != nil && entry.checkOut == nil
        case .prepend: return (try? prepended.get()) != nil
        default: return true
        }
    }

    private func save() {
        if action == .prepend {
            do {
                try store.save(date: entry.date, payload: prepended.get(), baseRevision: entry.revision)
                dismiss()
            } catch { saveError = error.localizedDescription }
            return
        }
        let parts = Clock.calendar(timezone: store.snapshot.timezone).dateComponents([.hour, .minute], from: time)
        let minute = parts.hour! * 60 + parts.minute! + (nextDay ? 1440 : 0)
        if store.quickAction(checkOut: action == .checkOut, minute: minute, projectId: projectId, useSelectedProject: true) {
            dismiss()
        }
    }

    @ViewBuilder private var prependFields: some View {
        LabeledContent("Duration in minutes") {
            TextField("Minutes", text: $duration)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("Duration in minutes")
                .accessibilityIdentifier("prependMinutes")
        }
        switch prepended {
        case .success(let payload):
            if let first = payload.sessions?.first, let end = first.end {
                let startLabel = WorkSession.clock(first.start) + (first.start >= 1440 ? " (+1 day)" : "")
                let endLabel = WorkSession.clock(end) + (end >= 1440 ? " (+1 day)" : "")
                Text("\(startLabel) – \(endLabel)").monospacedDigit().accessibilityIdentifier("prependPreview")
                if first.deduction > 0 { Text("Includes a 30-minute automatic break.").font(.footnote) }
            }
            Text("The new session ends at the first check-in. Existing sessions keep their times.").font(.footnote)
        case .failure(let error):
            Text(error.localizedDescription).foregroundStyle(.red)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Project", selection: $projectId) {
                    if action != .switchProject || currentProject != nil { Text("Unassigned").tag(Int?.none) }
                    ForEach(projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }.accessibilityIdentifier("sessionProject")
                if action == .prepend {
                    prependFields
                } else {
                    DatePicker("Time", selection: $time, displayedComponents: [.hourAndMinute])
                        .environment(\.timeZone, TimeZone(identifier: store.snapshot.timezone) ?? .current)
                    Toggle("Next day", isOn: $nextDay)
                    if action == .switchProject {
                        Text(currentProject == nil && projects.isEmpty
                             ? "Add another project in Settings first."
                             : "The current session ends when the new project starts.").font(.footnote)
                    } else {
                        Text("Choose a past or future time. Gaps between sessions are not billed.").font(.footnote)
                    }
                }
                if let error = saveError ?? store.error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(action.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .editorConfirmation) {
                    Button("Save", systemImage: "checkmark", action: save)
                        .disabled(!canSave)
                        .accessibilityIdentifier("saveSessionAction")
                }
            }
            .onAppear {
                time = store.currentDate
                nextDay = (entry.sessions?.last?.start ?? 0) >= 1440
                switch action {
                case .checkIn: projectId = store.snapshot.projectCatalog?.defaultProjectId
                case .checkOut: projectId = currentProject
                case .switchProject: projectId = projects.first?.id
                case .prepend:
                    let firstProject = entry.sessions != nil ? entry.sessions?.first?.projectId : entry.defaultProjectId
                    projectId = projects.first { $0.id != firstProject }?.id
                }
                store.error = nil
            }
        }
    }
}

struct SessionEditorSection: View {
    @EnvironmentObject private var store: AppStore
    @Binding var sessions: [WorkSession]
    @State private var sessionIDs: [UUID]

    init(sessions: Binding<[WorkSession]>) {
        _sessions = sessions
        _sessionIDs = State(initialValue: sessions.wrappedValue.map { _ in UUID() })
    }

    private func binding(_ id: UUID) -> Binding<WorkSession> {
        Binding(get: {
            guard let index = sessionIDs.firstIndex(of: id), sessions.indices.contains(index) else {
                return WorkSession(projectId: nil, start: 0)
            }
            return sessions[index]
        }, set: { value in
            guard let index = sessionIDs.firstIndex(of: id), sessions.indices.contains(index) else { return }
            sessions[index] = value
        })
    }

    private func remove(_ id: UUID) {
        guard let index = sessionIDs.firstIndex(of: id), sessions.indices.contains(index) else { return }
        sessions.remove(at: index)
        sessionIDs.remove(at: index)
    }

    private func addSession() {
        let previousProject = sessions.last?.projectId
        let projectId = store.projects.first { !$0.archived && $0.id != previousProject }?.id
            ?? store.snapshot.projectCatalog?.defaultProjectId ?? previousProject
        let start = sessions.last?.end ?? sessions.last?.start ?? 480
        sessions.append(WorkSession(projectId: projectId, start: start))
        sessionIDs.append(UUID())
    }

    var body: some View {
        Section {
            ForEach(sessionIDs, id: \.self) { id in
                let index = sessionIDs.firstIndex(of: id) ?? 0
                let item = binding(id)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Session \(index + 1)").font(.headline)
                    Picker("Project", selection: item.projectId) {
                        Text("Unassigned").tag(Int?.none)
                        ForEach(store.projects.filter { !$0.archived || $0.id == item.wrappedValue.projectId }) { project in
                            Text(project.name).tag(Optional(project.id))
                        }
                    }.accessibilityIdentifier("sessionProject\(index + 1)")
                    ClockPicker(title: "Check-in", value: Binding(
                        get: { WorkSession.clock(item.wrappedValue.start) },
                        set: { item.wrappedValue.start = (Clock.minutes($0) ?? 0) + (item.wrappedValue.start >= 1440 ? 1440 : 0) }))
                    Toggle("Starts next day", isOn: Binding(
                        get: { item.wrappedValue.start >= 1440 },
                        set: { item.wrappedValue.start = item.wrappedValue.start % 1440 + ($0 ? 1440 : 0) }))
                    Toggle("Checked out", isOn: Binding(
                        get: { item.wrappedValue.end != nil },
                        set: { checkedOut in
                            var session = item.wrappedValue
                            session.end = checkedOut ? min(2880, session.start + 60) : nil
                            item.wrappedValue = session
                        }))
                        .accessibilityIdentifier("sessionCheckedOut\(index + 1)")
                    if let end = item.wrappedValue.end {
                        ClockPicker(title: "Check-out", value: Binding(
                            get: { WorkSession.clock(item.wrappedValue.end ?? end) },
                            set: { item.wrappedValue.end = (Clock.minutes($0) ?? 0) + ((item.wrappedValue.end ?? 0) >= 1440 ? 1440 : 0) }))
                        Toggle("Ends next day", isOn: Binding(
                            get: { (item.wrappedValue.end ?? 0) >= 1440 },
                            set: { item.wrappedValue.end = (item.wrappedValue.end ?? end) % 1440 + ($0 ? 1440 : 0) }))
                    }
                    Toggle("Automatic break after 6 hours", isOn: Binding(
                        get: { item.wrappedValue.breakMinutes == nil },
                        set: { item.wrappedValue.breakMinutes = $0 ? nil : 0 }))
                    if item.wrappedValue.breakMinutes != nil {
                        Stepper("\(item.wrappedValue.breakMinutes ?? 0) min break", value: Binding(
                            get: { item.wrappedValue.breakMinutes ?? 0 },
                            set: { item.wrappedValue.breakMinutes = $0 }), in: 0...1440)
                    }
                    Button("Remove session", role: .destructive) { remove(id) }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("removeSession\(index + 1)")
                }.padding(.vertical, 6)
            }
            Button("Add session", systemImage: "plus") { addSession() }
                .disabled(sessions.count >= 50 || (!sessions.isEmpty && sessions.last?.end == nil))
                .accessibilityIdentifier("addSession")
        } header: { Text("Project sessions") }
        footer: { Text("Gaps are unbilled. Each session longer than six hours gets a 30-minute automatic break. Turn it off to enter your own break, including zero.") }
    }
}
