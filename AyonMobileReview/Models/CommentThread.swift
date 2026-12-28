import Foundation
import Observation
import UIKit

/// The comments on the version that is open.
@Observable
final class CommentThread {
    /// Newest first. Missing until they are loaded.
    private(set) var comments: [Comment]?
    private(set) var error: String?
    private(set) var isSending = false
    /// The version the comments are on.
    private(set) var versionID: String?

    /// Where chosen images go. Images can also be chosen while another version is shown.
    private(set) var target: (store: ProjectStore, versionID: String)?
    var choosesPhotos = false
    var choosesFiles = false
    /// How many chosen images are not ready yet.
    private(set) var pendingImages = 0
    /// A sent comment to change or delete.
    struct Sent: Identifiable {
        let comment: Comment
        let versionID: String
        let store: ProjectStore

        var id: String { comment.id }
    }

    var editing: Sent?
    var deleting: Sent?
    /// The attached images that are open.
    var opened: OpenImages?

    func load(_ store: ProjectStore, versionID: String) async {
        if versionID != self.versionID {
            self.versionID = versionID
            comments = store.comments[versionID]
        }
        // Not for versions someone only passes by.
        guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        do {
            let result = try await store.client.comments(project: store.project.name, versionID: versionID)
            guard versionID == self.versionID else { return }
            comments = result
            store.comments[versionID] = result
            error = nil
        } catch {
            guard versionID == self.versionID, !error.isCancellation else { return }
            self.error = error.localizedDescription
        }
    }

    /// Publishes what was typed. The text stays when that fails.
    func send(_ store: ProjectStore, versionID: String) async throws {
        let draft = store.drafts[versionID] ?? ""
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = store.draftImages[versionID] ?? []
        let drawings = store.draftDrawings[versionID] ?? []
        let frame = store.draftFrames[versionID].map { $0 + 1 }
        guard !text.isEmpty || !images.isEmpty || !drawings.isEmpty, !isSending, pendingImages == 0 else { return }
        isSending = true
        defer { isSending = false }
        let (client, project) = (store.client, store.project.name)
        let sending = Task {
            // Only now, because AYON deletes files that belong to no comment. That also cleans up after a failure.
            var files: [String] = []
            for image in images { files.append(try await client.uploadAttachment(image, project: project)) }
            var details = AyonClient.CommentDetails(startFrame: frame, endFrame: frame)
            for drawing in drawings {
                let composite = try await client.uploadAttachment(drawing.composite, project: project)
                let layer = try await client.uploadAttachment(drawing.layer, project: project)
                files += [composite, layer]
                details.annotations = (details.annotations ?? []) + [.init(
                    composite: composite, transparent: layer, range: [drawing.frame + 1, drawing.frame + 1])]
            }
            try await client.addComment(text, files: files, details: details, project: project, versionID: versionID)
        }
        // iOS gives the app a moment to finish when it is left.
        let background = UIApplication.shared.beginBackgroundTask { sending.cancel() }
        defer { UIApplication.shared.endBackgroundTask(background) }
        try await sending.value
        store.draftImages[versionID] = nil
        images.forEach { $0.delete() }
        store.draftDrawings[versionID] = nil
        drawings.forEach { $0.delete() }
        store.draftFrames[versionID] = nil
        if store.drafts[versionID] == draft { store.drafts[versionID] = nil }
        if versionID == self.versionID { await load(store, versionID: versionID) }
    }

    // MARK: Sent comments

    func edit(_ sent: Sent, text: String) async throws {
        let store = sent.store
        try await store.client.editComment(sent.id, text: text, project: store.project.name)
        await update(sent) { comments in
            if let index = comments.firstIndex(where: { $0.id == sent.id }) { comments[index].body = text }
        }
    }

    func delete(_ sent: Sent) async throws {
        let store = sent.store
        try await store.client.delete("activities", id: sent.id, project: store.project.name)
        await update(sent) { $0.removeAll { $0.id == sent.id } }
    }

    /// Shows a change at once, and then what AYON has.
    private func update(_ sent: Sent, _ change: (inout [Comment]) -> Void) async {
        if var known = sent.store.comments[sent.versionID] {
            change(&known)
            sent.store.comments[sent.versionID] = known
        }
        guard sent.versionID == versionID else { return }
        if var shown = comments {
            change(&shown)
            comments = shown
        }
        await load(sent.store, versionID: sent.versionID)
    }

    // MARK: Images

    func chooseImages(from files: Bool, for versionID: String, in store: ProjectStore) {
        target = (store, versionID)
        if files { choosesFiles = true } else { choosesPhotos = true }
    }

    /// Each source returns a copy of an image, which may first have to come from iCloud.
    func add(_ sources: [@Sendable () async throws -> URL?]) async throws {
        guard let (store, versionID) = target else { return }
        pendingImages += sources.count
        var failure: (any Error)?
        for source in sources {
            do {
                if let url = try await source() {
                    store.draftImages[versionID, default: []].append(try await PublishFile.read(url))
                }
            } catch {
                failure = error
            }
            pendingImages -= 1
        }
        if let failure { throw failure }
    }

    func remove(_ image: PublishFile, from versionID: String, in store: ProjectStore) {
        store.draftImages[versionID]?.removeAll { $0.id == image.id }
        image.delete()
    }

    // MARK: Drawings

    /// Takes the place of `old`, which nil removes.
    func replace(_ old: DraftDrawing?, with new: DraftDrawing?, for versionID: String, in store: ProjectStore) {
        var drawings = store.draftDrawings[versionID] ?? []
        if let old {
            drawings.removeAll { $0.id == old.id }
            old.delete()
        }
        if let new { drawings.append(new) }
        store.draftDrawings[versionID] = drawings.isEmpty ? nil : drawings.sorted { $0.frame < $1.frame }
    }
}
