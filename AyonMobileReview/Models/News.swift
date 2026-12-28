import Foundation
import Observation

/// Something that others did in a project: a new version, a comment on one, or a change to a task of the user.
nonisolated struct NewsItem: Hashable, Identifiable, Sendable {
    enum Change: Hashable, Sendable {
        case version
        /// With its text, which is empty when it only has files.
        case comment(String)
        case added
        case removed
        case status(from: String?, to: String)
    }

    struct Work: Hashable, Sendable {
        let id: String
        let title: String
        let type: String
        let folderID: String
        let folder: String
    }

    enum Subject: Hashable, Sendable {
        /// The product with the version it is about.
        case version(Product)
        case task(Work)
    }

    let id: String
    let change: Change
    let subject: Subject
    let date: Date
    /// The name of a user.
    let author: String?
    var authorName: String?

    var product: Product? { if case .version(let product) = subject { product } else { nil } }
    var task: Work? { if case .task(let task) = subject { task } else { nil } }

    /// What to tell about the tasks of the user. `mine` are the ones they have now. `assignments` also has what the user
    /// changed themself, because it tells when a task was theirs.
    ///
    /// AYON has no record of who got a task when it was created with them, and records status changes for everyone.
    /// `assigned` has the last time each task was given to the user, as far as known, and is brought up to date.
    static func tasks(
        assignments: [NewsItem], statuses: [NewsItem], mine: [CreatedTask], user: String, since: Date,
        assigned: inout [String: Date]
    ) -> [NewsItem] {
        for item in assignments where item.change == .added {
            guard let id = item.task?.id else { continue }
            assigned[id] = max(assigned[id] ?? .distantPast, item.date)
        }
        var removed: [String: Date] = [:]
        for item in assignments where item.change == .removed {
            guard let id = item.task?.id else { continue }
            removed[id] = max(removed[id] ?? .distantPast, item.date)
        }
        let owned = Set(mine.map(\.work.id))
        let created = mine.filter { $0.date >= since && $0.author != user && assigned[$0.work.id] == nil }.map {
            NewsItem(id: "created-\($0.work.id)", change: .added, subject: .task($0.work), date: $0.date, author: $0.author)
        }
        let current = statuses.filter { item in
            guard let id = item.task?.id, item.date >= assigned[id] ?? .distantPast else { return false }
            // Nothing that happened after the task was taken away.
            return owned.contains(id) || item.date <= removed[id] ?? .distantPast
        }
        return assignments.filter { $0.author != user } + created + current
    }

    /// A task of the user, and who created it.
    struct CreatedTask: Sendable {
        let work: Work
        let date: Date
        let author: String?
    }
}

nonisolated struct NewsPage: Sendable {
    let items: [NewsItem]
    /// Nothing after this is missing.
    let reached: Date
    let assigned: [String: Date]
}

/// What is new in a project, and what of it the user has seen on this iPhone.
@Observable
final class News {
    /// Newest first.
    private(set) var items: [NewsItem] = []
    /// The IDs of recent items that still count on the pages.
    private(set) var unseen: Set<String> = []
    /// The IDs of recent items that were not on the Notifications page yet.
    private(set) var unlisted: Set<String> = []
    /// How many new items each product has.
    private(set) var productCounts: [String: Int] = [:]
    /// The tasks with new items.
    private(set) var changedTasks: Set<String> = []
    /// Goes up when versions arrive after the first look, because the products on screen are older then.
    private(set) var arrivals = 0
    /// Whether there is nothing older to load.
    private(set) var isComplete = false
    private(set) var error: String?
    /// How far back the items go, or nil before the first ones are here.
    private(set) var reached: Date?

    private let project: String
    private let defaults: UserDefaults
    private var key: String?
    private var generation = 0
    private var isLoadingMore = false
    private var assigned: [String: Date] = [:]

    /// Only what happened in this time counts as new.
    static let recentDays = 30
    /// How far each further step goes back. The last one gets the rest.
    private static let steps: [Double?] = [90, 365, nil]
    private var step = 0

    init(project: String, defaults: UserDefaults = .standard) {
        self.project = project
        self.defaults = defaults
    }

    /// What the user has neither seen on a page nor in the list.
    var unread: Set<String> { unseen.intersection(unlisted) }

    // MARK: Loading

    func load(_ connection: Connection) async {
        generation += 1
        let current = generation
        await connection.loadUser()
        guard let user = connection.user?.name else {
            if current == generation, items.isEmpty { error = "The server did not answer." }
            return
        }
        do {
            let from = Date.now.addingTimeInterval(-Double(Self.recentDays) * 86400)
            let page = try await connection.client.news(project: project, user: user, from: from, to: nil, assigned: [:])
            guard current == generation else { return }
            show(page, key: "\(connection.client.baseURL.absoluteString) \(user) \(project)")
        } catch {
            if current == generation, !error.isCancellation { self.error = error.localizedDescription }
        }
    }

    func show(_ page: NewsPage, key: String) {
        self.key = key
        error = nil
        assigned.merge(page.assigned) { max($0, $1) }
        let known = Set(page.items.map(\.id))
        let before = Set(items.map(\.id))
        if reached != nil, page.items.contains(where: { $0.change == .version && !before.contains($0.id) }) { arrivals += 1 }
        items = Self.sorted(page.items + items.filter { $0.date < page.reached && !known.contains($0.id) })
        reached = min(reached ?? page.reached, page.reached)
        if let saved = defaults.dictionary(forKey: Self.storageKey)?[key] as? [String: [String]] {
            unseen = known.subtracting(saved["seen"] ?? [])
            unlisted = known.subtracting(saved["listed"] ?? [])
        } else {
            // What was there before the user came does not count.
            unseen = []
            unlisted = []
        }
        recent = known
        update()
    }

    /// Gets older items, until there are some or none are left.
    func loadMore(_ connection: Connection) async {
        guard !isLoadingMore, !isComplete, let user = connection.user?.name else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        while !isComplete, let reached {
            let from = Self.steps[step].map { reached.addingTimeInterval(-$0 * 86400) } ?? .distantPast
            do {
                // A second later, because dates are cut off to whole seconds.
                let page = try await connection.client.news(
                    project: project, user: user, from: from, to: reached.addingTimeInterval(1), assigned: assigned)
                error = nil
                assigned.merge(page.assigned) { max($0, $1) }
                let known = Set(items.map(\.id))
                let older = page.items.filter { !known.contains($0.id) }
                items = Self.sorted(items + older)
                // Many items in one second must not keep it there.
                self.reached = min(page.reached, reached.addingTimeInterval(-1))
                if page.reached <= from {
                    if step == Self.steps.count - 1 { isComplete = true } else { step += 1 }
                }
                if !older.isEmpty { return }
            } catch {
                if !error.isCancellation { self.error = error.localizedDescription }
                return
            }
        }
    }

    private static func sorted(_ items: [NewsItem]) -> [NewsItem] {
        items.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }

    // MARK: Seen

    /// The user looks at a product, or at one of its versions. Returns what was new.
    func look(atProduct product: String, version: String? = nil) -> [NewsItem] {
        see { $0.product?.id == product && (version == nil || $0.product?.latestVersion.id == version) }
    }

    /// The user looks at the picture of a version, but not at its comments.
    func look(atPictureOf version: String) {
        _ = see { $0.change == .version && $0.product?.latestVersion.id == version }
    }

    /// The user looks at a task. Returns whether it had changed.
    func look(atTask task: String) -> Bool { !see { $0.task?.id == task }.isEmpty }

    /// The user looks at the list, which is the only place for tasks that were taken away. Returns what was new.
    func list() -> Set<String> {
        let new = unread
        guard !unlisted.isEmpty || !changedTasks.isEmpty else { return new }
        unlisted = []
        unseen.subtract(items.filter { $0.task != nil }.map(\.id))
        update()
        return new
    }

    private func see(_ matches: (NewsItem) -> Bool) -> [NewsItem] {
        guard !unseen.isEmpty else { return [] }
        let new = items.filter { unseen.contains($0.id) && matches($0) }
        guard !new.isEmpty else { return [] }
        unseen.subtract(new.map(\.id))
        update()
        return new
    }

    /// The IDs of everything recent.
    private var recent: Set<String> = []
    private static let storageKey = "news"

    private func update() {
        let new = items.filter { unseen.contains($0.id) }
        productCounts = Dictionary(grouping: new.compactMap(\.product?.id), by: \.self).mapValues(\.count)
        changedTasks = Set(new.compactMap(\.task?.id))
        guard let key else { return }
        var all = defaults.dictionary(forKey: Self.storageKey) ?? [:]
        all[key] = ["seen": Array(recent.subtracting(unseen)), "listed": Array(recent.subtracting(unlisted))]
        defaults.set(all, forKey: Self.storageKey)
    }
}
