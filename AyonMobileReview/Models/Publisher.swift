import AVFoundation
import CoreTransferable
import Observation
import UIKit
import UniformTypeIdentifiers

nonisolated struct FolderTask: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let label: String?
    let taskType: String
    let active: Bool?

    var title: String { label.nonEmpty ?? name }

    /// The task everything is published to: the one of the type Reference, or the first by name if there are more.
    static func reference(in tasks: [FolderTask]) -> FolderTask? {
        tasks.filter { ($0.active ?? true) && $0.taskType.lowercased() == "reference" }
            .min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

nonisolated enum PublishName {
    /// The rule of the server for names.
    static func isValid(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-zA-Z0-9_]([a-zA-Z0-9_.\-]*[a-zA-Z0-9_])?/) != nil
    }

    /// Text with only the characters that are allowed in names.
    static func clean(_ text: String) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)
        return (latin ?? text).replacing(/[^a-zA-Z0-9_.\-]+/, with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
    }

    /// Why a new product cannot have the name, in a folder that has these already.
    static func problem(_ name: String, taken: [String]) -> String? {
        if !isValid(name) { return "Use only letters, numbers and _" }
        if taken.contains(where: { $0.lowercased() == name.lowercased() }) {
            return "\(name) already exists in this folder. Type another name."
        }
        return nil
    }
}

/// A photo or video chosen on the iPhone, copied so it stays available.
nonisolated struct PublishFile: Identifiable, Sendable {
    static let types: [UTType] = [
        .jpeg, .png, .heic, .heif, .tiff, .mpeg4Movie, .quickTimeMovie, .appleProtectedMPEG4Video,
    ]

    let url: URL
    let type: UTType
    let detail: String
    let thumbnail: UIImage?

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var stem: String { url.deletingPathExtension().lastPathComponent }
    var isVideo: Bool { type.conforms(to: .movie) }
    var mimeType: String { type.preferredMIMEType ?? (isVideo ? "video/mp4" : "image/jpeg") }

    /// What Photos hands over.
    struct Picked: Transferable {
        let url: URL

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { Picked(url: try copy($0.file)) }
            FileRepresentation(importedContentType: .image) { Picked(url: try copy($0.file)) }
        }
    }

    /// Copies a file to a temporary folder of its own.
    static func copy(_ file: URL) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "Uploads/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    func delete() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    /// Takes over a copied file. Throws when it is not a readable image or video.
    @concurrent
    static func read(_ url: URL) async throws -> PublishFile {
        var url = url
        var type = UTType(filenameExtension: url.pathExtension) ?? .data
        if type.conforms(to: .heic) || type.conforms(to: .heif) {
            // Browsers cannot show these.
            url = try jpeg(from: url)
            type = .jpeg
        }
        let size = try FileManager.default.attributesOfItem(atPath: url.path())[.size] as? Int64 ?? 0
        let bytes = size.formatted(.byteCount(style: .file))
        if type.conforms(to: .movie) {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw unreadable }
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            let duration = Duration.seconds(try await asset.load(.duration).seconds)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            let frame = try? await generator.image(at: .zero).image
            return PublishFile(
                url: url, type: type,
                detail: "\(Int(shown.width)) × \(Int(shown.height)) · \(duration.formatted(.time(pattern: .minuteSecond))) · \(bytes)",
                thumbnail: frame.map { UIImage(cgImage: $0) })
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int,
              var height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw unreadable }
        // Photos taken upright are stored sideways.
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation > 4 { swap(&width, &height) }
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
        ] as CFDictionary)
        return PublishFile(
            url: url, type: type, detail: "\(width) × \(height) · \(bytes)", thumbnail: thumbnail.map { UIImage(cgImage: $0) })
    }

    private static var unreadable: AyonError { .server("This file is not a photo or video the iPhone can read.") }

    private static func jpeg(from url: URL) throws -> URL {
        let result = url.deletingPathExtension().appendingPathExtension("jpg")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let destination = CGImageDestinationCreateWithURL(result as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw unreadable }
        CGImageDestinationAddImageFromSource(
            destination, source, 0, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw unreadable }
        try? FileManager.default.removeItem(at: url)
        return result
    }
}

/// What is filled in on the Publish page, and the upload, which goes on while other pages are open.
@Observable
final class Publisher {
    /// The only type the app publishes. Tray Publisher has the same one, for files that keep their name.
    private static let productType = "online"

    /// Everything about one publish, so changes on the page no longer matter once it runs.
    struct Target {
        let project: Project
        let folder: Folder
        let task: FolderTask
        let name: String
        let file: PublishFile

        var title: String { Publisher.title(name) }
    }

    enum Phase {
        case editing
        case publishing(Target, Progress)
        case done(Target, ProductRoute?)
    }

    /// The name for the new product. Nil while it follows the name of the file.
    var typedName: String?
    private(set) var file: PublishFile? { didSet { oldValue?.delete() } }
    private(set) var isReadingFile = false
    private(set) var phase = Phase.editing
    /// Why a file could not be read or published.
    var failure: String?

    /// The reference task of the folder. Nothing can be published without it.
    private(set) var task: FolderTask?
    /// The names of all products in the folder, of any type.
    private var takenNames: [String] = []
    /// The folder the task and names belong to.
    private(set) var loadedFolder: String?
    private(set) var loadError: String?

    @ObservationIgnored private var upload: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// The name the new product would get, that of the file like in Tray Publisher.
    var newName: String { typedName ?? fileName ?? "" }
    private var fileName: String? { file.map { PublishName.clean($0.stem) } }
    /// Whether the new product would get the name of the file, which is rarely what is wanted.
    var keepsFileName: Bool { newName == fileName }
    /// Why the new product cannot have its name.
    var nameProblem: String? {
        let name = newName
        if name.isEmpty { return file == nil ? nil : "Type a name for the new product" }
        return PublishName.problem(name, taken: takenNames)
    }

    var isDone: Bool { if case .done = phase { true } else { false } }

    private nonisolated static func title(_ name: String) -> String { "\(name) v001" }

    /// What the button would publish, as far as it is known.
    var title: String? {
        !newName.isEmpty && nameProblem == nil ? Self.title(newName) : nil
    }
    /// Whether only the name is missing, which the button then asks for.
    var needsName: Bool { newName.isEmpty }
    var isReady: Bool { (title != nil || needsName) && file != nil && !isReadingFile && task != nil }

    func load(_ store: ProjectStore, folder: Folder) async {
        if case .done(let target, _) = phase, target.folder.id != folder.id { startOver() }
        if loadedFolder != folder.id {
            loadedFolder = nil
            task = nil
            takenNames = []
        }
        do {
            let context = try await store.client.publishContext(project: store.project.name, folderID: folder.id)
            guard !Task.isCancelled else { return }
            task = FolderTask.reference(in: context.tasks)
            takenNames = context.productNames
            loadedFolder = folder.id
            loadError = nil
        } catch {
            if !error.isCancellation { loadError = error.localizedDescription }
        }
    }

    // MARK: File

    /// `source` returns a copy of the file, which may first have to come from iCloud.
    func choose(_ source: @escaping @Sendable () async throws -> URL?) {
        reading?.cancel()
        isReadingFile = true
        reading = Task {
            do {
                if let url = try await source() {
                    let result = try await PublishFile.read(url)
                    if Task.isCancelled { result.delete() } else { file = result }
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            if !Task.isCancelled { isReadingFile = false }
        }
    }

    // MARK: Publishing

    /// What exists in AYON already of a publish that is not complete.
    private struct Created {
        var product: String?
        var version: String?
    }

    func publish(_ store: ProjectStore, folder: Folder, published: @escaping () -> Void) {
        guard isReady, !needsName, let file, let task, case .editing = phase, loadedFolder == folder.id else { return }
        let target = Target(project: store.project, folder: folder, task: task, name: newName, file: file)
        let progress = Progress(totalUnitCount: 1)
        phase = .publishing(target, progress)
        let client = store.client
        // iOS gives the app a moment to finish when it is left.
        let background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.upload?.cancel() }
        UIApplication.shared.isIdleTimerDisabled = true
        upload = Task {
            var created = Created()
            do {
                let project = target.project.name
                // Someone else may have published in the meantime.
                let names = try await client.publishContext(project: project, folderID: folder.id).productNames
                if let problem = PublishName.problem(target.name, taken: names) { throw AyonError.server(problem) }
                // Tasks of their own, because after a cancellation it would not be known whether they were created.
                let (name, taskID) = (target.name, target.task.id)
                let productID = try await Task {
                    try await client.createProduct(name, type: Self.productType, project: project, folderID: folder.id)
                }.value
                created.product = productID
                try Task.checkCancellation()
                let versionID = try await Task {
                    try await client.createVersion(1, project: project, productID: productID, taskID: taskID)
                }.value
                created.version = versionID
                try Task.checkCancellation()
                try await client.uploadReviewable(
                    file.url, name: PublishName.clean(file.name), mimeType: file.mimeType, project: project,
                    versionID: versionID, progress: progress)
                let product = try? await client.product(project: project, id: productID)
                phase = .done(target, product.map { ProductRoute(project: target.project, product: $0, version: versionID) })
                published()
            } catch {
                let isUndone = await undo(created, project: target.project.name, client: client)
                if !Task.isCancelled || !isUndone {
                    failure = (Task.isCancelled ? "Cancelled." : error.localizedDescription)
                        + (isUndone ? "" : " \(target.title) is in AYON without its file.")
                }
                phase = .editing
                await load(store, folder: folder)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    /// Removes a product that did not get its file.
    private func undo(_ created: Created, project: String, client: AyonClient) async -> Bool {
        // Not part of the upload, because that may have been cancelled.
        await Task {
            do {
                if let id = created.version { try await client.delete("versions", id: id, project: project) }
                if let id = created.product { try await client.delete("products", id: id, project: project) }
                return true
            } catch {
                return false
            }
        }.value
    }

    func cancel() { upload?.cancel() }

    /// Keeps the folder, which is often the same for the next one.
    func startOver() {
        phase = .editing
        file = nil
        typedName = nil
    }
}
