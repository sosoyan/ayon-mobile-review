import SwiftUI

/// The progress of each task type in a folder and everything below it, and the tasks right in the folder.
struct TasksView: View {
    let store: ProjectStore
    let folder: Folder?
    let folderID: String?
    let isSwiping: Bool
    let openNews: () -> Void

    private struct Group: Identifiable {
        let type: String
        let progress: TaskProgress
        /// How far its open tasks have got.
        let rank: Double
        /// The ones right in the folder.
        let tasks: [ProjectTask]
        /// Whether one of them, or of those below the folder, has changed for the user.
        let isNew: Bool
        var id: String { type }
    }

    private struct NewTask: Identifiable {
        let type: String?
        let id = UUID()
    }

    @State private var newTask: NewTask?
    @State private var assigned: ProjectTask?
    /// Goes up when a task was changed or added.
    @State private var changes = 0
    /// Tasks whose change is on screen now. They stay marked until the page closes.
    @State private var new: Set<String> = []
    @Environment(Connection.self) private var connection

    private var list: TaskList { store.tasks(in: folderID) }

    var body: some View {
        content
            .task { await load() }
            .onDisappear { new = [] }
            .toolbar {
                if canCreate {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New Task", systemImage: "plus") { newTask = NewTask(type: nil) }
                            .disabled(list.tasks == nil || store.taskTypes.isEmpty)
                    }
                }
            }
            .sheet(item: $newTask) { new in
                if let folder {
                    NewTaskView(store: store, folder: folder, tasks: ownTasks, type: new.type) { type in
                        store.openTaskTypes.insert(type)
                        changes += 1
                        await list.load(store, folderID: folderID)
                    }
                }
            }
            .sheet(item: $assigned) { task in
                AssignView(store: store, task: task) { assignees in
                    changes += 1
                    Task { await list.assign(assignees, to: task, in: store) }
                }
            }
            .alert(
                "Could Not Save", isPresented: Binding { list.failure != nil } set: { if !$0 { list.failure = nil } }
            ) {
            } message: {
                Text(list.failure ?? "")
            }
            .sensoryFeedback(.success, trigger: changes)
    }

    private var canCreate: Bool { folder.map { store.taskPermissions?.canCreate(in: $0) ?? false } ?? false }
    private var canSetStatus: Bool { folder.map { store.taskPermissions?.canSetStatus(in: $0) ?? false } ?? false }
    private var canAssign: Bool { folder.map { store.taskPermissions?.canAssign(in: $0) ?? false } ?? false }

    private var ownTasks: [ProjectTask] { list.tasks?.filter { $0.folderId == folderID } ?? [] }

    @ViewBuilder
    private var content: some View {
        if let tasks = list.tasks, let tree = store.tree, store.knowsStatuses == true {
            // Leaves out what is in deactivated folders, like the side menu.
            let visible = tasks.filter { tree.folder($0.folderId) != nil }
            if visible.isEmpty {
                ContentUnavailableView {
                    Label("No Tasks", systemImage: "checklist")
                } actions: {
                    if canCreate, !store.taskTypes.isEmpty {
                        Button("New Task") { newTask = NewTask(type: nil) }
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        if !store.news.changedTasks.isEmpty { newsButton }
                        total(TaskProgress(visible, statuses: store.statuses))
                        let groups = groups(visible)
                        VStack(spacing: 0) {
                            ForEach(groups) { group in
                                section(group)
                                if group.id != groups.last?.id { Divider().padding(.leading, 50) }
                            }
                        }
                        // A type moves when more or less of it is finished.
                        .animation(.snappy, value: groups.map(\.id))
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(.rect(cornerRadius: 20))
                    }
                    .font(.footnote)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .settlesScroll()
                }
                .refreshable {
                    async let news: Void = store.news.load(connection)
                    await store.load(refresh: true)
                    await load(refresh: true)
                    await news
                }
            }
        } else if let error = list.error ?? store.error {
            LoadFailure(message: error) { await retry() }
        } else if store.knowsStatuses == false {
            LoadFailure(message: "The statuses of the project could not be loaded.") { await retry() }
        } else {
            ProgressView()
        }
    }

    private func load(refresh: Bool = false) async {
        let needsArtists = refresh || store.artists.isEmpty
        async let names: Void? = needsArtists ? try? store.loadArtists() : nil
        async let permissions: Void = store.loadTaskPermissions()
        await list.load(store, folderID: folderID)
        _ = await (names, permissions)
    }

    private func retry() async {
        await store.load(refresh: true)
        await load()
    }

    /// The least finished first. When they are equal, those that are not ready, then ready to start, then in progress.
    private func groups(_ tasks: [ProjectTask]) -> [Group] {
        let byType = Dictionary(grouping: tasks, by: \.taskType)
        let order = StatusOrder(store.statuses)
        return byType.map { type, tasks in
            Group(
                type: type, progress: TaskProgress(tasks, statuses: store.statuses), rank: order.rank(tasks),
                tasks: ProjectTask.sorted(tasks.filter { $0.folderId == folderID }, statuses: store.statuses),
                isNew: tasks.contains { new.contains($0.id) || store.news.changedTasks.contains($0.id) })
        }
        .sorted {
            let (first, second) = (($0.progress.percent, $0.rank), ($1.progress.percent, $1.rank))
            return first == second ? $0.type.localizedStandardCompare($1.type) == .orderedAscending : first < second
        }
    }

    /// Leads to all changes, because most are in other folders.
    private var newsButton: some View {
        let count = store.news.changedTasks.count
        return Button { if !isSwiping { openNews() } } label: {
            HStack(spacing: 10) {
                Image(systemName: "bell.fill").foregroundStyle(Color.accentColor).frame(width: 26)
                Text(count == 1 ? "1 of your tasks changed" : "\(count) of your tasks changed").fontWeight(.semibold)
                Spacer()
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func total(_ progress: TaskProgress) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(progress.percent)%").font(.title.bold())
                Text("done").foregroundStyle(.secondary)
                Spacer()
                Text("\(progress.done) of \(progress.total) tasks").foregroundStyle(.secondary)
            }
            .monospacedDigit()
            ProgressBar(progress: progress, height: 10)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 6
            ) {
                ForEach(progress.parts) { part in
                    StatusLabel(name: part.status.name, color: part.status.color)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .accessibilityValue("\(part.count)")
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }

    @ViewBuilder
    private func section(_ group: Group) -> some View {
        let isOpen = folder != nil && store.openTaskTypes.contains(group.type)
        VStack(spacing: 0) {
            if folder == nil {
                header(group, isOpen: false)
            } else {
                Button {
                    guard !isSwiping else { return }
                    withAnimation(.snappy) { store.openTaskTypes.formSymmetricDifference([group.type]) }
                } label: {
                    header(group, isOpen: isOpen).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            }
            if isOpen, let folder {
                VStack(spacing: 0) {
                    if group.tasks.isEmpty {
                        Text("The tasks are in the folders inside \(folder.title).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .padding(.leading, 50)
                            .padding(.trailing, 14)
                    }
                    ForEach(group.tasks) { row($0) }
                    // The project may no longer have the type.
                    if canCreate, store.taskTypes.contains(where: { $0.name == group.type }) { newTaskButton(group.type) }
                }
                .padding(.bottom, 4)
                // A task moves when its status changes.
                .animation(.snappy, value: group.tasks.map(\.id))
                .transition(.opacity)
            }
        }
        .background(isOpen ? Color.white.opacity(0.04) : .clear)
        .clipped()
    }

    private func newTaskButton(_ type: String) -> some View {
        Button {
            if !isSwiping { newTask = NewTask(type: type) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.caption.bold()).frame(width: 26)
                Text("New task").fontWeight(.semibold)
                Spacer()
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func header(_ group: Group, isOpen: Bool) -> some View {
        let icon = store.icon(ofTaskType: group.type)
        return HStack(spacing: 12) {
            MaterialSymbol(name: icon.name, size: 20)
                .foregroundStyle(Color(hex: icon.color) ?? .secondary)
                .frame(width: 24)
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Text(group.type).fontWeight(.semibold).lineLimit(1)
                    if group.isNew { NewDot() }
                    Spacer()
                    Text("\(group.progress.done) of \(group.progress.total)").font(.caption2).foregroundStyle(.secondary)
                    Text("\(group.progress.percent)%").fontWeight(.semibold).frame(minWidth: 40, alignment: .trailing)
                }
                .monospacedDigit()
                ProgressBar(progress: group.progress, height: 5)
            }
            if folder != nil {
                Image(systemName: "chevron.down")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 56)
    }

    private func row(_ task: ProjectTask) -> some View {
        HStack(spacing: 10) {
            Button {
                if !isSwiping { assigned = task }
            } label: {
                HStack(spacing: 10) {
                    if let user = task.assignees.first {
                        Avatar(user: user, fullName: store.fullName(of: user))
                    } else {
                        Image(systemName: canAssign ? "person.badge.plus" : "person")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Color(.tertiarySystemGroupedBackground), in: .circle)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(task.title)
                            if new.contains(task.id) { NewDot() }
                        }
                        Text(task.assignees.isEmpty
                            ? "Nobody assigned" : task.assignees.map { store.fullName(of: $0) ?? $0 }.joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(canAssign)
            .accessibilityHint(canAssign ? "Assigns the task" : "")
            if canSetStatus {
                StatusMenu(
                    statuses: store.taskStatuses, status: task.status, color: store.color(ofStatus: task.status)
                ) { status in
                    changes += 1
                    Task { await list.setStatus(status, of: task, in: store) }
                }
            } else {
                StatusLabel(name: task.status, color: store.color(ofStatus: task.status)).padding(.trailing, 10)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        // Again when it changes while it is on screen.
        .task(id: store.news.changedTasks.contains(task.id)) {
            if store.news.look(atTask: task.id) { new.insert(task.id) }
        }
    }
}

/// One line with a color for each status, as long as its share of the tasks.
private struct ProgressBar: View {
    let progress: TaskProgress
    let height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            // Many statuses in few pixels must not push each other out.
            let spacing: CGFloat = 2
            let room = max(geometry.size.width - spacing * CGFloat(progress.parts.count - 1), 0)
            HStack(spacing: spacing) {
                ForEach(progress.parts) { part in
                    (Color(hex: part.status.color) ?? .secondary)
                        .frame(width: room * CGFloat(part.count) / CGFloat(max(progress.total, 1)))
                }
            }
        }
        .frame(height: height)
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }
}

private struct StatusMenu: View {
    let statuses: [Status]
    let status: String
    let color: String?
    let select: (String) -> Void

    var body: some View {
        Menu {
            Picker("Status", selection: Binding { status } set: { if $0 != status { select($0) } }) {
                ForEach(statuses, id: \.name) { status in
                    Label { Text(status.name) } icon: { Image(uiImage: .dot(status.color)) }.tag(status.name)
                }
            }
        } label: {
            HStack(spacing: 5) {
                StatusLabel(name: status, color: color)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(Color(.tertiarySystemGroupedBackground), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Status")
        .accessibilityValue(status)
    }
}

/// Everyone who can get a task, those with the fewest open tasks first.
private struct ArtistRows: View {
    let store: ProjectStore
    @Binding var selection: [String]

    @State private var artists: [Artist]?
    @State private var counts: [String: Int] = [:]
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Assign to")
                Spacer()
                Text("Open tasks")
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            if let artists {
                VStack(spacing: 0) {
                    ForEach(artists) { artist in
                        row(artist)
                        if artist.id != artists.last?.id { Divider().padding(.leading, 50) }
                    }
                }
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(.rect(cornerRadius: 20))
            } else if let error {
                VStack(spacing: 8) {
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await load() } }
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
        }
        .task { await load() }
    }

    private func row(_ artist: Artist) -> some View {
        let isSelected = selection.contains(artist.name)
        let count = counts[artist.name] ?? 0
        return Button {
            if isSelected { selection.removeAll { $0 == artist.name } } else { selection.append(artist.name) }
        } label: {
            HStack(spacing: 10) {
                Avatar(user: artist.name, fullName: artist.fullName)
                Text(artist.title)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .lineLimit(1)
                Spacer()
                Text(count == 0 ? "Free" : "\(count)")
                    .foregroundStyle(count == 0 ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(isSelected ? Color.accentColor.opacity(0.1) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func load() async {
        error = nil
        do {
            try await store.loadArtists()
            counts = try await store.client.taskCounts(
                project: store.project.name, statuses: store.statuses.filter(\.isOpen).map(\.name),
                users: store.artists.map(\.name))
            artists = Artist.sorted(store.artists, taskCounts: counts)
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
    }
}

/// The frame of both sheets.
private struct TaskSheet<Content: View>: View {
    let title: String
    let subtitle: String
    let confirmation: String
    let canConfirm: Bool
    var isSaving = false
    let confirm: () -> Void
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .font(.footnote)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(title).font(.subheadline.bold())
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(confirmation, action: confirm).fontWeight(.semibold).disabled(!canConfirm)
                    }
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSaving)
    }
}

private struct AssignView: View {
    let store: ProjectStore
    let task: ProjectTask
    let assign: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: [String]

    init(store: ProjectStore, task: ProjectTask, assign: @escaping ([String]) -> Void) {
        self.store = store
        self.task = task
        self.assign = assign
        _selection = State(initialValue: task.assignees)
    }

    var body: some View {
        TaskSheet(
            title: task.title, subtitle: task.taskType, confirmation: "Save",
            canConfirm: Set(selection) != Set(task.assignees)
        ) {
            assign(selection)
            dismiss()
        } content: {
            ArtistRows(store: store, selection: $selection)
        }
    }
}

private struct NewTaskView: View {
    let store: ProjectStore
    let folder: Folder
    /// The names in the folder that are taken.
    let taken: [String]
    /// Called with the type of the new task.
    let created: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var type: String
    /// Follows the type until something is typed.
    @State private var typedName: String?
    @State private var status: String
    @State private var assignees: [String] = []
    @State private var isTyping = false
    @State private var isSaving = false
    @State private var failure: String?

    init(
        store: ProjectStore, folder: Folder, tasks: [ProjectTask], type: String?, created: @escaping (String) async -> Void
    ) {
        self.store = store
        self.folder = folder
        self.created = created
        taken = tasks.map(\.name)
        _type = State(initialValue: type ?? store.taskTypes.first?.name ?? "")
        _status = State(initialValue: store.taskStatuses.first?.name ?? "")
    }

    private var name: String { typedName ?? TaskName.suggestion(type: type, taken: taken) }

    var body: some View {
        let problem = TaskName.problem(name, taken: taken)
        TaskSheet(
            title: "New Task", subtitle: "in \(folder.title)", confirmation: "Add", canConfirm: problem == nil,
            isSaving: isSaving, confirm: save
        ) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(spacing: 0) {
                    line("Type") { typeMenu }
                    Divider().padding(.leading, 14)
                    line("Name") {
                        NameField(
                            placeholder: "Type a name", text: Binding { name } set: { typedName = $0 }, isTyping: $isTyping)
                    }
                    Divider().padding(.leading, 14)
                    line("Status") {
                        StatusMenu(statuses: store.taskStatuses, status: status, color: store.color(ofStatus: status)) {
                            status = $0
                        }
                        // Its background does not show here, so the text lines up with the lines above.
                        .padding(.trailing, -10)
                    }
                }
                .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                if let problem {
                    Text(problem).font(.caption2).foregroundStyle(.orange).padding(.horizontal, 14)
                }
            }
            ArtistRows(store: store, selection: $assignees)
        }
        .disabled(isSaving)
        .alert("Could Not Add the Task", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
        } message: {
            Text(failure ?? "")
        }
    }

    private var typeMenu: some View {
        Menu {
            Picker("Type", selection: $type) {
                ForEach(store.taskTypes, id: \.name) { Text($0.name).tag($0.name) }
            }
        } label: {
            let icon = store.icon(ofTaskType: type)
            HStack(spacing: 6) {
                MaterialSymbol(name: icon.name).foregroundStyle(Color(hex: icon.color) ?? .secondary)
                Text(type).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Type")
        .accessibilityValue(type)
    }

    private func line(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            content()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private func save() {
        isTyping = false
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await store.client.createTask(
                    name, type: type, status: status, assignees: assignees, project: store.project.name, folderID: folder.id)
            } catch {
                failure = error.localizedDescription
                return
            }
            await created(type)
            dismiss()
        }
    }
}
