import SwiftUI

/// Plays the picked versions like the versions of one product.
struct PlaylistView: View {
    let connection: Connection

    @State private var asksToClear = false

    var body: some View {
        let playlist = connection.playlist
        NavigationStack {
            Group {
                if let first = playlist.items.first {
                    ReviewView(playlist: playlist, first: first, store: connection.store(for: first.project))
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Clear") { asksToClear = true }
                                    .font(.footnote)
                                    .confirmationDialog(
                                        "Remove all versions from the playlist?", isPresented: $asksToClear,
                                        titleVisibility: .visible
                                    ) {
                                        Button("Remove All", role: .destructive) { playlist.removeAll() }
                                    }
                            }
                        }
                } else {
                    ContentUnavailableView(
                        "Playlist Is Empty", systemImage: "play.square.stack",
                        description: Text("Tap and hold a version or a whole list anywhere in the app and choose Add to Playlist."))
                        .navigationTitle("Playlist")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

extension View {
    /// Offers to add a version to the playlist or to lists when it is held, and to take it out of the list it is shown in.
    /// `held` tells whether the menu is open.
    func playlistMenu(
        _ item: PlaylistItem, removeFromList: (() -> Void)? = nil, held: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
        modifier(PlaylistMenu(item: item, removeFromList: removeFromList, held: held))
    }
}

private struct PlaylistMenu: ViewModifier {
    let item: PlaylistItem
    let removeFromList: (() -> Void)?
    let held: (Bool) -> Void

    @Environment(Connection.self) private var connection

    func body(content: Content) -> some View {
        content.contextMenu {
            if connection.playlist.contains(item.id) {
                Button("Remove from Playlist", systemImage: "minus.circle") { connection.playlist.remove(item.id) }
            } else {
                Button("Add to Playlist", systemImage: "play.square.stack") { connection.playlist.add(item) }
            }
            Button("Add to List…", systemImage: "text.badge.plus") { connection.listing = item }
            if let removeFromList {
                Button("Remove from List", systemImage: "text.badge.minus", role: .destructive, action: removeFromList)
            }
        } preview: {
            let version = item.product.latestVersion
            RemoteImage(
                url: connection.client.versionThumbnailURL(
                    project: item.project.name, versionID: version.id, updatedAt: version.updatedAt),
                maxPixels: VersionStrip.thumbnailPixels
            ) {
                Image(systemName: Symbols.product(item.product.productType)).font(.title).foregroundStyle(.tertiary)
            }
            .frame(width: 320, height: 180)
            // A preview does not get it from the view it belongs to.
            .environment(connection)
            .onAppear { held(true) }
            .onDisappear { held(false) }
        }
    }
}
