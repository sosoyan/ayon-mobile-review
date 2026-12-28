import Foundation
import Network
import Observation

/// More about a version than its card shows.
nonisolated struct VersionDetails: Sendable {
    /// The name of a user.
    let author: String?
    let createdAt: Date?
    let task: String?
    /// What the artist wrote when publishing.
    let note: String?
}

/// A product in the feed, with its versions and what is known about them.
@Observable
final class FeedPost {
    private(set) var product: Product
    /// Those with something to show, from left to right like on the page of the product.
    private(set) var versions: [ReviewVersion]
    private(set) var details: [String: VersionDetails] = [:]
    /// The version on screen.
    var versionID: String
    /// By version, newest first.
    var comments: [String: [Comment]] = [:]
    private var isLoaded = false

    init(_ product: Product) {
        self.product = product
        versions = [ReviewVersion(product.latestVersion)]
        versionID = product.latestVersion.id
    }

    var version: ReviewVersion { versions.first { $0.id == versionID } ?? ReviewVersion(product.latestVersion) }

    /// The product as it is in the list now. A new version takes the place of the one that was the latest.
    func update(_ product: Product) {
        guard product.latestVersion.id != self.product.latestVersion.id else {
            self.product = product
            return
        }
        let followsLatest = versionID == versions.last?.id
        self.product = product
        isLoaded = false
        if followsLatest { showsLatest = true }
    }
    private var showsLatest = true

    func load(_ store: ProjectStore, orders: VersionOrders) async {
        guard !isLoaded else { return }
        if let known = store.versions[product.id], known.contains(where: { $0.id == product.latestVersion.id }) {
            show(orders.sorted(known, of: product.id))
        }
        async let details = try? store.client.versionDetails(project: store.project.name, productID: product.id)
        guard let result = try? await store.client.versions(project: store.project.name, productID: product.id) else { return }
        store.versions[product.id] = result
        store.updateStatuses(result.map { .init(id: $0.id, name: $0.name, status: $0.status, hasReviewables: true) })
        let known = await details
        if let known { self.details = known }
        show(orders.sorted(result, of: product.id))
        isLoaded = known != nil
    }

    /// `result` starts with the newest.
    func show(_ result: [ReviewVersion]) {
        let viewable = Array(result.filter { !$0.viewable.isEmpty }.reversed())
        guard !viewable.isEmpty else { return }
        if showsLatest || !viewable.contains(where: { $0.id == versionID }) {
            // The one on the card, or else the newest that has something to show, like on the page of the product.
            let latest = product.latestVersion.id
            versionID = viewable.contains { $0.id == latest } ? latest : viewable[viewable.count - 1].id
            showsLatest = false
        }
        versions = viewable
    }

    /// The product with the version on screen, for the playlist and lists.
    var shown: Product {
        let (version, latest) = (version, product.latestVersion)
        return Product(
            id: product.id, name: product.name, productType: product.productType, parents: product.parents,
            latestVersion: .init(
                id: version.id, name: version.name, status: version.status,
                hasReviewables: !version.viewable.isEmpty || version.id == latest.id && latest.hasReviewables,
                updatedAt: version.id == latest.id ? latest.updatedAt : nil))
    }
}

/// Knows which post is in the middle of the screen, and where the pictures are.
@Observable
final class FeedFocus {
    nonisolated struct Place: Equatable, Sendable {
        /// On the whole screen.
        let frame: CGRect
        /// From the middle of the feed to the middle of the picture.
        let distance: CGFloat
    }

    private(set) var productID: String? {
        didSet {
            // Several changes in a row count as one.
            if changed.timeIntervalSinceNow < -0.5 { settled = oldValue }
            changed = .now
        }
    }
    /// The one before the last change.
    @ObservationIgnored private var settled: String?
    @ObservationIgnored private var changed = Date.distantPast
    @ObservationIgnored private var places: [String: Place] = [:]
    @ObservationIgnored private var shown: Set<String> = []

    /// Where someone just played or swiped. That one counts until the feed scrolls again, even if it is not in the middle.
    @ObservationIgnored private var picked: (id: String, until: Date)?

    func pick(_ id: String) {
        // Until it has come closer to the middle.
        picked = (id, .now + 0.8)
        update()
    }

    /// Stays with the same one when the phone is turned, although others may have passed the middle while it turned.
    func keep() -> String? {
        guard let id = changed.timeIntervalSinceNow > -0.5 ? settled ?? productID : productID else { return nil }
        pick(id)
        return id
    }

    func move(_ id: String, to place: Place, at time: Date = .now) {
        places[id] = place
        if let picked, picked.until < time { self.picked = nil }
        update()
    }

    func appear(_ id: String) {
        shown.insert(id)
        update()
    }

    func disappear(_ id: String) {
        shown.remove(id)
        update()
    }

    /// Sideways swipes there go to other versions.
    func isPicture(at point: CGPoint) -> Bool { shown.contains { places[$0]?.frame.contains(point) == true } }

    private func update() {
        if let picked, shown.contains(picked.id) {
            if productID != picked.id { productID = picked.id }
            return
        }
        var nearest: String?
        var shortest = CGFloat.infinity
        for id in shown.sorted() {
            guard let place = places[id], place.distance < shortest else { continue }
            (nearest, shortest) = (id, place.distance)
        }
        // Coming back to the page, there is none for a moment.
        if let nearest, nearest != productID { productID = nearest }
    }
}

/// Whether the iPhone is on mobile data.
@Observable
final class MobileData {
    static let shared = MobileData()
    /// The name of the setting that keeps the feed from using it by itself.
    static let savesKey = "savesMobileData"

    private(set) var isUsed = false
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        isUsed = monitor.currentPath.isExpensive
        monitor.pathUpdateHandler = { path in
            let isUsed = path.isExpensive
            Task { @MainActor in
                if MobileData.shared.isUsed != isUsed { MobileData.shared.isUsed = isUsed }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}
