import AVFoundation
import ImageIO
import UIKit

/// Downloads images, shrinks them off the main thread and keeps them in memory.
final class ImageLoader {
    private let client: AyonClient
    private let cache = NSCache<NSString, UIImage>()
    /// Videos of one frame as they came from the server. They are small, unlike their pictures.
    private let stills = NSCache<NSURL, NSData>()
    private var missing: Set<String> = []
    private var loading: [String: Loading] = [:]
    /// Only one video is decoded at a time, because more of them only slow each other down.
    private var lastDecoding: Task<Void, Never>?

    /// A picture on its way, for everyone who waits for it.
    private struct Loading {
        let id = UUID()
        let task: Task<UIImage, any Error>
        var waiting = 0
    }

    init(client: AyonClient) {
        self.client = client
        cache.totalCostLimit = 150 * 1024 * 1024
        stills.totalCostLimit = 30 * 1024 * 1024
    }

    func cached(_ url: URL, maxPixels: Int) -> UIImage? {
        cache.object(forKey: key(url, maxPixels) as NSString)
    }

    func image(_ url: URL, maxPixels: Int) async throws -> UIImage? {
        let key = key(url, maxPixels)
        if let image = cache.object(forKey: key as NSString) { return image }
        if missing.contains(key) { return nil }

        let data = try await client.imageData(url)
        guard let image = await Self.decode(data, maxPixels: maxPixels) else {
            missing.insert(key)
            return nil
        }
        cache.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
        return image
    }

    /// The picture of a video that has only one frame. Works for frames too large for the video decoder, like textures.
    ///
    /// Whoever asks for a picture that is on its way already waits for that one. It is given up when nobody waits anymore.
    func still(_ url: URL, mimeType: String, maxPixels: Int) async throws -> UIImage {
        let key = key(url, maxPixels)
        if let image = cache.object(forKey: key as NSString) { return image }
        var entry = loading[key] ?? Loading(task: Task {
            let image = try await loadStill(url, mimeType: mimeType, maxPixels: maxPixels)
            cache.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
            return image
        })
        entry.waiting += 1
        loading[key] = entry
        let (id, task) = (entry.id, entry.task)
        defer { if loading[key]?.id == id { loading[key] = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor in self.leave(key, id) }
        }
    }

    private func leave(_ key: String, _ id: UUID) {
        guard var entry = loading[key], entry.id == id else { return }
        entry.waiting -= 1
        loading[key] = entry
        if entry.waiting == 0 {
            entry.task.cancel()
            loading[key] = nil
        }
    }

    /// Gets the whole file first. That is faster than letting the decoder ask the server for one part after the other.
    private func loadStill(_ url: URL, mimeType: String, maxPixels: Int) async throws -> UIImage {
        let data: Data
        if let known = stills.object(forKey: url as NSURL) {
            data = known as Data
        } else {
            data = try await client.imageData(url)
            stills.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
        }
        let previous = lastDecoding
        let decoding = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await Self.decodeStill(data, mimeType: mimeType, maxPixels: maxPixels)
        }
        lastDecoding = Task { _ = try? await decoding.value }
        return try await withTaskCancellationHandler {
            try await decoding.value
        } onCancel: {
            decoding.cancel()
        }
    }

    @concurrent
    private nonisolated static func decodeStill(_ data: Data, mimeType: String, maxPixels: Int) async throws -> UIImage {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try data.write(to: file, options: .completeFileProtectionUnlessOpen)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file, options: [AVURLAssetOverrideMIMETypeKey: mimeType])
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        let image = UIImage(cgImage: try await generator.image(at: .zero).image)
        // Otherwise the screen waits for it when it is shown for the first time.
        return await image.byPreparingForDisplay() ?? image
    }

    /// One frame of a video, or its last one if it is shorter.
    func frame(_ index: Int, of url: URL, maxPixels: Int) async throws -> UIImage? {
        let options = url.isFileURL ? [:] : [AVURLAssetHTTPCookiesKey: client.mediaCookies]
        let asset = AVURLAsset(url: url, options: options)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (rate, range) = try await track.load(.nominalFrameRate, .timeRange)
        let clock = FrameClock(rate: Double(rate), duration: range.duration.seconds)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return UIImage(cgImage: try await generator.image(at: clock.time(of: clock.clamp(index))).image)
    }

    private func key(_ url: URL, _ maxPixels: Int) -> String { "\(maxPixels) \(url.absoluteString)" }

    @concurrent
    nonisolated static func decode(_ data: Data, maxPixels: Int) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              // AYON sends a 1x1 transparent image when there is no thumbnail.
              image.width > 1 || image.height > 1
        else { return nil }
        return UIImage(cgImage: image)
    }
}
