import Foundation
import Observation

nonisolated struct ProjectTask: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let label: String?
    let taskType: String
    var status: String
    /// The names of users.
    var assignees: [String]
    let folderId: String
    let active: Bool?

    var title: String { label.nonEmpty ?? name }

    /// What can be started first, then what is in progress or blocked, and what is done last. By name within a status.
    static func sorted(_ tasks: [ProjectTask], statuses: [Status]) -> [ProjectTask] {
        let order = StatusOrder(statuses)
        return tasks.sorted {
            let (first, second) = (order.rank($0.status), order.rank($1.status))
            return first == second ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : first < second
        }
    }
}

/// What has not started first, then what is in progress, on hold and done.
nonisolated struct StatusOrder: Sendable {
    private let ranks: [String: Int]
    private let closed: Set<String>
    private let unknown: Double

    init(_ statuses: [Status]) {
        // Projects list their statuses from the first step to the last.
        let ordered = ["not_started", "in_progress", "blocked", "done"].flatMap { state in statuses.filter { $0.state == state } }
        ranks = Dictionary(ordered.enumerated().map { ($1.name, $0) }) { first, _ in first }
        closed = Set(statuses.filter { !$0.isOpen }.map(\.name))
        // Statuses that the project no longer has, or without a state, come right after what has not started.
        unknown = Double(statuses.count { $0.state == "not_started" }) - 0.5
    }

    func rank(_ status: String) -> Double { ranks[status].map(Double.init) ?? unknown }

    /// How far the open tasks have got. One in progress is enough for all of them to count as in progress.
    func rank(_ tasks: [ProjectTask]) -> Double {
        tasks.filter { !closed.contains($0.status) }.map { rank($0.status) }.max() ?? .infinity
    }
}

/// Someone who can get tasks in a project.
nonisolated struct Artist: Hashable, Identifiable, Sendable {
    let name: String
    let fullName: String?

    var id: String { name }
    var title: String { fullName.nonEmpty ?? name }

    /// Those with the fewest tasks first.
    static func sorted(_ artists: [Artist], taskCounts: [String: Int]) -> [Artist] {
        artists.sorted {
            let (first, second) = (taskCounts[$0.name] ?? 0, taskCounts[$1.name] ?? 0)
            return first == second ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : first < second
        }
    }
}

/// How many tasks have which status. Like in AYON, those with a status of the state "done" are finished.
nonisolated struct TaskProgress: Equatable, Sendable {
    struct Part: Equatable, Identifiable, Sendable {
        let status: Status
        let count: Int
        var id: String { status.name }
    }

    /// What is finished comes first, what has not started last.
    let parts: [Part]
    let done: Int
    let total: Int

    init(_ tasks: [ProjectTask], statuses: [Status]) {
        let counts = Dictionary(grouping: tasks, by: \.status).mapValues(\.count)
        let known = Set(statuses.map(\.name))
        let unknown = counts.keys.filter { !known.contains($0) }.sorted().map { Status(name: $0, color: nil) }
        // Projects list their statuses from the first step to the last.
        let latestFirst = Array(statuses.reversed()) + unknown
        let states = ["done", "in_progress", "blocked"]
        parts = (0...states.count).flatMap { index in
            latestFirst.filter { (states.firstIndex(of: $0.state ?? "") ?? states.count) == index }
        }
        .compactMap { status in counts[status.name].map { Part(status: status, count: $0) } }
        done = parts.filter { $0.status.isDone }.reduce(0) { $0 + $1.count }
        total = tasks.count
    }

    /// Only 100 when everything is finished.
    var percent: Int {
        guard total > 0, done < total else { return total > 0 ? 100 : 0 }
        return min(Int((Double(done) / Double(total) * 100).rounded()), 99)
    }
}

/// The tasks in a folder and everything below it, or in the whole project.
@Observable
final class TaskList {
    private(set) var tasks: [ProjectTask]?
    private(set) var error: String?
    /// What went wrong with a change.
    var failure: String?
    /// Goes up with every change, because what was asked from the server before may be outdated.
    private var generation = 0

    func load(_ store: ProjectStore, folderID: String?) async {
        generation += 1
        let current = generation
        do {
            let tasks = try await store.client.tasks(project: store.project.name, folderID: folderID)
            guard current == generation else { return }
            self.tasks = tasks
            error = nil
        } catch {
            if current == generation, !error.isCancellation { self.error = error.localizedDescription }
        }
    }

    func setStatus(_ status: String, of task: ProjectTask, in store: ProjectStore) async {
        await change(task, \.status, to: status) {
            try await store.client.setStatus(status, project: store.project.name, taskID: task.id)
        }
    }

    func assign(_ assignees: [String], to task: ProjectTask, in store: ProjectStore) async {
        await change(task, \.assignees, to: assignees) {
            try await store.client.assign(assignees, project: store.project.name, taskID: task.id)
        }
    }

    /// Shows the change at once, and takes it back when the server refuses it.
    private func change<Value: Equatable>(
        _ task: ProjectTask, _ key: WritableKeyPath<ProjectTask, Value>, to value: Value, write: () async throws -> Void
    ) async {
        guard task[keyPath: key] != value else { return }
        set(task.id, key, to: value)
        do {
            try await write()
            set(task.id, key, to: value)
        } catch {
            set(task.id, key, to: task[keyPath: key])
            failure = error.localizedDescription
        }
    }

    private func set<Value>(_ id: String, _ key: WritableKeyPath<ProjectTask, Value>, to value: Value) {
        generation += 1
        guard let index = tasks?.firstIndex(where: { $0.id == id }) else { return }
        tasks?[index][keyPath: key] = value
    }
}

/// What the user's access groups in AYON allow them to do with the tasks of a project. Only decides what the app offers,
/// because the server checks every change itself.
nonisolated struct TaskPermissions: Decodable, Equatable, Sendable {
    struct Folders: Decodable, Equatable, Sendable {
        struct Rule: Decodable, Equatable, Sendable {
            let access_type: String
            let path: String?
        }

        /// Without it, all folders are allowed.
        let enabled: Bool
        let access_list: [Rule]
    }

    struct Fields: Decodable, Equatable, Sendable {
        /// Without it, everything can be changed.
        let enabled: Bool
        let fields: [String]
    }

    let create: Folders
    let update: Folders
    let attrib_write: Fields
    /// The folders with tasks that are assigned to the user.
    var assignedPaths: [String]?

    var dependsOnAssignments: Bool {
        [create, update].contains { $0.enabled && $0.access_list.contains { $0.access_type == "assigned" } }
    }

    static let all = TaskPermissions(
        create: Folders(enabled: false, access_list: []), update: Folders(enabled: false, access_list: []),
        attrib_write: Fields(enabled: false, fields: []))

    func canCreate(in folder: Folder) -> Bool { allows(create, folder) }
    func canSetStatus(in folder: Folder) -> Bool { allows(update, folder) && allows("status") }
    func canAssign(in folder: Folder) -> Bool { allows(update, folder) && allows("assignees") }

    private func allows(_ field: String) -> Bool { !attrib_write.enabled || attrib_write.fields.contains(field) }

    private func allows(_ folders: Folders, _ folder: Folder) -> Bool {
        guard folders.enabled else { return true }
        let path = Self.parts(folder.path)
        return folders.access_list.contains { rule in
            switch rule.access_type {
            case "assigned": (assignedPaths ?? []).contains { path.starts(with: Self.parts($0)) }
            case "hierarchy": rule.path.map { path.starts(with: Self.parts($0)) } ?? false
            case "children": rule.path.map { path.starts(with: Self.parts($0)) && path.count > Self.parts($0).count } ?? false
            default: false
            }
        }
    }

    private static func parts(_ path: String) -> [Substring] { path.split(separator: "/") }
}

nonisolated enum TaskName {
    /// A free name for a task of a type, like "animation" or "animation_2".
    static func suggestion(type: String, taken: [String]) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        let clean = PublishName.clean(type.lowercased())
        let base = clean.isEmpty ? "task" : clean
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base)_\($0)" }.first { !taken.contains($0) } ?? base
    }

    /// Why a name cannot be used, or nil if it can. Names in a folder only differ by more than capitalization.
    static func problem(_ name: String, taken: [String]) -> String? {
        if name.isEmpty { return "Enter a name." }
        if !PublishName.isValid(name) { return "Use letters, digits, “_”, “-” and “.” only." }
        if taken.contains(where: { $0.lowercased() == name.lowercased() }) { return "There is already a task with this name." }
        return nil
    }
}
