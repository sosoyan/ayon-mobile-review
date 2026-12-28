import Foundation

/// The orders someone gave the versions of products. They stay on the phone, and only until logout.
final class VersionOrders {
    /// The version IDs by product ID, from right to left in the row of thumbnails.
    private var orders: [String: [String]] { didSet { defaults.set(orders, forKey: Self.key) } }
    private let defaults: UserDefaults

    private static let key = "versionOrders"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        orders = defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
    }

    /// Versions that came later are at the front, which is the right end of the row.
    func sorted(_ newestFirst: [ReviewVersion], of productID: String) -> [ReviewVersion] {
        guard let order = orders[productID] else { return newestFirst }
        let known = Dictionary(newestFirst.map { ($0.id, $0) }) { $1 }
        let ids = Set(order)
        return newestFirst.filter { !ids.contains($0.id) } + order.compactMap { known[$0] }
    }

    /// Forgets the order when it is the usual one again.
    func save(_ ids: [String], of productID: String, newestFirst: [ReviewVersion]) {
        orders[productID] = ids == newestFirst.map(\.id) ? nil : ids
    }

    func removeAll() { orders = [:] }
}
