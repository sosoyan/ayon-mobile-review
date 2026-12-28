import Foundation

nonisolated enum AyonError: LocalizedError {
    case unreachable
    /// With AYON's reason.
    case unauthorized(String?)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: "No AYON server answered at this address."
        case .unauthorized(let reason): "AYON ended your session" + (reason.map { ": \($0)" } ?? "") + ". Please log in again."
        case .server(let message): message
        }
    }
}

/// Talks to the AYON REST and GraphQL APIs. Networking and decoding stay off the main thread.
nonisolated final class AyonClient: Sendable {
    let baseURL: URL
    let token: String
    private let onUnauthorized: @Sendable () -> Void
    private let session: URLSession
    private let imageSession: URLSession

    init(baseURL: URL, token: String, onUnauthorized: @escaping @Sendable () -> Void) {
        self.baseURL = baseURL
        self.token = token
        self.onUnauthorized = onUnauthorized

        let redirects = RedirectHandler(baseURL: baseURL, token: token)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config, delegate: redirects, delegateQueue: nil)

        // Images are kept in memory only. Videos are too large for that, see `VideoCache`.
        let imageConfig = URLSessionConfiguration.ephemeral
        imageConfig.httpMaximumConnectionsPerHost = 8
        imageConfig.timeoutIntervalForRequest = 60
        imageSession = URLSession(configuration: imageConfig, delegate: redirects, delegateQueue: nil)
    }

    deinit {
        // Only here, because starting a request on an invalidated session crashes,
        // and screens may still do that right after a logout.
        session.finishTasksAndInvalidate()
        imageSession.finishTasksAndInvalidate()
    }

    // MARK: Login

    /// Returns the first candidate that answers like an AYON server, preferring earlier ones.
    @concurrent
    static func findServer(_ candidates: [URL]) async throws -> URL {
        let server: URL? = await withTaskGroup(of: (index: Int, server: URL?)?.self) { group in
            for (index, url) in candidates.enumerated() {
                group.addTask { (index, await ayonServer(at: url)) }
            }
            var results: [Int: URL?] = [:]
            defer { group.cancelAll() }
            while let next = await group.next() {
                // The grace period is over.
                guard let next else { break }
                results[next.index] = .some(next.server)
                if let first = candidates.indices.first(where: { results[$0] != .some(nil) }), let server = results[first] {
                    return server
                }
                if next.server != nil {
                    // Some networks drop HTTPS requests silently, so do not wait for the full timeout.
                    group.addTask {
                        try? await Task.sleep(for: .seconds(2))
                        return nil
                    }
                }
            }
            return candidates.indices.lazy.compactMap { results[$0] ?? nil }.first
        }
        guard let server else { throw AyonError.unreachable }
        return server
    }

    /// The address to use for the server, or nil when no AYON server answers.
    private static func ayonServer(at url: URL) async -> URL? {
        struct Info: Decodable { let version: String }
        var request = URLRequest(url: url.appending(path: "api/info"))
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (try? JSONDecoder().decode(Info.self, from: data)) != nil
        else { return nil }
        return ServerAddress.encrypted(url, answeredBy: response.url)
    }

    @concurrent
    static func login(baseURL: URL, name: String, password: String) async throws -> LoginResponse {
        var request = URLRequest(url: baseURL.appending(path: "api/auth/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["name": name, "password": password])
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        try check(response, data)
        return try JSONDecoder().decode(LoginResponse.self, from: data)
    }

    @concurrent
    func logout() async {
        var request = request("api/auth/logout")
        request.httpMethod = "POST"
        _ = try? await session.data(for: request)
    }

    /// Why the login no longer works, or nil when it does or AYON cannot be reached.
    @concurrent
    func sessionProblem() async -> AyonError? {
        do {
            let (data, response) = try await session.data(for: request("api/users/me"))
            try Self.check(response, data)
        } catch let error as AyonError {
            if case .unauthorized = error { return error }
        } catch {}
        return nil
    }

    /// Who is logged in.
    func user() async throws -> Artist {
        struct User: Decodable {
            struct Attributes: Decodable { let fullName: String? }
            let name: String
            let attrib: Attributes?
        }
        let user: User = try await get("api/users/me")
        return Artist(name: user.name, fullName: user.attrib?.fullName)
    }

    func currentUser() async throws -> CurrentUser { try await get("api/users/me") }

    // MARK: Browsing

    /// All projects the user may see, also the archived ones.
    func projects() async throws -> [Project] {
        let response: ProjectList = try await get("api/projects")
        return response.projects
    }

    @concurrent
    func folderTree(project: String) async throws -> FolderTree {
        let response: FolderList = try await get("api/projects/\(project)/folders")
        return FolderTree(response.folders)
    }

    /// The looks an admin has given to the statuses and types of a project.
    func anatomy(
        project: String
    ) async throws -> (statuses: [Status], folderTypes: [EntityType], taskTypes: [EntityType]) {
        struct Response: Decodable {
            struct Project: Decodable { let statuses: [Status]; let folderTypes: [EntityType]; let taskTypes: [EntityType] }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query Anatomy($project: String!) {
              project(name: $project) {
                statuses { name color scope state } folderTypes { name icon color } taskTypes { name icon color }
              }
            }
            """,
            variables: Variables(project: project)
        )
        return (response.project.statuses, response.project.folderTypes, response.project.taskTypes)
    }

    /// Products in a folder and everything below it, with the most recently published version first.
    /// Limited to products whose newest version was made in a task of one of the types, unless there are none.
    func products(
        project: String, folderID: String?, search: String, taskTypes: Set<String>, after: String?
    ) async throws -> ProductPage {
        try await products(Variables(
            project: project, folderIds: folderID.map { [$0] }, search: search.isEmpty ? nil : search, after: after,
            taskFilter: taskTypes.isEmpty ? nil : Self.filter(taskTypes: taskTypes)))
    }

    /// AYON takes its filters as JSON in a string.
    static func filter(taskTypes: Set<String>) -> String? {
        struct Filter: Encodable {
            struct Condition: Encodable { let key = "task_type"; let `operator` = "in"; let value: [String] }
            let conditions: [Condition]
        }
        let data = try? JSONEncoder().encode(Filter(conditions: [.init(value: taskTypes.sorted())]))
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    func product(project: String, id: String) async throws -> Product? {
        try await products(Variables(project: project, productIds: [id])).products.first
    }

    /// A version with its product, as GraphQL sends it.
    private struct VersionNode: Decodable {
        struct Parent: Decodable { let id: String; let name: String; let productType: String; let active: Bool? }
        let id: String
        let name: String
        let status: String
        let hasReviewables: Bool
        let updatedAt: String?
        /// The folders and the product.
        let parents: [String]
        let product: Parent

        static let fields = "id name status hasReviewables updatedAt parents product { id name productType active }"

        var value: Product {
            Product(
                id: product.id, name: product.name, productType: product.productType, parents: parents.dropLast(),
                latestVersion: Product.Version(
                    id: id, name: name, status: status, hasReviewables: hasReviewables, updatedAt: updatedAt))
        }
    }

    private struct PageInfo: Decodable {
        let hasNextPage: Bool
        let endCursor: String?

        var nextCursor: String? { hasNextPage ? endCursor : nil }
    }

    private struct Page<Node: Decodable>: Decodable {
        struct Edge: Decodable { let node: Node }
        let pageInfo: PageInfo
        let edges: [Edge]

        var nextCursor: String? { pageInfo.nextCursor }
    }

    private func products(_ variables: Variables) async throws -> ProductPage {
        struct Response: Decodable {
            struct Project: Decodable { let versions: Page<VersionNode> }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query Products($project: String!, $folderIds: [String!], $search: String, $after: String, $productIds: [String!],
                           $taskFilter: String) {
              project(name: $project) {
                versions(productIds: $productIds, taskFilter: $taskFilter, folderIds: $folderIds, includeFolderChildren: true, search: $search,
                         featuredOnly: ["latest"], first: 60, after: $after, sortBy: ["-createdAt"]) {
                  pageInfo { hasNextPage endCursor }
                  edges { node { \(VersionNode.fields) } }
                }
              }
            }
            """,
            variables: variables
        )
        let page = response.project.versions
        return ProductPage(
            products: page.edges.map(\.node).filter { $0.product.active ?? true }.map(\.value),
            nextCursor: page.nextCursor)
    }

    /// The lists that contain versions, newest first.
    func lists(project: String) async throws -> [ReviewList] {
        struct Response: Decodable {
            struct Project: Decodable { let entityLists: Page<ReviewList> }
            let project: Project
        }
        var lists: [ReviewList] = []
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query Lists($project: String!, $after: String) {
                  project(name: $project) {
                    entityLists(first: 200, after: $after, sortBy: ["-createdAt"]) {
                      pageInfo { hasNextPage endCursor }
                      edges { node { id label entityType entityListType active count accessLevel } }
                    }
                  }
                }
                """,
                variables: Variables(project: project, after: after)
            )
            let page = response.project.entityLists
            lists += page.edges.map(\.node).filter { $0.entityType == "version" && $0.active }
            after = page.nextCursor
        } while after != nil
        return lists
    }

    /// What is in a list, as GraphQL sends it.
    private struct ListItems: Decodable {
        struct Edge: Decodable {
            let id: String
            /// Missing when the user may not see the version.
            let node: VersionNode?
        }
        let pageInfo: PageInfo
        let edges: [Edge]

        var places: [ListPlace] {
            edges.compactMap { edge in edge.node.map { ListPlace(id: edge.id, product: $0.value) } }
        }
    }

    /// The versions in all lists, for the search. A few lists at a time, so no request takes the server long.
    func versionsByList(project: String) async throws -> [String: [ListPlace]] {
        struct List: Decodable { let id: String; let active: Bool; let items: ListItems }
        struct Response: Decodable {
            struct Project: Decodable { let entityLists: Page<List> }
            let project: Project
        }
        var versions: [String: [ListPlace]] = [:]
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query ListsVersions($project: String!, $after: String, $listFilter: String) {
                  project(name: $project) {
                    entityLists(first: 20, after: $after, sortBy: ["-createdAt"], filter: $listFilter) {
                      pageInfo { hasNextPage endCursor }
                      edges {
                        node {
                          id active
                          items(first: 200, sortBy: ["position"]) {
                            pageInfo { hasNextPage endCursor }
                            edges { id node { ... on VersionNode { \(VersionNode.fields) } } }
                          }
                        }
                      }
                    }
                  }
                }
                """,
                variables: Variables(
                    project: project, after: after, listFilter: Self.filter("entity_type", is: "version"))
            )
            let page = response.project.entityLists
            for list in page.edges.map(\.node) where list.active {
                versions[list.id] = list.items.pageInfo.hasNextPage
                    ? try await self.versions(project: project, listID: list.id)
                    : list.items.places
            }
            after = page.nextCursor
        } while after != nil
        return versions
    }

    /// The lists a version can be in, newest first, with its entries in them.
    func listChoices(project: String, versionID: String) async throws -> [ListChoice] {
        struct Response: Decodable {
            struct Project: Decodable { let entityLists: Page<ListChoice> }
            let project: Project
        }
        var choices: [ListChoice] = []
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query ListChoices($project: String!, $after: String, $listFilter: String, $itemFilter: String) {
                  project(name: $project) {
                    entityLists(first: 200, after: $after, sortBy: ["-createdAt"], filter: $listFilter) {
                      pageInfo { hasNextPage endCursor }
                      edges {
                        node {
                          id label entityType entityListType active count accessLevel
                          items(first: 100, filter: $itemFilter) { edges { id } }
                        }
                      }
                    }
                  }
                }
                """,
                variables: Variables(
                    project: project, after: after, listFilter: Self.filter("entity_type", is: "version"),
                    itemFilter: Self.filter("entity_id", is: versionID))
            )
            let page = response.project.entityLists
            choices += page.edges.map(\.node).filter(\.list.active)
            after = page.nextCursor
        } while after != nil
        return choices
    }

    /// Only for values without quotes, such as IDs.
    private static func filter(_ key: String, is value: String) -> String {
        #"{"conditions": [{"key": "\#(key)", "operator": "eq", "value": "\#(value)"}]}"#
    }

    private struct ListEntry: Encodable, Sendable { let id: String; let entityId: String }

    @concurrent
    func add(_ entry: String, versionID: String, toList list: String, project: String) async throws {
        try await write(
            "POST", "api/projects/\(project)/lists/\(list)/items", ListEntry(id: entry, entityId: versionID))
    }

    @concurrent
    func remove(_ entries: [String], fromList list: String, project: String) async throws {
        struct Body: Encodable {
            struct Entry: Encodable { let id: String }
            let mode = "delete"
            let items: [Entry]
        }
        try await write("PATCH", "api/projects/\(project)/lists/\(list)/items", Body(items: entries.map { .init(id: $0) }))
    }

    /// Everything needed to put an entry of a list back after it was removed.
    @concurrent
    func removedEntry(_ entry: String, ofList list: String, project: String) async throws -> RemovedEntry {
        let items = try await entries(ofList: list, project: project)
        guard let removed = RemovedEntry(entry, in: items) else {
            throw AyonError.server("The version is no longer in the list.")
        }
        return removed
    }

    /// Puts an entry back into its place, also when the list has changed since.
    @concurrent
    func restore(_ entry: RemovedEntry, toList list: String, project: String) async throws {
        let ids = try await entries(ofList: list, project: project).compactMap { $0["id"] as? String }
        guard !ids.contains(entry.id) else { return }
        var request = request("api/projects/\(project)/lists/\(list)/items")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try entry.body(position: entry.position(in: ids))
        _ = try await send(request, with: session)
    }

    /// All entries of a list in its order, also those of versions the user may not see.
    private func entries(ofList list: String, project: String) async throws -> [[String: Any]] {
        let data = try await send(request("api/projects/\(project)/lists/\(list)"), with: session)
        let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return response?["items"] as? [[String: Any]] ?? []
    }

    @concurrent
    func renameList(_ list: String, to label: String, project: String) async throws {
        try await write("PATCH", "api/projects/\(project)/lists/\(list)", ["label": label])
    }

    /// Creates a list with one version in it.
    @concurrent
    func createList(_ label: String, id: String, entry: String, versionID: String, project: String) async throws {
        struct Body: Encodable {
            let id: String
            let label: String
            let entityType = "version"
            let entityListType = "generic"
            let items: [ListEntry]
        }
        try await write(
            "POST", "api/projects/\(project)/lists",
            Body(id: id, label: label, items: [ListEntry(id: entry, entityId: versionID)]))
    }

    /// The versions in a list, in its order, without the ones the user may not see.
    func versions(project: String, listID: String) async throws -> [ListPlace] {
        struct Response: Decodable {
            struct Project: Decodable { let entityList: List }
            struct List: Decodable { let items: ListItems }
            let project: Project
        }
        var versions: [ListPlace] = []
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query ListVersions($project: String!, $list: String!, $after: String) {
                  project(name: $project) {
                    entityList(id: $list) {
                      items(first: 200, after: $after, sortBy: ["position"]) {
                        pageInfo { hasNextPage endCursor }
                        edges { id node { ... on VersionNode { \(VersionNode.fields) } } }
                      }
                    }
                  }
                }
                """,
                variables: Variables(project: project, after: after, list: listID)
            )
            let page = response.project.entityList.items
            versions += page.places
            after = page.pageInfo.nextCursor
        } while after != nil
        return versions
    }

    /// Every version of a product, newest first, with its reviewables.
    func versions(project: String, productID: String) async throws -> [ReviewVersion] {
        let versions: [ReviewVersion] = try await get("api/projects/\(project)/products/\(productID)/reviewables")
        return versions.sorted { $0.sortKey > $1.sortKey }
    }

    /// Who published the versions of a product, when, for which task and with which words, by version.
    func versionDetails(project: String, productID: String) async throws -> [String: VersionDetails] {
        struct Response: Decodable {
            struct Project: Decodable { let versions: Page<Node> }
            struct Node: Decodable {
                struct Task: Decodable { let name: String }
                let id: String
                let author: String?
                let createdAt: String?
                let allAttrib: String?
                let task: Task?
            }
            let project: Project
        }
        /// Servers can have other attributes, so these may be missing.
        struct Attributes: Decodable { let comment: String?; let description: String? }
        let response: Response = try await graphQL(
            """
            query VersionDetails($project: String!, $productIds: [String!]) {
              project(name: $project) {
                versions(productIds: $productIds, first: 500) {
                  pageInfo { hasNextPage endCursor }
                  edges { node { id author createdAt allAttrib task { name } } }
                }
              }
            }
            """,
            variables: Variables(project: project, productIds: [productID])
        )
        let nodes = response.project.versions.edges.map(\.node)
        return Dictionary(nodes.map { node in
            let attributes = node.allAttrib.flatMap { try? JSONDecoder().decode(Attributes.self, from: Data($0.utf8)) }
            let note = [attributes?.comment, attributes?.description].lazy
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            return (node.id, VersionDetails(
                author: node.author, createdAt: AyonDate.parse(node.createdAt), task: node.task?.name, note: note))
        }) { $1 }
    }

    @concurrent
    func setStatus(_ status: String, project: String, versionID: String) async throws {
        try await write("PATCH", "api/projects/\(project)/versions/\(versionID)", ["status": status])
    }

    func representations(project: String, versionID: String) async throws -> [Representation] {
        struct Response: Decodable {
            struct Project: Decodable { let version: Version }
            struct Version: Decodable { let representations: Representations }
            struct Representations: Decodable {
                struct Edge: Decodable { let node: Representation }
                let edges: [Edge]
            }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query Representations($project: String!, $version: String!) {
              project(name: $project) {
                version(id: $version) {
                  representations(first: 500) { edges { node { id name fileCount } } }
                }
              }
            }
            """,
            variables: Variables(project: project, version: versionID)
        )
        return response.project.version.representations.edges.map(\.node)
    }

    /// The comments on a version, newest first.
    func comments(project: String, versionID: String) async throws -> [Comment] {
        struct Response: Decodable {
            struct Project: Decodable { let version: Version }
            struct Version: Decodable { let activities: Activities }
            struct Activities: Decodable {
                struct Edge: Decodable { let node: Comment }
                let edges: [Edge]
            }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query Comments($project: String!, $version: String!) {
              project(name: $project) {
                version(id: $version) {
                  activities(last: 100, activityTypes: ["comment"], referenceTypes: ["origin"]) {
                    edges { node { activityId body createdAt activityData files { id name mime } author { name attrib { fullName } } } }
                  }
                }
              }
            }
            """,
            variables: Variables(project: project, version: versionID)
        )
        return response.project.version.activities.edges.map(\.node).sorted { $0.createdAt > $1.createdAt }
    }

    @concurrent
    func addComment(
        _ text: String, files: [String], details: CommentDetails, project: String, versionID: String
    ) async throws {
        struct Body: Encodable {
            let activityType = "comment"
            let body: String
            let files: [String]?
            let data: CommentDetails?
        }
        try await write(
            "POST", "api/projects/\(project)/version/\(versionID)/activities",
            Body(body: text, files: files.isEmpty ? nil : files, data: details.isEmpty ? nil : details))
    }

    /// Only the text. Files, drawings and frames stay as they are.
    @concurrent
    func editComment(_ id: String, text: String, project: String) async throws {
        try await write("PATCH", "api/projects/\(project)/activities/\(id)", ["body": text])
    }

    /// Ties a comment and its drawings to frames, the way the web app does. The frames count from 1.
    struct CommentDetails: Encodable, Sendable {
        struct Annotation: Encodable, Sendable {
            let id = UUID().uuidString.lowercased()
            /// The files with the whole picture and with only the lines.
            let composite: String
            let transparent: String
            let range: [Int]
        }

        var startFrame: Int?
        var endFrame: Int?
        var annotations: [Annotation]?

        var isEmpty: Bool { startFrame == nil && annotations == nil }
    }

    /// Uploads an image for a comment and returns its id.
    @concurrent
    func uploadAttachment(_ image: PublishFile, project: String) async throws -> String {
        let data = try await upload(
            image.url, name: Self.headerName(image.name), mimeType: image.mimeType, to: "api/projects/\(project)/files",
            progress: Progress())
        return try JSONDecoder().decode(Created.self, from: data).id
    }

    /// A file name without what cannot be in a header.
    static func headerName(_ name: String) -> String {
        let clean = String(name.unicodeScalars.filter { (0x20..<0x7F).contains($0.value) && $0 != "\"" })
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty || clean.hasPrefix(".") ? "image" + clean : clean
    }

    // MARK: News

    /// What others did in a project between two dates, as far as it concerns the user. `assigned` has the last time
    /// tasks were given to them, as far as known.
    func news(project: String, user: String, from: Date, to: Date?, assigned: [String: Date]) async throws -> NewsPage {
        /// More are left for the next page.
        let limit = 300
        var dates: [NewsFilter.Condition] = [.init(key: "created_at", operator: "gt", value: .text(Self.text(from)))]
        if let to { dates.append(.init(key: "created_at", operator: "lte", value: .text(Self.text(to)))) }
        func filter(_ conditions: NewsFilter.Condition...) throws -> String {
            String(decoding: try JSONEncoder().encode(NewsFilter(conditions: dates + conditions)), as: UTF8.self)
        }
        let versionFilter = try filter(.init(key: "author", operator: "ne", value: .text(user)))
        let commentFilter = try filter(
            .init(key: "activity_type", operator: "eq", value: .text("comment")),
            .init(key: "entity_type", operator: "eq", value: .text("version")),
            .init(key: "activity_data/author", operator: "ne", value: .text(user)))
        // Also what the user took or gave away, because it tells since when a task is theirs.
        let assignmentFilter = try filter(
            .init(key: "activity_type", operator: "in", value: .list(["assignee.add", "assignee.remove"])),
            .init(key: "entity_type", operator: "eq", value: .text("task")),
            .init(key: "activity_data/assignee", operator: "eq", value: .text(user)))

        async let newVersions = newVersions(project: project, filter: versionFilter, limit: limit)
        async let newComments = activities(project: project, filter: commentFilter, limit: limit)
        async let assignments = activities(project: project, filter: assignmentFilter, limit: limit)
        async let current = createdTasks(project: project, user: user)
        let (added, mine) = try await (assignments, current)
        let tasks = Set(mine.map(\.work.id)).union(added.map(\.entityId))
        var changes: [ActivityNode] = []
        if !tasks.isEmpty {
            changes = try await activities(project: project, filter: try filter(
                .init(key: "activity_type", operator: "eq", value: .text("status.change")),
                .init(key: "entity_id", operator: "in", value: .list(tasks.sorted())),
                .init(key: "activity_data/author", operator: "ne", value: .text(user))), limit: limit)
        }
        let (versions, comments) = try await (newVersions, newComments)

        // Where the oldest one is when there are more. Nothing before it is complete.
        let reached = ([
            versions.count < limit ? nil : versions.compactMap(\.date).min(),
        ] + [comments, added, changes].map { $0.count < limit ? nil : $0.compactMap(\.date).min() })
            .compactMap(\.self).max() ?? from

        var products = Dictionary(versions.map { ($0.version.id, $0) }) { $1 }
        let missing = Set(comments.map(\.entityId)).subtracting(products.keys)
        if !missing.isEmpty {
            for version in try await self.versions(project: project, ids: Array(missing)) { products[version.version.id] = version }
        }
        let versionNews = versions.compactMap { version -> NewsItem? in
            // Hero versions repeat another one.
            guard version.number >= 0, version.version.product.active ?? true, let date = version.date else { return nil }
            return NewsItem(
                id: version.version.id, change: .version, subject: .version(version.version.value), date: date,
                author: version.author)
        }
        let commentNews = comments.compactMap { node -> NewsItem? in
            guard let version = products[node.entityId]?.version, version.product.active ?? true else { return nil }
            return node.item(.comment(String(node.comment.text.characters)), about: .version(version.value))
        }
        var assigned = assigned
        let taskNews = NewsItem.tasks(
            assignments: added.compactMap { node in
                node.work.flatMap { node.item(node.activityType == "assignee.add" ? .added : .removed, about: .task($0)) }
            },
            statuses: changes.compactMap { node in
                guard let work = node.work, let status = node.details?.newValue else { return nil }
                return node.item(.status(from: node.details?.oldValue, to: status), about: .task(work))
            },
            mine: mine.filter { task in to.map { task.date <= $0 } ?? true }, user: user, since: from, assigned: &assigned)
        return NewsPage(
            items: (versionNews + commentNews + taskNews).filter { $0.date >= reached }, reached: reached, assigned: assigned)
    }

    private static func text(_ date: Date) -> String {
        // AYON cannot read dates before the year 1.
        max(date, Date(timeIntervalSince1970: 0)).formatted(.iso8601)
    }

    private struct NewsFilter: Encodable {
        enum Value: Encodable {
            case text(String), list([String])

            func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .text(let text): try container.encode(text)
                case .list(let list): try container.encode(list)
                }
            }
        }

        struct Condition: Encodable { let key: String; let `operator`: String; let value: Value }
        let conditions: [Condition]
    }

    /// A version with what only the news need.
    private struct NewVersion: Decodable {
        let version: VersionNode
        let number: Int
        let author: String?
        let date: Date?

        private enum Keys: String, CodingKey { case version, author, createdAt }
        static let fields = VersionNode.fields + " version author createdAt"

        init(from decoder: any Decoder) throws {
            version = try VersionNode(from: decoder)
            let values = try decoder.container(keyedBy: Keys.self)
            number = try values.decode(Int.self, forKey: .version)
            author = try values.decodeIfPresent(String.self, forKey: .author)
            date = AyonDate.parse(try values.decode(String.self, forKey: .createdAt))
        }
    }

    /// Something in AYON's activity feed.
    private struct ActivityNode: Decodable {
        struct Origin: Decodable { let id: String; let name: String?; let label: String?; let subtype: String?; let type: String? }
        struct Details: Decodable { let oldValue: String?; let newValue: String? }

        let comment: Comment
        let activityType: String
        let entityId: String
        let origin: Origin?
        let parents: [Origin]

        private enum Keys: String, CodingKey { case activityType, entityId, origin, parents }
        static let fields = """
            activityId activityType entityId createdAt body activityData files { id name mime } \
            author { name attrib { fullName } } origin { id name label subtype type } parents { id name label subtype type }
            """

        init(from decoder: any Decoder) throws {
            comment = try Comment(from: decoder)
            let values = try decoder.container(keyedBy: Keys.self)
            activityType = try values.decode(String.self, forKey: .activityType)
            entityId = try values.decode(String.self, forKey: .entityId)
            origin = try values.decodeIfPresent(Origin.self, forKey: .origin)
            parents = try values.decodeIfPresent([Origin].self, forKey: .parents) ?? []
        }

        var date: Date? { AyonDate.parse(comment.createdAt) }
        var details: Details? { comment.activityData.flatMap { try? JSONDecoder().decode(Details.self, from: Data($0.utf8)) } }

        /// The task it is about.
        var work: NewsItem.Work? {
            guard let origin, let folder = parents.last(where: { $0.type == "folder" }) else { return nil }
            return .init(
                id: entityId, title: origin.label.nonEmpty ?? origin.name ?? "", type: origin.subtype ?? "",
                folderID: folder.id, folder: folder.label.nonEmpty ?? folder.name ?? "")
        }

        func item(_ change: NewsItem.Change, about subject: NewsItem.Subject) -> NewsItem? {
            date.map {
                NewsItem(
                    id: comment.id, change: change, subject: subject, date: $0, author: comment.author?.name,
                    authorName: (comment.author?.attrib?.fullName).nonEmpty)
            }
        }
    }

    private func newVersions(project: String, filter: String, limit: Int) async throws -> [NewVersion] {
        struct Response: Decodable {
            struct Project: Decodable { let versions: Page<NewVersion> }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query NewVersions($project: String!, $filter: String) {
              project(name: $project) {
                versions(first: \(limit), sortBy: ["-createdAt"], filter: $filter) {
                  pageInfo { hasNextPage endCursor }
                  edges { node { \(NewVersion.fields) } }
                }
              }
            }
            """,
            variables: Variables(project: project, filter: filter))
        return response.project.versions.edges.map(\.node)
    }

    private func versions(project: String, ids: [String]) async throws -> [NewVersion] {
        struct Response: Decodable {
            struct Project: Decodable { let versions: Page<NewVersion> }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query CommentedVersions($project: String!, $versionIds: [String!]) {
              project(name: $project) {
                versions(ids: $versionIds, first: 1000) {
                  pageInfo { hasNextPage endCursor }
                  edges { node { \(NewVersion.fields) } }
                }
              }
            }
            """,
            variables: Variables(project: project, versionIds: ids))
        return response.project.versions.edges.map(\.node)
    }

    /// The last ones that match.
    private func activities(project: String, filter: String, limit: Int) async throws -> [ActivityNode] {
        struct Response: Decodable {
            struct Edge: Decodable { let node: ActivityNode }
            struct Activities: Decodable { let edges: [Edge] }
            struct Project: Decodable { let activities: Activities }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query News($project: String!, $filter: String) {
              project(name: $project) {
                activities(last: \(limit), referenceTypes: ["origin"], filter: $filter) {
                  edges { node { \(ActivityNode.fields) } }
                }
              }
            }
            """,
            variables: Variables(project: project, filter: filter))
        return response.project.activities.edges.map(\.node)
    }

    /// The newest tasks of the user, with who created them.
    private func createdTasks(project: String, user: String) async throws -> [NewsItem.CreatedTask] {
        struct Node: Decodable {
            struct Folder: Decodable { let name: String; let label: String? }
            let id: String
            let name: String
            let label: String?
            let taskType: String
            let folderId: String
            let folder: Folder
            let createdAt: String
            let createdBy: String?
            let active: Bool?
        }
        struct Response: Decodable {
            struct Project: Decodable { let tasks: Page<Node> }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query MyTasks($project: String!, $assignees: [String!]) {
              project(name: $project) {
                tasks(assigneesAny: $assignees, first: 1000, sortBy: ["-createdAt"]) {
                  pageInfo { hasNextPage endCursor }
                  edges { node { id name label taskType folderId folder { name label } createdAt createdBy active } }
                }
              }
            }
            """,
            variables: Variables(project: project, assignees: [user]))
        return response.project.tasks.edges.map(\.node).filter { $0.active ?? true }.compactMap { node in
            AyonDate.parse(node.createdAt).map { date in
                .init(
                    work: .init(
                        id: node.id, title: node.label.nonEmpty ?? node.name, type: node.taskType, folderID: node.folderId,
                        folder: node.folder.label.nonEmpty ?? node.folder.name),
                    date: date, author: node.createdBy)
            }
        }
    }

    // MARK: Tasks

    /// The active tasks in a folder and everything below it, or in the whole project, by name.
    func tasks(project: String, folderID: String?) async throws -> [ProjectTask] {
        struct Response: Decodable {
            struct Project: Decodable { let tasks: Page<ProjectTask> }
            let project: Project
        }
        var tasks: [ProjectTask] = []
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query Tasks($project: String!, $folderIds: [String!], $after: String) {
                  project(name: $project) {
                    tasks(folderIds: $folderIds, includeFolderChildren: true, first: 1000, after: $after, sortBy: ["name"]) {
                      pageInfo { hasNextPage endCursor }
                      edges { node { id name label taskType status assignees folderId active } }
                    }
                  }
                }
                """,
                variables: Variables(project: project, folderIds: folderID.map { [$0] }, after: after)
            )
            tasks += response.project.tasks.edges.map(\.node).filter { $0.active ?? true }
            after = response.project.tasks.nextCursor
        } while after != nil
        return tasks
    }

    /// Everyone with access to a project.
    func artists(project: String) async throws -> [Artist] {
        struct User: Decodable {
            struct Attrib: Decodable { let fullName: String? }
            let name: String
            let active: Bool
            let isService: Bool
            let isGuest: Bool
            let attrib: Attrib?
        }
        struct Users: Decodable { let users: Page<User> }
        var artists: [Artist] = []
        var after: String?
        repeat {
            let response: Users = try await graphQL(
                """
                query Artists($project: String!, $after: String) {
                  users(projectName: $project, first: 500, after: $after) {
                    pageInfo { hasNextPage endCursor }
                    edges { node { name active isService isGuest attrib { fullName } } }
                  }
                }
                """,
                variables: Variables(project: project, after: after)
            )
            artists += response.users.edges.map(\.node).filter { $0.active && !$0.isService && !$0.isGuest }
                .map { Artist(name: $0.name, fullName: $0.attrib?.fullName) }
            after = response.users.nextCursor
        } while after != nil
        return artists
    }

    /// How many tasks with one of the statuses each of the users has in the whole project.
    func taskCounts(project: String, statuses: [String], users: [String]) async throws -> [String: Int] {
        guard !users.isEmpty, !statuses.isEmpty else { return [:] }
        struct Assigned: Decodable { let assignees: [String]; let active: Bool? }
        struct Response: Decodable {
            struct Project: Decodable { let tasks: Page<Assigned> }
            let project: Project
        }
        var counts: [String: Int] = [:]
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query OpenTasks($project: String!, $statuses: [String!], $assignees: [String!], $after: String) {
                  project(name: $project) {
                    tasks(statuses: $statuses, assigneesAny: $assignees, first: 1000, after: $after) {
                      pageInfo { hasNextPage endCursor }
                      edges { node { assignees active } }
                    }
                  }
                }
                """,
                variables: Variables(project: project, after: after, statuses: statuses, assignees: users)
            )
            for task in response.project.tasks.edges.map(\.node) where task.active ?? true {
                for name in task.assignees { counts[name, default: 0] += 1 }
            }
            after = response.project.tasks.nextCursor
        } while after != nil
        return counts
    }

    /// What the user may do with the tasks of a project.
    func taskPermissions(project: String) async throws -> TaskPermissions {
        var permissions: TaskPermissions = try await get("api/users/me/permissions/\(project)")
        guard permissions.dependsOnAssignments else { return permissions }

        struct User: Decodable { let name: String }
        struct Assigned: Decodable {
            struct Folder: Decodable { let path: String }
            let folder: Folder
        }
        struct Response: Decodable {
            struct Project: Decodable { let tasks: Page<Assigned> }
            let project: Project
        }
        let user: User = try await get("api/users/me")
        var paths: Set<String> = []
        var after: String?
        repeat {
            let response: Response = try await graphQL(
                """
                query AssignedFolders($project: String!, $assignees: [String!], $after: String) {
                  project(name: $project) {
                    tasks(assigneesAny: $assignees, first: 1000, after: $after) {
                      pageInfo { hasNextPage endCursor }
                      edges { node { folder { path } } }
                    }
                  }
                }
                """,
                variables: Variables(project: project, after: after, assignees: [user.name])
            )
            paths.formUnion(response.project.tasks.edges.map(\.node.folder.path))
            after = response.project.tasks.nextCursor
        } while after != nil
        permissions.assignedPaths = Array(paths)
        return permissions
    }

    @concurrent
    func setStatus(_ status: String, project: String, taskID: String) async throws {
        try await write("PATCH", "api/projects/\(project)/tasks/\(taskID)", ["status": status])
    }

    @concurrent
    func assign(_ assignees: [String], project: String, taskID: String) async throws {
        try await write("PATCH", "api/projects/\(project)/tasks/\(taskID)", ["assignees": assignees])
    }

    @concurrent
    func createTask(
        _ name: String, type: String, status: String, assignees: [String], project: String, folderID: String
    ) async throws {
        struct Body: Encodable {
            let name: String; let taskType: String; let status: String; let assignees: [String]; let folderId: String
        }
        try await write(
            "POST", "api/projects/\(project)/tasks",
            Body(name: name, taskType: type, status: status, assignees: assignees, folderId: folderID))
    }

    // MARK: Publishing

    /// The tasks of a folder, and the names of the products right in it.
    func publishContext(project: String, folderID: String) async throws -> (tasks: [FolderTask], productNames: [String]) {
        struct Response: Decodable {
            struct List<Node: Decodable>: Decodable {
                struct Edge: Decodable { let node: Node }
                let edges: [Edge]
            }
            struct Product: Decodable { let name: String }
            struct Project: Decodable { let tasks: List<FolderTask>; let products: List<Product> }
            let project: Project
        }
        let response: Response = try await graphQL(
            """
            query PublishContext($project: String!, $folderIds: [String!]) {
              project(name: $project) {
                tasks(folderIds: $folderIds, first: 500) { edges { node { id name label taskType active } } }
                products(folderIds: $folderIds, first: 1000) { edges { node { name } } }
              }
            }
            """,
            variables: Variables(project: project, folderIds: [folderID])
        )
        return (response.project.tasks.edges.map(\.node), response.project.products.edges.map(\.node.name))
    }

    private struct Created: Decodable { let id: String }

    /// Returns the id of the new product.
    @concurrent
    func createProduct(_ name: String, type: String, project: String, folderID: String) async throws -> String {
        let data = try await write(
            "POST", "api/projects/\(project)/products",
            ["name": name, "folderId": folderID, "productType": type, "productBaseType": type])
        return try JSONDecoder().decode(Created.self, from: data).id
    }

    /// Returns the id of the new version.
    @concurrent
    func createVersion(_ number: Int, project: String, productID: String, taskID: String) async throws -> String {
        struct Body: Encodable { let version: Int; let productId: String; let taskId: String }
        let data = try await write(
            "POST", "api/projects/\(project)/versions", Body(version: number, productId: productID, taskId: taskID))
        return try JSONDecoder().decode(Created.self, from: data).id
    }

    /// `kind` is `products`, `versions`, `lists` or `activities`, which are comments. The versions in a list stay.
    @concurrent
    func delete(_ kind: String, id: String, project: String) async throws {
        var request = request("api/projects/\(project)/\(kind)/\(id)")
        request.httpMethod = "DELETE"
        _ = try await send(request, with: session)
    }

    /// Adds a video or image to a version. AYON also makes the thumbnail from it.
    @concurrent
    func uploadReviewable(
        _ file: URL, name: String, mimeType: String, project: String, versionID: String, progress: Progress
    ) async throws {
        try await upload(
            file, name: name, mimeType: mimeType, to: "api/projects/\(project)/versions/\(versionID)/reviewables",
            progress: progress)
    }

    @concurrent @discardableResult
    private func upload(
        _ file: URL, name: String, mimeType: String, to path: String, progress: Progress
    ) async throws -> Data {
        var request = request(path)
        request.httpMethod = "POST"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue(name, forHTTPHeaderField: "X-File-Name")
        // AYON only answers when it has looked through the whole file.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        let session = URLSession(
            configuration: config, delegate: RedirectHandler(baseURL: baseURL, token: token), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.upload(for: request, fromFile: file, delegate: UploadProgress(progress))
        do {
            try Self.check(response, data)
        } catch AyonError.unauthorized(let reason) {
            onUnauthorized()
            throw AyonError.unauthorized(reason)
        }
        return data
    }

    // MARK: Notifications

    /// The version of the notification addon in use, or nil when the server does not have it.
    func notificationAddonVersion() async throws -> String? {
        struct Response: Decodable {
            struct Addon: Decodable { let name: String; let productionVersion: String? }
            let addons: [Addon]
        }
        let response: Response = try await get("api/addons")
        return response.addons.first { $0.name == "ayon_mobile_review" }?.productionVersion
    }

    @concurrent
    func addDevice(_ token: String, environment: String, addonVersion: String) async throws {
        try await write(
            "POST", "api/addons/ayon_mobile_review/\(addonVersion)/devices", ["token": token, "environment": environment])
    }

    @concurrent
    func removeDevice(_ token: String, addonVersion: String) async throws {
        var request = request("api/addons/ayon_mobile_review/\(addonVersion)/devices/\(token)")
        request.httpMethod = "DELETE"
        _ = try await send(request, with: session)
    }

    // MARK: Media

    func fileURL(project: String, fileID: String) -> URL {
        baseURL.appending(path: "api/projects/\(project)/files/\(fileID)")
    }

    @concurrent
    func fileSize(project: String, fileID: String) async throws -> Int64 {
        struct Info: Decodable { let size: Int64 }
        let info: Info = try await get("api/projects/\(project)/files/\(fileID)/info")
        return info.size
    }

    func fileThumbnailURL(project: String, fileID: String) -> URL {
        fileURL(project: project, fileID: fileID).appending(path: "thumbnail")
    }

    func versionThumbnailURL(project: String, versionID: String, updatedAt: String?) -> URL {
        // The extra item only makes the cache notice a changed thumbnail.
        baseURL.appending(path: "api/projects/\(project)/versions/\(versionID)/thumbnail")
            .appending(queryItems: [URLQueryItem(name: "hash", value: updatedAt ?? "")])
    }

    func avatarURL(user: String) -> URL { baseURL.appending(path: "api/users/\(user)/avatar") }

    func projectThumbnailURL(_ project: Project) -> URL {
        baseURL.appending(path: "api/projects/\(project.name)/thumbnail")
            .appending(queryItems: [URLQueryItem(name: "hash", value: project.updatedAt ?? "")])
    }

    /// AVPlayer cannot send an Authorization header, so it signs in with the web app's cookie.
    var mediaCookies: [HTTPCookie] {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: "accessToken",
            .value: token,
            .domain: baseURL.host() ?? "",
            .path: "/",
        ]
        if baseURL.scheme == "https" { properties[.secure] = "TRUE" }
        return HTTPCookie(properties: properties).map { [$0] } ?? []
    }

    @concurrent
    func imageData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await send(request, with: imageSession)
    }

    /// Emptied when the app starts. Not earlier, because iOS may still be saving a file after the share sheet closes.
    static let downloads = URL.temporaryDirectory.appending(path: "Downloads")

    /// Also what iOS leaves behind of downloads that were cancelled.
    static func deleteTemporaryFiles() {
        let files = try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)
        for file in files ?? [] { try? FileManager.default.removeItem(at: file) }
    }

    /// Saves a file nobody asked for yet, in a folder of its own. `accept` decides once the size is known.
    /// Not a system download, because those leave their unfinished files behind when they are cancelled.
    @concurrent
    func store(
        _ reviewable: Reviewable, project: String, skipsMobileData: Bool, progress: Progress,
        accept: @escaping @MainActor @Sendable (Int) -> Bool
    ) async throws -> URL {
        var request = URLRequest(url: fileURL(project: project, fileID: reviewable.fileId))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.allowsConstrainedNetworkAccess = false
        request.allowsExpensiveNetworkAccess = !skipsMobileData
        let folder = Self.downloads.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: reviewable.downloadName)
        do {
            // Not readable while the phone is locked, except for a video that is already open.
            try Data().write(to: file, options: .completeFileProtectionUnlessOpen)
            let writer = FileWriter(try FileHandle(forWritingTo: file), progress: progress, accept: accept)
            let task = imageSession.dataTask(with: request)
            task.delegate = writer
            try await withTaskCancellationHandler {
                try await writer.run(task)
            } onCancel: {
                task.cancel()
            }
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Saves the original file to a temporary folder of its own.
    @concurrent
    func download(
        _ reviewable: Reviewable, project: String, onStart: @escaping @Sendable (Progress) -> Void
    ) async throws -> URL {
        var request = URLRequest(url: fileURL(project: project, fileID: reviewable.fileId))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (temporary, response) = try await imageSession.download(for: request, delegate: DownloadStart(onStart))
        do {
            try Self.check(response, Data())
        } catch AyonError.unauthorized(let reason) {
            onUnauthorized()
            throw AyonError.unauthorized(reason)
        }
        let folder = Self.downloads.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: reviewable.downloadName)
        try FileManager.default.moveItem(at: temporary, to: file)
        return file
    }

    // MARK: Requests

    private struct Variables: Encodable, Sendable {
        var project: String
        var folderIds: [String]?
        var search: String?
        var after: String?
        var productIds: [String]?
        var taskFilter: String?
        var version: String?
        var list: String?
        var statuses: [String]?
        var assignees: [String]?
        var listFilter: String?
        var itemFilter: String?
        var filter: String?
        var versionIds: [String]?
    }

    private struct GraphQLBody: Encodable { let query: String; let variables: Variables }
    private struct GraphQLData<Value: Decodable>: Decodable { let data: Value? }
    private struct GraphQLErrors: Decodable {
        struct Failure: Decodable { let message: String }
        let errors: [Failure]
    }

    private func request(_ path: String, query: [String: String] = [:]) -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    @concurrent
    private func get<T: Decodable & Sendable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: await send(request(path, query: query), with: session))
    }

    @concurrent @discardableResult
    private func write(_ method: String, _ path: String, _ body: some Encodable & Sendable) async throws -> Data {
        var request = request(path)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request, with: session)
    }

    @concurrent
    private func graphQL<T: Decodable>(_ query: String, variables: Variables) async throws -> sending T {
        var request = request("graphql")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(GraphQLBody(query: query, variables: variables))
        let data = try await send(request, with: session)

        // Checked first, because the data is incomplete when there are errors.
        if let message = try? JSONDecoder().decode(GraphQLErrors.self, from: data).errors.first?.message {
            throw AyonError.server(message)
        }
        guard let value = try JSONDecoder().decode(GraphQLData<T>.self, from: data).data else {
            throw AyonError.server("The server returned no data.")
        }
        return value
    }

    private func send(_ request: URLRequest, with session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        do {
            try Self.check(response, data)
        } catch AyonError.unauthorized(let reason) {
            onUnauthorized()
            throw AyonError.unauthorized(reason)
        }
        return data
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) else { return }
        struct Failure: Decodable { let detail: String }
        let detail = try? JSONDecoder().decode(Failure.self, from: data).detail
        if status == 401, response.url?.path().hasSuffix("/auth/login") != true { throw AyonError.unauthorized(detail) }
        throw AyonError.server(detail ?? "The server answered with error \(status).")
    }
}

/// Reports the progress of a download. Redirects still go to the session's `RedirectHandler`.
private nonisolated final class DownloadStart: NSObject, URLSessionTaskDelegate {
    private let onStart: @Sendable (Progress) -> Void

    init(_ onStart: @escaping @Sendable (Progress) -> Void) { self.onStart = onStart }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { onStart(task.progress) }
}

/// Reports the progress of an upload, which the task's own `Progress` does not.
private nonisolated final class UploadProgress: NSObject, URLSessionTaskDelegate {
    private let progress: Progress

    init(_ progress: Progress) { self.progress = progress }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        progress.totalUnitCount = totalBytesExpectedToSend
        progress.completedUnitCount = totalBytesSent
    }
}

/// Writes what arrives to a file. Redirects still go to the session's `RedirectHandler`.
/// The session calls it from one thread at a time.
private nonisolated final class FileWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: FileHandle
    private let progress: Progress
    private let accept: @MainActor @Sendable (Int) -> Bool
    private var continuation: CheckedContinuation<Void, any Error>?
    private var failure: (any Error)?

    init(_ file: FileHandle, progress: Progress, accept: @escaping @MainActor @Sendable (Int) -> Bool) {
        self.file = file
        self.progress = progress
        self.accept = accept
    }

    func run(_ task: URLSessionTask) async throws {
        try await withCheckedThrowingContinuation {
            continuation = $0
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        let size = response.expectedContentLength
        guard (response as? HTTPURLResponse)?.statusCode == 200, size > 0, await accept(Int(size)) else { return .cancel }
        progress.totalUnitCount = size
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try file.write(contentsOf: data)
            progress.completedUnitCount += Int64(data.count)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file.close()
        if let error = failure ?? error { continuation?.resume(throwing: error) } else { continuation?.resume() }
        continuation = nil
    }
}

/// AYON answers file requests with a redirect. Keep the token on the AYON server itself,
/// and never pass it on to the storage host a redirect may lead to.
private nonisolated final class RedirectHandler: NSObject, URLSessionTaskDelegate {
    private let baseURL: URL
    private let token: String

    init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        var request = newRequest
        let sameServer = request.url?.scheme == baseURL.scheme
            && request.url?.host() == baseURL.host()
            && request.url?.port == baseURL.port
        request.setValue(sameServer ? "Bearer \(token)" : nil, forHTTPHeaderField: "Authorization")
        completionHandler(request)
    }
}
