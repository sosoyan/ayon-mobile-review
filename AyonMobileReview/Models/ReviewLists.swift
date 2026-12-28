import Foundation
import Observation

/// A list of versions made in AYON, such as the dailies of a day.
nonisolated struct ReviewList: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    var label: String
    let entityType: String
    let entityListType: String
    let active: Bool
    let count: Int
    /// What the user may do with the list in AYON.
    let accessLevel: Int

    /// Whether the user may put versions in it and take them out.
    var canChange: Bool { accessLevel >= 20 }
    /// Whether the user may rename and delete it.
    var canManage: Bool { accessLevel >= 30 }

    /// The Material Symbol the web app shows for it.
    var icon: String { entityListType == "review-session" ? "subscriptions" : "layers" }
}

/// The lists of one project, newest first, and the versions in the open ones.
@Observable
final class ReviewLists {
    private(set) var lists: [ReviewList]?
    private(set) var error: String?
    private(set) var expanded: Set<String> = []
    /// By list, in the order of the list.
    private(set) var versions: [String: [ListPlace]] = [:]
    private(set) var failures: [String: String] = [:]
    private(set) var isLoadingAll = false
    /// What was taken out of a list last, for as long as that can be undone.
    private(set) var removal: Removal?
    /// Why the search only covers the names of the lists.
    private(set) var searchError: String?

    func load(_ store: ProjectStore) async {
        do {
            let result = try await store.client.lists(project: store.project.name)
            lists = result
            error = nil
            expanded.formIntersection(result.map(\.id))
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
        for id in expanded { await loadVersions(store, of: id) }
    }

    /// Shows the new name at once, and takes it back when the server refuses it. Returns why it did.
    func rename(_ list: ReviewList, to label: String, in store: ProjectStore) async -> String? {
        setLabel(label, of: list.id)
        do {
            try await store.client.renameList(list.id, to: label, project: store.project.name)
            // In case the lists were loaded in between.
            setLabel(label, of: list.id)
            return nil
        } catch {
            setLabel(list.label, of: list.id)
            return error.localizedDescription
        }
    }

    /// Returns why the server did not delete the list.
    func delete(_ list: ReviewList, in store: ProjectStore) async -> String? {
        do {
            try await store.client.delete("lists", id: list.id, project: store.project.name)
            lists?.removeAll { $0.id == list.id }
            expanded.remove(list.id)
            versions[list.id] = nil
            failures[list.id] = nil
            if removal?.listID == list.id { removal = nil }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Takes one entry out of a list. The version stays in AYON. Returns why the server refused it.
    func remove(_ place: ListPlace, from list: ReviewList, in store: ProjectStore) async -> String? {
        do {
            let entry = try await store.client.removedEntry(place.id, ofList: list.id, project: store.project.name)
            try await store.client.remove([place.id], fromList: list.id, project: store.project.name)
            versions[list.id]?.removeAll { $0.id == place.id }
            removal = Removal(listID: list.id, product: place.product, entry: entry)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Puts back what was removed last. Returns why the server refused it.
    func undoRemoval(in store: ProjectStore) async -> String? {
        guard let undone = removal else { return nil }
        removal = nil
        do {
            try await store.client.restore(undone.entry, toList: undone.listID, project: store.project.name)
        } catch {
            return error.localizedDescription
        }
        await loadVersions(store, of: undone.listID)
        return nil
    }

    func forgetRemoval() { removal = nil }

    private func setLabel(_ label: String, of id: String) {
        guard let index = lists?.firstIndex(where: { $0.id == id }) else { return }
        lists?[index].label = label
    }

    /// Loads the versions of all lists, so the search can find them.
    func loadAllVersions(_ store: ProjectStore) async {
        isLoadingAll = true
        defer { isLoadingAll = false }
        do {
            let result = try await store.client.versionsByList(project: store.project.name)
            store.updateStatuses(result.values.flatMap { $0.map(\.product.latestVersion) })
            versions.merge(result) { $1 }
            searchError = nil
        } catch {
            if !error.isCancellation { searchError = error.localizedDescription }
        }
    }

    func toggle(_ id: String) { expanded.formSymmetricDifference([id]) }

    func loadVersions(_ store: ProjectStore, of id: String) async {
        do {
            let result = try await store.client.versions(project: store.project.name, listID: id)
            store.updateStatuses(result.map(\.product.latestVersion))
            versions[id] = result
            failures[id] = nil
        } catch {
            if !error.isCancellation { failures[id] = error.localizedDescription }
        }
    }
}

/// A place in a list. AYON lists can contain the same version more than once.
nonisolated struct ListPlace: Identifiable, Sendable {
    /// Of the entry in the list, not of the version.
    let id: String
    let product: Product
}

/// A version that was taken out of a list.
nonisolated struct Removal: Identifiable, Sendable {
    let listID: String
    let product: Product
    let entry: RemovedEntry
    var id: String { entry.id }
}

/// An entry as it was in a list, with the label, attributes and tags it can have there.
nonisolated struct RemovedEntry: Sendable {
    let id: String
    private let content: Data
    /// The entries before it.
    private let earlier: [String]

    init?(_ id: String, in items: [[String: Any]]) {
        guard let index = items.firstIndex(where: { $0["id"] as? String == id }),
              let content = try? JSONSerialization.data(
                  withJSONObject: items[index].filter { ["id", "entityId", "label", "attrib", "data", "tags"].contains($0.key) })
        else { return nil }
        self.id = id
        self.content = content
        earlier = items[..<index].compactMap { $0["id"] as? String }
    }

    /// Right after the entry it followed, or an earlier one when that is gone too.
    func position(in ids: [String]) -> Int {
        earlier.reversed().lazy.compactMap { ids.firstIndex(of: $0) }.first.map { $0 + 1 } ?? 0
    }

    func body(position: Int) throws -> Data {
        var body = try JSONSerialization.jsonObject(with: content) as? [String: Any] ?? [:]
        body["position"] = position
        return try JSONSerialization.data(withJSONObject: body)
    }
}

extension Product {
    /// Whether all words are in the name, the folders or the version, like in AYON's own search.
    nonisolated func matches(_ search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace)
        return !words.isEmpty && words.allSatisfy { word in
            if name.localizedCaseInsensitiveContains(word) || latestVersion.name.localizedCaseInsensitiveContains(word)
                || parents.contains(where: { $0.localizedCaseInsensitiveContains(word) })
            {
                return true
            }
            // Finds v005 with v5 and 5.
            let digits = word.first?.lowercased() == "v" ? word.dropFirst() : word
            guard let number = Int(digits) else { return false }
            return Int(latestVersion.name.drop { !$0.isNumber }) == number
        }
    }
}
