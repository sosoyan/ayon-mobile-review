import SwiftUI

/// The lists of a project, which open to show their versions.
struct ListsView: View {
    let store: ProjectStore
    let search: String
    /// Whether the versions are rows instead of cards. The lists themselves always are.
    let showsList: Bool
    let isSwiping: Bool
    let open: (Product) -> Void

    @Environment(Connection.self) private var connection
    /// Why a list was not added to the playlist.
    @State private var failure: String?
    /// The list that gets another name.
    @State private var renamed: ReviewList?
    @State private var newName = ""
    /// Why the server did not take the name.
    @State private var renameFailure: String?
    /// The list that is deleted after a confirmation.
    @State private var deleted: ReviewList?
    /// Why the server did not delete it.
    @State private var deleteFailure: String?
    /// Why the server did not take a version out of a list.
    @State private var removeFailure: String?
    /// The lists with found versions that were closed during this search.
    @State private var closed: Set<String> = []

    private var model: ReviewLists { store.reviewLists }
    /// A list on screen, with the versions the search found in it.
    private struct Row: Identifiable {
        let list: ReviewList
        let found: [ListPlace]
        var id: String { list.id }
    }

    private var rows: [Row] {
        (model.lists ?? []).compactMap { list in
            guard !search.isEmpty else { return Row(list: list, found: []) }
            let found = (model.versions[list.id] ?? []).filter { $0.product.matches(search) }
            guard !found.isEmpty || list.label.localizedCaseInsensitiveContains(search) else { return nil }
            return Row(list: list, found: found)
        }
    }

    /// Lists with found versions are open until they are tapped.
    private func isExpanded(_ row: Row) -> Bool {
        row.found.isEmpty ? model.expanded.contains(row.id) : !closed.contains(row.id)
    }

    var body: some View {
        let rows = rows
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    header(row)
                    if isExpanded(row) { content(row) }
                }
                if !search.isEmpty, !rows.isEmpty { searchState }
            }
            .padding(.horizontal, 12)
            .animation(.snappy, value: model.lists?.count)
            .settlesScroll()
        }
        .refreshable {
            await model.load(store)
            if !search.isEmpty { await model.loadAllVersions(store) }
        }
        .overlay {
            if rows.isEmpty {
                if let error = model.error {
                    LoadFailure(message: error) { await model.load(store) }
                } else if model.lists == nil {
                    ProgressView()
                } else if search.isEmpty {
                    ContentUnavailableView("No Lists", systemImage: "list.bullet.rectangle.portrait")
                } else if model.isLoadingAll || model.searchError != nil {
                    searchState
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .modifier(UndoBar(store: store))
        .task { await model.load(store) }
        .task(id: search.isEmpty) { if !search.isEmpty { await model.loadAllVersions(store) } }
        .onChange(of: search) { closed = [] }
        .alert("Could Not Add the List", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
        } message: {
            Text(failure ?? "")
        }
        .alert("Rename List", isPresented: Binding { renamed != nil } set: { if !$0 { renamed = nil } }, presenting: renamed) { list in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(list) }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(
            "Could Not Rename the List", isPresented: Binding { renameFailure != nil } set: { if !$0 { renameFailure = nil } }
        ) {
        } message: {
            Text(renameFailure ?? "")
        }
        .alert(
            "Delete “\(deleted?.label ?? "")”?", isPresented: Binding { deleted != nil } set: { if !$0 { deleted = nil } },
            presenting: deleted
        ) { list in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { delete(list) }
        } message: { _ in
            Text("This deletes the list in AYON for everyone and cannot be undone. The versions in it are kept.")
        }
        .alert(
            "Could Not Delete the List", isPresented: Binding { deleteFailure != nil } set: { if !$0 { deleteFailure = nil } }
        ) {
        } message: {
            Text(deleteFailure ?? "")
        }
        .alert(
            "Could Not Remove the Version", isPresented: Binding { removeFailure != nil } set: { if !$0 { removeFailure = nil } }
        ) {
        } message: {
            Text(removeFailure ?? "")
        }
    }

    /// Offers to add all versions of a list to the playlist, in the order of the list.
    @ViewBuilder
    private func playlistButton(_ list: ReviewList) -> some View {
        let playlist = connection.playlist
        let ids = (model.versions[list.id] ?? []).map(\.product.latestVersion.id)
        if !ids.isEmpty, ids.allSatisfy(playlist.contains) {
            Button("Remove from Playlist", systemImage: "minus.circle") { playlist.remove(Set(ids)) }
        } else {
            Button("Add to Playlist", systemImage: "play.square.stack") {
                Task {
                    await model.loadVersions(store, of: list.id)
                    failure = model.failures[list.id]
                    guard failure == nil, let versions = model.versions[list.id] else { return }
                    playlist.add(versions.map { PlaylistItem(project: store.project, product: $0.product) })
                }
            }
        }
    }

    private func rename(_ list: ReviewList) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != list.label else { return }
        Task { renameFailure = await model.rename(list, to: name, in: store) }
    }

    private func delete(_ list: ReviewList) {
        Task { deleteFailure = await model.delete(list, in: store) }
    }

    private func remove(_ place: ListPlace, from list: ReviewList) {
        Task { removeFailure = await model.remove(place, from: list, in: store) }
    }

    /// Says when the versions in the lists are not searched yet, or cannot be.
    @ViewBuilder
    private var searchState: some View {
        if model.isLoadingAll {
            ProgressView().frame(maxWidth: .infinity, minHeight: 46)
        } else if let error = model.searchError {
            note("Could not search the versions in the lists. \(error)")
        }
    }

    private func header(_ row: Row) -> some View {
        let list = row.list
        let isExpanded = isExpanded(row)
        let count = model.versions[list.id]?.count ?? list.count
        return Button {
            guard !isSwiping else { return }
            guard row.found.isEmpty else {
                withAnimation(.snappy) { closed.formSymmetricDifference([list.id]) }
                return
            }
            withAnimation(.snappy) { model.toggle(list.id) }
            if !isExpanded { Task { await model.loadVersions(store, of: list.id) } }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14)
                MaterialSymbol(name: list.icon, size: 20).foregroundStyle(.secondary).frame(width: 20)
                Text(list.label).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Text(row.found.isEmpty ? "\(count)" : "\(row.found.count) of \(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 46)
            .overlay(alignment: .bottom) { VStack { Divider() } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if list.count > 0 { playlistButton(list) }
            if list.canManage {
                Button("Rename…", systemImage: "pencil") {
                    newName = list.label
                    renamed = list
                }
                Button("Delete…", systemImage: "trash", role: .destructive) { deleted = list }
            }
        }
        .accessibilityHint(isExpanded ? "Collapses the list" : "Expands the list")
    }

    @ViewBuilder
    private func content(_ row: Row) -> some View {
        if let places = row.found.isEmpty ? model.versions[row.id] : row.found {
            if showsList {
                items(places, of: row.list) { ProductRow(store: store, product: $0) }.padding(.leading, 24)
            } else if !places.isEmpty {
                LazyVGrid(columns: ProductCard.columns, spacing: 12) {
                    items(places, of: row.list) { ProductCard(store: store, product: $0) }
                }
                .padding(.vertical, 10)
                .animation(.snappy, value: places.count)
            }
            if places.isEmpty { note("No versions") }
        } else if let failure = model.failures[row.id] {
            note(failure)
        } else {
            ProgressView().frame(height: 46)
        }
    }

    private func items(
        _ places: [ListPlace], of list: ReviewList, @ViewBuilder label: @escaping (Product) -> some View
    ) -> some View {
        ForEach(places) { place in
            let product = place.product
            Button { if !isSwiping { open(product) } } label: { label(product) }
                .buttonStyle(.plain)
                .playlistMenu(
                    PlaylistItem(project: store.project, product: product),
                    removeFromList: list.canChange ? { remove(place, from: list) } : nil)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 46)
    }
}

/// Offers for a moment to put back the version that was taken out of a list last.
private struct UndoBar: ViewModifier {
    let store: ProjectStore

    /// Why the server did not put it back.
    @State private var failure: String?

    private var model: ReviewLists { store.reviewLists }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let removal = model.removal { bar(removal) }
            }
            .animation(.snappy, value: model.removal?.id)
            .task(id: model.removal?.id) {
                guard let removal = model.removal else { return }
                AccessibilityNotification.Announcement("Removed \(removal.product.name) from the list").post()
                // VoiceOver needs longer to get to the button.
                let time: Duration = UIAccessibility.isVoiceOverRunning ? .seconds(30) : .seconds(6)
                guard (try? await Task.sleep(for: time)) != nil else { return }
                model.forgetRemoval()
            }
            .alert("Could Not Undo", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            } message: {
                Text(failure ?? "")
            }
    }

    private func bar(_ removal: Removal) -> some View {
        HStack(spacing: 14) {
            Text("Removed \(removal.product.name) \(removal.product.latestVersion.name)")
                .lineLimit(1)
                .truncationMode(.middle)
            Button { Task { failure = await model.undoRemoval(in: store) } } label: {
                Text("Undo").fontWeight(.semibold).foregroundStyle(.tint).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .font(.subheadline)
        .padding(.horizontal, 18)
        .glass(.capsule)
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
        .id(removal.id)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
