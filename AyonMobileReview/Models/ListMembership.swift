import Foundation
import Observation

/// A list that a version can be put in.
nonisolated struct ListChoice: Decodable, Identifiable, Sendable {
    let list: ReviewList
    /// The entries of the version in the list. The same version can have more than one.
    var entries: [String]
    var count: Int

    var id: String { list.id }
    var canChange: Bool { list.canChange }

    init(list: ReviewList, entries: [String], count: Int) {
        self.list = list
        self.entries = entries
        self.count = count
    }

    init(from decoder: any Decoder) throws {
        struct Items: Decodable {
            struct Edge: Decodable { let id: String }
            let edges: [Edge]
        }
        enum Key: CodingKey { case items }
        let values = try decoder.container(keyedBy: Key.self)
        list = try ReviewList(from: decoder)
        entries = try values.decode(Items.self, forKey: .items).edges.map(\.id)
        count = list.count
    }
}

/// The lists of a project, and which of them a version is in.
@Observable
final class ListMembership {
    let item: PlaylistItem
    private(set) var choices: [ListChoice]?
    private(set) var error: String?
    /// The lists that are being changed.
    private(set) var busy: Set<String> = []
    private(set) var hasChanged = false
    /// Why the last change did not work.
    var failure: String?

    private let client: AyonClient
    private var project: String { item.project.name }

    init(item: PlaylistItem, client: AyonClient) {
        self.item = item
        self.client = client
    }

    func load() async {
        error = nil
        do {
            choices = try await client.listChoices(project: project, versionID: item.id)
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
    }

    /// Adds the version to a list, or takes it out. Shows it at once, and takes it back when the server refuses it.
    func toggle(_ choice: ListChoice) async {
        guard choice.canChange, busy.insert(choice.id).inserted else { return }
        defer { busy.remove(choice.id) }
        do {
            if choice.entries.isEmpty {
                let entry = Self.newID()
                set(choice.id, entries: [entry], count: choice.count + 1)
                try await client.add(entry, versionID: item.id, toList: choice.id, project: project)
            } else {
                set(choice.id, entries: [], count: choice.count - choice.entries.count)
                try await client.remove(choice.entries, fromList: choice.id, project: project)
            }
            hasChanged = true
        } catch {
            set(choice.id, entries: choice.entries, count: choice.count)
            failure = error.localizedDescription
        }
    }

    /// Makes a list with the version in it. Returns whether it worked.
    func create(_ name: String) async -> Bool {
        let (id, entry) = (Self.newID(), Self.newID())
        do {
            try await client.createList(name, id: id, entry: entry, versionID: item.id, project: project)
        } catch {
            failure = error.localizedDescription
            return false
        }
        hasChanged = true
        let list = ReviewList(
            id: id, label: name, entityType: "version", entityListType: "generic", active: true, count: 1, accessLevel: 30)
        choices = [ListChoice(list: list, entries: [entry], count: 1)] + (choices ?? [])
        return true
    }

    private func set(_ id: String, entries: [String], count: Int) {
        guard let index = choices?.firstIndex(where: { $0.id == id }) else { return }
        choices?[index].entries = entries
        choices?[index].count = count
    }

    /// AYON writes its IDs without dashes and in lower case.
    nonisolated static func newID() -> String { UUID().uuidString.replacing("-", with: "").lowercased() }
}
