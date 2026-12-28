import Foundation
import Observation

/// Who is logged in, and where.
@Observable
final class Session {
    private(set) var connection: Connection?
    var message: String?
    private var isChecking = false

    init() {
        if let text = UserDefaults.standard.string(forKey: "serverURL"),
           let url = URL(string: text), let token = Keychain.token {
            connect(url, token: token)
        }
    }

    func logIn(server: URL, username: String, password: String) async throws {
        let response = try await AyonClient.login(baseURL: server, name: username, password: password)
        guard let token = response.token else {
            throw AyonError.server(response.detail ?? "Login failed.")
        }
        message = nil
        UserDefaults.standard.set(server.absoluteString, forKey: "serverURL")
        Keychain.token = token
        connect(server, token: token)
    }

    func logOut() {
        if let client = connection?.client {
            Task {
                await Notifications.shared.stop(client)
                await client.logout()
            }
        }
        connection?.playlist.removeAll()
        connection?.versionOrders.removeAll()
        close()
        // Kept when AYON ends the login, because notifications still arrive then.
        Keychain.server = nil
    }

    private func connect(_ url: URL, token: String) {
        let client = AyonClient(baseURL: url, token: token) { [weak self] in
            Task { @MainActor in await self?.checkLogin(token) }
        }
        connection = Connection(client: client)
        Keychain.server = url.absoluteString
    }

    /// Called when AYON refuses a request. Logs out only when the login itself no longer works.
    private func checkLogin(_ token: String) async {
        guard !isChecking, let client = connection?.client, client.token == token else { return }
        isChecking = true
        defer { isChecking = false }
        // Ignore answers that belong to an earlier login.
        guard let problem = await client.sessionProblem(), connection?.client.token == token else { return }
        message = problem.errorDescription
        close()
    }

    private func close() {
        Keychain.token = nil
        connection?.videos.removeAll()
        connection = nil
    }
}

/// A logged-in server with everything already loaded from it.
@Observable
final class Connection {
    let client: AyonClient
    let images: ImageLoader
    let videos: VideoCache
    let playlist: Playlist
    let versionOrders = VersionOrders()
    /// Missing until it is loaded.
    private(set) var user: CurrentUser?
    /// The version to choose lists for.
    var listing: PlaylistItem?
    @ObservationIgnored private var projects: [String: ProjectStore] = [:]

    init(client: AyonClient) {
        self.client = client
        images = ImageLoader(client: client)
        videos = VideoCache(client: client)
        playlist = Playlist(server: client.baseURL)
    }

    func loadUser() async {
        if user == nil, let user = try? await client.currentUser() { self.user = user }
    }

    func store(for project: Project) -> ProjectStore {
        if let store = projects[project.name] { return store }
        let store = ProjectStore(project: project, client: client)
        projects[project.name] = store
        return store
    }
}

/// Folders, types and statuses of one project.
@Observable
final class ProjectStore {
    let project: Project
    let client: AyonClient
    private(set) var tree: FolderTree? { didSet { updateRows() } }
    /// The folders that are open in the side menu.
    var expanded: Set<String> = [] { didSet { updateRows() } }
    /// What the side menu shows of the tree.
    private(set) var rows: [FolderTree.Row] = []
    private(set) var error: String?
    private(set) var statuses: [Status] = []
    private var folderTypes: [String: EntityType]?
    /// In alphabetical order.
    private(set) var taskTypes: [EntityType] = []
    /// Statuses changed in the app, by version, because what is on screen elsewhere was loaded before.
    var changedStatuses: [String: String] = [:]
    /// Comments that are not sent yet, by version.
    var drafts: [String: String] = [:]
    /// The images for those comments, on the iPhone.
    var draftImages: [String: [PublishFile]] = [:]
    /// The drawings for them, in the order of their frames.
    var draftDrawings: [String: [DraftDrawing]] = [:]
    /// The frames they are about, which count from 0.
    var draftFrames: [String: Int] = [:]

    /// What the user may do with tasks, or nil while it is not known yet.
    private(set) var taskPermissions: TaskPermissions?
    /// Everyone with access to the project.
    private(set) var artists: [Artist] = []

    /// The task types to show products of, or none for all products. They stay chosen in the next folder.
    var shownTaskTypes: Set<String> = []

    let reviewLists = ReviewLists()
    let news: News
    /// The task types that are open on the Tasks page. They stay open in the next folder.
    var openTaskTypes: Set<String> = []

    // What was on screen before is shown again at once, while it is loaded anew.
    @ObservationIgnored var versions: [String: [ReviewVersion]] = [:]
    @ObservationIgnored var comments: [String: [Comment]] = [:]
    @ObservationIgnored var representations: [String: [Representation]] = [:]
    /// The bytes of reviewables, by file.
    @ObservationIgnored var fileSizes: [String: Int64] = [:]
    @ObservationIgnored private var lists: [String: ProductList] = [:]
    @ObservationIgnored private var posts: [String: FeedPost] = [:]
    @ObservationIgnored private var taskLists: [String: TaskList] = [:]

    /// The tasks of a folder and those below it, or of the whole project.
    func tasks(in folderID: String?) -> TaskList {
        if let list = taskLists[folderID ?? ""] { return list }
        let list = TaskList()
        taskLists[folderID ?? ""] = list
        return list
    }

    /// The products of a folder, or of the whole project.
    func products(in folderID: String?) -> ProductList {
        if let list = lists[folderID ?? ""], list.query.isEmpty, list.taskTypes == shownTaskTypes { return list }
        let list = ProductList()
        lists[folderID ?? ""] = list
        return list
    }

    init(project: Project, client: AyonClient) {
        self.project = project
        self.client = client
        news = News(project: project.name)
    }

    func load(refresh: Bool = false) async {
        guard refresh || tree == nil else { return }
        async let anatomy = client.anatomy(project: project.name)
        do {
            let tree = try await client.folderTree(project: project.name)
            let top = tree.children(of: nil)
            if self.tree == nil, top.count == 1 { expanded = [top[0].id] }
            self.tree = tree
            error = nil
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
        if let anatomy = try? await anatomy {
            statuses = anatomy.statuses
            folderTypes = Dictionary(anatomy.folderTypes.map { ($0.name, $0) }) { $1 }
            taskTypes = anatomy.taskTypes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } else if folderTypes == nil {
            folderTypes = [:]
        }
    }

    func loadArtists() async throws { artists = try await client.artists(project: project.name) }

    /// Without an answer, the server still refuses what is not allowed.
    func loadTaskPermissions() async {
        if let permissions = try? await client.taskPermissions(project: project.name) {
            taskPermissions = permissions
        } else if taskPermissions == nil, !Task.isCancelled {
            taskPermissions = .all
        }
    }

    func fullName(of user: String) -> String? { artists.first { $0.name == user }?.fullName.nonEmpty }

    /// A product in the feed, which goes on where it was left.
    func post(_ product: Product) -> FeedPost {
        if let post = posts[product.id] { return post }
        let post = FeedPost(product)
        posts[product.id] = post
        return post
    }

    /// Shows a status everywhere, whether or not the server has it yet.
    func show(_ status: String, of versionID: String, productID: String) {
        if let index = versions[productID]?.firstIndex(where: { $0.id == versionID }) {
            versions[productID]?[index].status = status
        }
        changedStatuses[versionID] = status
    }

    /// What the server says is newer than what was changed here.
    func updateStatuses(_ versions: [Product.Version]) {
        for version in versions where changedStatuses[version.id] != nil { changedStatuses[version.id] = version.status }
    }

    private func updateRows() { rows = tree?.rows(expanded: expanded) ?? [] }

    /// The icon of a type of folder, or nil while it is not known yet.
    func icon(ofFolderType name: String) -> (name: String, color: String?)? {
        folderTypes.map { ($0[name]?.icon.nonEmpty ?? "folder", $0[name]?.color) }
    }

    func icon(ofTaskType name: String) -> (name: String, color: String?) {
        let type = taskTypes.first { $0.name == name }
        return (type?.icon.nonEmpty ?? "task_alt", type?.color)
    }

    func color(ofStatus name: String) -> String? { statuses.first { $0.name == name }?.color }

    /// The statuses a version can get.
    var versionStatuses: [Status] { statuses.filter { $0.scope?.contains("version") ?? true } }

    /// The statuses a task can get. New tasks start with the first one.
    var taskStatuses: [Status] { statuses.filter { $0.scope?.contains("task") ?? true } }

    /// Whether the statuses and types were asked for. Without an answer there are no statuses.
    var knowsStatuses: Bool? { folderTypes == nil ? nil : !statuses.isEmpty }
}

/// Pages through the products of a folder. A search covers the whole project.
@Observable
final class ProductList {
    private(set) var products: [Product] = []
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// The search the products belong to.
    private(set) var query = ""
    /// The task types the products were limited to.
    private(set) var taskTypes: Set<String> = []
    private var nextCursor: String?
    private var isLoadingMore = false
    private var generation = 0

    func load(_ store: ProjectStore, folderID: String?, search: String, refresh: Bool = false, keepsRest: Bool = false) async {
        let taskTypes = store.shownTaskTypes
        guard refresh || query != search || self.taskTypes != taskTypes || !loadedOnce || error != nil else { return }
        generation += 1
        let current = generation
        do {
            let page = try await store.client.products(
                project: store.project.name, folderID: search.isEmpty ? folderID : nil, search: search, taskTypes: taskTypes,
                after: nil)
            guard current == generation else { return }
            store.updateStatuses(page.products.map(\.latestVersion))
            if keepsRest, products.count > page.products.count {
                // Someone may have scrolled down.
                let known = Set(page.products.map(\.id))
                products = page.products + products.filter { !known.contains($0.id) }
            } else {
                products = page.products
                nextCursor = page.nextCursor
            }
            query = search
            self.taskTypes = taskTypes
            error = nil
            loadedOnce = true
        } catch {
            guard current == generation, !error.isCancellation else { return }
            self.error = error.localizedDescription
            loadedOnce = true
        }
    }

    func loadMore(_ store: ProjectStore, folderID: String?, after product: Product) async {
        // Early enough that nobody has to wait at the end.
        guard products.suffix(24).contains(where: { $0.id == product.id }), let cursor = nextCursor, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let current = generation
        let query = query
        guard let page = try? await store.client.products(
            project: store.project.name, folderID: query.isEmpty ? folderID : nil, search: query, taskTypes: taskTypes, after: cursor),
            current == generation
        else { return }
        store.updateStatuses(page.products.map(\.latestVersion))
        let known = Set(products.map(\.id))
        products += page.products.filter { !known.contains($0.id) }
        nextCursor = page.nextCursor
    }
}

extension Error {
    var isCancellation: Bool { self is CancellationError || (self as? URLError)?.code == .cancelled }
}
