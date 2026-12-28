import AVFoundation

/// Gets the videos around the one on screen ready, so that switching to them is quick.
///
/// The ones that fit are stored on the phone. For the others a player waits that has only loaded a moment of the video.
/// Stored videos are deleted at logout and when the app starts, like all downloads.
final class VideoCache {
    struct Item: Equatable {
        let reviewable: Reviewable
        let project: String
        /// Skipped on mobile data, because nobody asked for it yet.
        var isOptional = false

        var id: String { reviewable.fileId }
    }

    private struct File {
        let url: URL
        let size: Int
    }

    private struct Transfer {
        let item: Item
        let task: Task<Void, Never>
        let progress: Progress
    }

    private let client: AyonClient
    private var files: [String: File] = [:]
    /// Ids from the least to the most recently used.
    private var usage: [String] = []
    private var tooLarge: Set<String> = []
    /// Tried again when the next version is chosen.
    private var failed: Set<String> = []
    private var queue: [Item] = []
    private var transfer: Transfer?
    /// Never deleted, because it may be playing.
    private var current: String?
    private var players: [String: AVPlayer] = [:]
    private var position: () -> CMTime = { .zero }

    /// The setting for how much is stored, in megabytes.
    static let sizeKey = "videoCacheSize"
    static let sizes = 100.0...1000.0
    static let defaultSize = 250.0

    private static var maximumSize: Int {
        let size = UserDefaults.standard.object(forKey: sizeKey) as? Double ?? defaultSize
        return Int(min(max(size, sizes.lowerBound), sizes.upperBound)) * 1_000_000
    }

    /// Half of the total, so that one video does not take the room of all others.
    private static var maximumFileSize: Int { maximumSize / 2 }

    init(client: AyonClient) { self.client = client }

    /// Follows a changed setting. Deletes what no longer fits, and gives videos that were too large another chance.
    func updateSize() {
        tooLarge = []
        let order = queue.map(\.id)
        let old = usage.filter { !order.contains($0) } + order.reversed()
        for id in Self.excess(files.mapValues(\.size), in: old.filter { $0 != current }, limit: Self.maximumSize) {
            remove(id)
        }
    }

    /// Which of the files to delete, taken from the start of `order`, so that the rest and `added` fit.
    nonisolated static func excess(_ sizes: [String: Int], in order: [String], adding added: Int = 0, limit: Int) -> [String] {
        var total = sizes.values.reduce(added, +)
        var result: [String] = []
        for id in order where total > limit {
            guard let size = sizes[id] else { continue }
            total -= size
            result.append(id)
        }
        return result
    }

    func isStored(_ id: String) -> Bool { files[id] != nil }

    /// Also marks the video as just used.
    func file(_ id: String) -> URL? {
        guard let file = files[id] else { return nil }
        use(id)
        return file.url
    }

    /// The file, also when it is more than half there. Otherwise all bandwidth goes to playing it from the server.
    func open(_ id: String) async -> URL? {
        current = id
        if let url = file(id) { return url }
        queue = []
        if let transfer, transfer.item.id == id, transfer.progress.fractionCompleted > 0.5 {
            await transfer.task.value
            return file(id)
        }
        stopTransfer()
        return nil
    }

    /// A player that has already opened the video, if there is one.
    func takePlayer(_ id: String) -> AVPlayer? {
        guard let player = players.removeValue(forKey: id), player.currentItem?.status == .readyToPlay else { return nil }
        return player
    }

    /// Gets these ready one after the other, instead of what was asked for before. Players start at `position`.
    func prepare(_ items: [Item], position: @escaping () -> CMTime) {
        queue = items
        failed = tooLarge
        self.position = position
        players = players.filter { id, _ in items.contains { $0.id == id } }
        if let transfer, !items.contains(where: { $0.id == transfer.item.id }) { stopTransfer() }
        next()
    }

    /// Stops getting videos ready, unless another page already plays something else. The stored ones stay.
    func stop(after id: String) {
        if current == nil || current == id { stop() }
    }

    private func stop() {
        queue = []
        stopTransfer()
        players = [:]
        current = nil
    }

    func removeAll() {
        stop()
        for id in Array(files.keys) { remove(id) }
    }

    private func stopTransfer() {
        transfer?.task.cancel()
        transfer = nil
    }

    private func next() {
        guard transfer == nil, let index = queue.firstIndex(where: {
            files[$0.id] == nil && !failed.contains($0.id)
        }) else {
            if transfer == nil { openPlayers() }
            return
        }
        let item = queue[index]
        let id = item.id
        // The neighbors had their turn. The rest is less urgent than opening the ones that are not stored.
        if item.isOptional || id == current { openPlayers() }
        let progress = Progress(totalUnitCount: -1)
        transfer = Transfer(item: item, task: Task {
            let url = try? await client.store(
                item.reviewable, project: item.project, skipsMobileData: item.isOptional, progress: progress,
                accept: { self.accept($0, id) })
            // Something else is more urgent now.
            guard !Task.isCancelled else {
                if let url { Self.delete(url) }
                return
            }
            if let url {
                files[id] = File(url: url, size: Int(progress.totalUnitCount))
                use(id)
            } else {
                failed.insert(id)
            }
            transfer = nil
            next()
        }, progress: progress)
    }

    private func accept(_ size: Int, _ id: String) -> Bool {
        guard transfer?.item.id == id else { return false }
        if size > Self.maximumFileSize {
            tooLarge.insert(id)
            return false
        }
        return makeRoom(for: size, id)
    }

    /// Deletes videos that are less likely to be needed than this one. Returns false when that is not enough.
    private func makeRoom(for size: Int, _ id: String) -> Bool {
        let order = queue.map(\.id)
        let keep = Set(order.prefix { $0 != id } + [current].compactMap { $0 })
        let kept = files.filter { keep.contains($0.key) }.values.reduce(0) { $0 + $1.size }
        let limit = Self.maximumSize
        guard kept + size <= limit else { return false }
        // The least recently used first, and then what comes last in the queue.
        let old = (usage.filter { !order.contains($0) } + order.reversed()).filter { !keep.contains($0) }
        for id in Self.excess(files.mapValues(\.size), in: old, adding: size, limit: limit) { remove(id) }
        return true
    }

    /// For the neighbors that are not stored.
    private func openPlayers() {
        for item in queue where !item.isOptional && item.id != current && files[item.id] == nil && players[item.id] == nil {
            let asset = AVURLAsset(url: client.fileURL(project: item.project, fileID: item.id), options: [
                AVURLAssetHTTPCookiesKey: client.mediaCookies, AVURLAssetAllowsConstrainedNetworkAccessKey: false,
            ])
            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = 1
            let player = AVPlayer(playerItem: playerItem)
            players[item.id] = player
            player.seek(to: position())
        }
    }

    /// Moves the waiting players to the frame that is on screen now.
    func updatePosition() {
        let time = position()
        for player in players.values { player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    private func use(_ id: String) {
        usage.removeAll { $0 == id }
        usage.append(id)
    }

    private func remove(_ id: String) {
        if let file = files.removeValue(forKey: id) { Self.delete(file.url) }
        usage.removeAll { $0 == id }
    }

    /// Every download has a folder of its own.
    private static func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
