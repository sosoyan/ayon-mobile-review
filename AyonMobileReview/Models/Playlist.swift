import Foundation
import Observation

/// A version picked for the playlist.
nonisolated struct PlaylistItem: Codable, Hashable, Identifiable, Sendable {
    let project: Project
    /// With the picked version as its version.
    let product: Product

    var id: String { product.latestVersion.id }
}

/// The versions on the Playlist page. They stay on the phone, and only until logout.
@Observable
final class Playlist {
    private(set) var items: [PlaylistItem] { didSet { save() } }
    /// The IDs in the order the versions were added in.
    private var added: [String]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let server: String

    // The page was called Compare at first. What was picked then stays.
    private static let key = "compare"

    private struct Saved: Codable {
        let server: String
        let items: [PlaylistItem]
        /// Missing in what earlier versions of the app saved.
        let added: [String]?
    }

    init(server: URL, defaults: UserDefaults = .standard) {
        self.server = server.absoluteString
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        let items = saved?.server == server.absoluteString ? saved?.items ?? [] : []
        self.items = items
        added = saved?.added.flatMap { Set($0) == Set(items.map(\.id)) ? $0 : nil } ?? items.map(\.id)
    }

    func contains(_ id: String) -> Bool { items.contains { $0.id == id } }

    func add(_ item: PlaylistItem) { add([item]) }

    /// Leaves out those that are in it already.
    func add(_ new: [PlaylistItem]) {
        var known = Set(items.map(\.id))
        let missing = new.filter { known.insert($0.id).inserted }
        guard !missing.isEmpty else { return }
        added += missing.map(\.id)
        items += missing
    }

    func remove(_ id: String) { remove([id]) }

    func remove(_ ids: Set<String>) {
        added.removeAll(where: ids.contains)
        items.removeAll { ids.contains($0.id) }
    }

    func removeAll() {
        added = []
        items = []
    }

    var isReordered: Bool { items.map(\.id) != added }

    /// Goes back to the order the versions were added in.
    func resetOrder() { reorder(added) }

    func reorder(_ ids: [String]) {
        let known = Dictionary(items.map { ($0.id, $0) }) { $1 }
        let sorted = ids.compactMap { known[$0] }
        if sorted.count == items.count { items = sorted }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(Saved(server: server, items: items, added: added)), forKey: Self.key)
    }
}
