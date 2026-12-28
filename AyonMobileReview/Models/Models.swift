import Foundation

nonisolated struct LoginResponse: Decodable, Sendable {
    struct User: Decodable, Sendable { let name: String }
    let token: String?
    let detail: String?
    let user: User?
}

/// Who is logged in, and what decides about the comments they may change. The server checks it again.
nonisolated struct CurrentUser: Decodable, Equatable, Sendable {
    struct Rights: Decodable, Equatable, Sendable { let isAdmin: Bool? }
    let name: String
    let data: Rights?

    /// Everyone may change their own comments, and administrators all of them.
    func canChange(_ comment: Comment) -> Bool { comment.author?.name == name || data?.isAdmin == true }
}

nonisolated struct ProjectList: Decodable, Sendable { let projects: [Project] }

nonisolated struct Project: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let code: String
    var label: String?
    var library: Bool?
    var pinned: Bool?
    var active: Bool?
    var updatedAt: String?

    var id: String { name }
    /// AYON calls projects archived when they are not active.
    var isArchived: Bool { active == false }
    var title: String { label.nonEmpty ?? name }
}

nonisolated struct Status: Decodable, Hashable, Sendable {
    let name: String
    let color: String?
    /// The kinds of entities it is for. Missing means all.
    var scope: [String]?
    /// `not_started`, `in_progress`, `done` or `blocked`.
    var state: String?

    var isDone: Bool { state == "done" }
    /// Whether tasks with it still need work now.
    var isOpen: Bool { state != "done" && state != "blocked" }
}

/// How a project shows one type of its folders or tasks.
nonisolated struct EntityType: Decodable, Hashable, Sendable {
    let name: String
    /// The name of a Material Symbol.
    let icon: String?
    let color: String?
}

nonisolated struct FolderList: Decodable, Sendable { let folders: [Folder] }

nonisolated struct Folder: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    var label: String?
    let folderType: String
    var parentId: String?
    let path: String
    var status: String?
    var active: Bool?

    var title: String { label.nonEmpty ?? name }
}

/// The whole folder hierarchy of a project, so moving between folders needs no request.
nonisolated struct FolderTree: Sendable {
    struct Row: Hashable, Identifiable, Sendable {
        let folder: Folder
        let depth: Int
        let hasChildren: Bool
        var id: String { folder.id }
    }

    private let children: [String?: [Folder]]
    private let byID: [String: Folder]

    init(_ folders: [Folder]) {
        let visible = folders.filter { $0.active ?? true }
        byID = Dictionary(visible.map { ($0.id, $0) }) { $1 }
        children = Dictionary(grouping: visible, by: \.parentId).mapValues { siblings in
            siblings.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    func children(of folder: Folder?) -> [Folder] { children[folder?.id] ?? [] }

    func folder(_ id: String) -> Folder? { byID[id] }

    /// The folders above this one, nearest first.
    func ancestors(of id: String) -> [Folder] {
        Array(sequence(first: id) { byID[$0]?.parentId }.dropFirst().compactMap { byID[$0] })
    }

    /// The folders to show, from top to bottom, when only the expanded ones are open.
    func rows(expanded: Set<String>) -> [Row] {
        var rows: [Row] = []
        func add(_ folders: [Folder], depth: Int) {
            for folder in folders {
                let inside = children(of: folder)
                rows.append(Row(folder: folder, depth: depth, hasChildren: !inside.isEmpty))
                if expanded.contains(folder.id) { add(inside, depth: depth + 1) }
            }
        }
        add(children(of: nil), depth: 0)
        return rows
    }

    func matches(_ search: String) -> [Folder] {
        byID.values
            .filter { $0.title.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

nonisolated struct Product: Codable, Hashable, Identifiable, Sendable {
    struct Version: Codable, Hashable, Sendable {
        let id: String
        let name: String
        let status: String
        let hasReviewables: Bool
        var updatedAt: String?
    }

    let id: String
    let name: String
    let productType: String
    let parents: [String]
    /// Another one in lists and in the playlist, where a certain version was picked.
    let latestVersion: Version
}

nonisolated struct ProductPage: Sendable {
    let products: [Product]
    let nextCursor: String?
}

nonisolated struct ReviewVersion: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let number: Int
    var status: String
    let reviewables: [Reviewable]

    private enum CodingKeys: String, CodingKey { case id, name, version, status, reviewables }

    /// Stands in for a version whose reviewables are not known.
    init(_ version: Product.Version) {
        id = version.id
        name = version.name
        number = 0
        status = version.status
        reviewables = []
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        status = try values.decode(String.self, forKey: .status)
        reviewables = try values.decode([Reviewable].self, forKey: .reviewables)
        // The API declares the version number as a string.
        if let text = try? values.decode(String.self, forKey: .version) {
            number = Int(text) ?? 0
        } else {
            number = try values.decode(Int.self, forKey: .version)
        }
    }

    /// Hero versions have negative numbers and are listed first.
    var sortKey: Int { number < 0 ? .max : number }

    /// Reviewables to offer, without originals that were replaced by a converted copy.
    var viewable: [Reviewable] {
        let playable = reviewables.filter { $0.kind != .unsupported }
        let replaced = Set(playable.compactMap(\.createdFrom))
        return playable.filter { !replaced.contains($0.fileId) }
    }

    /// Keeps showing the same kind of reviewable when switching versions, like the web app.
    func reviewable(matching label: String?) -> Reviewable? {
        if let label = label?.lowercased(),
           let match = viewable.first(where: { $0.label?.lowercased() == label }) { return match }
        return viewable.first { $0.availability == "ready" } ?? viewable.first
    }
}

nonisolated struct Reviewable: Decodable, Identifiable, Hashable, Sendable {
    enum Kind { case video, image, unsupported }

    struct Author: Decodable, Hashable, Sendable {
        let name: String?
        let fullName: String?
    }

    struct MediaInfo: Decodable, Hashable, Sendable {
        let width: Int?
        let height: Int?
        let frameRate: Double?
        let duration: Double?
        let codec: String?
    }

    let fileId: String
    let filename: String
    let label: String?
    let mimetype: String
    let availability: String?
    let createdFrom: String?
    let createdAt: String?
    let author: Author?
    let mediaInfo: MediaInfo?

    var id: String { fileId }
    var title: String { label.nonEmpty ?? filename }

    /// The file name without any folders the server may have put in it.
    var downloadName: String {
        let name = filename.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init) ?? ""
        return ["", ".", ".."].contains(name) ? "reviewable" : name
    }

    var isVideoFile: Bool { mimetype.hasPrefix("video/") }

    /// AYON turns some images, like textures, into videos of one frame.
    private var isSingleFrame: Bool {
        guard let info = mediaInfo, let duration = info.duration, let rate = info.frameRate else { return false }
        return duration > 0 && duration * rate < 1.5
    }

    /// iPhones play more formats than browsers, but no WebM.
    var kind: Kind {
        if mimetype.hasPrefix("image/") { return .image }
        if mimetype.hasPrefix("video/"), mimetype != "video/webm" { return isSingleFrame ? .image : .video }
        return .unsupported
    }
}

nonisolated extension Optional where Wrapped == String {
    var nonEmpty: String? { self?.isEmpty == false ? self : nil }
}

/// Published files of a version in one format, such as `exr` or `ma`.
nonisolated struct Representation: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let fileCount: Int
}

nonisolated struct Comment: Decodable, Identifiable, Sendable {
    struct Author: Decodable, Sendable {
        struct Attributes: Decodable, Sendable { let fullName: String? }
        let name: String
        let attrib: Attributes?
    }

    let activityId: String
    var body: String
    let createdAt: String
    let author: Author?
    var files: [CommentFile]?
    /// More about the comment, as JSON.
    var activityData: String?

    var id: String { activityId }
    /// What the web app and this app save next to the text.
    private struct Details: Decodable {
        struct Annotation: Decodable {
            let transparent: String?
            let range: [Int]?

            enum CodingKeys: CodingKey { case transparent, range }

            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                transparent = try? values.decode(String.self, forKey: .transparent)
                range = try? values.decode([Int].self, forKey: .range)
            }

            var frames: ClosedRange<Int>? { Details.frames(range?.first, range?.last) }
        }

        let annotations: [Annotation]
        let frames: ClosedRange<Int>?

        enum CodingKeys: CodingKey { case annotations, startFrame, endFrame }

        /// Add-ons can save anything here, so each part counts on its own.
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            annotations = (try? values.decode([Annotation].self, forKey: .annotations)) ?? []
            frames = Self.frames(
                try? values.decode(Int.self, forKey: .startFrame), try? values.decode(Int.self, forKey: .endFrame))
        }

        static func frames(_ start: Int?, _ end: Int?) -> ClosedRange<Int>? {
            guard let start, start > 0 else { return nil }
            return start...max(start, end ?? start)
        }
    }

    private var details: Details? {
        activityData.flatMap { try? JSONDecoder().decode(Details.self, from: Data($0.utf8)) }
    }

    /// Without the second file of each drawing, which only has the lines on a transparent background.
    var attachments: [CommentFile] {
        guard let files, !files.isEmpty else { return [] }
        let layers = Set(details?.annotations.compactMap(\.transparent) ?? [])
        return files.filter { !layers.contains($0.id) }
    }

    /// The frames of the video the comment is about. They count from 1.
    var frames: ClosedRange<Int>? {
        let details = details
        return details?.frames ?? details?.annotations.lazy.compactMap(\.frames).first
    }

    /// The files with only the lines of a drawing, and the frames they belong on.
    var drawings: [(fileID: String, frames: ClosedRange<Int>)] {
        (details?.annotations ?? []).compactMap { drawing in
            guard let id = drawing.transparent, let frames = drawing.frames, files?.contains(where: { $0.id == id }) == true
            else { return nil }
            return (id, frames)
        }
    }

    var authorName: String { (author?.attrib?.fullName).nonEmpty ?? author?.name ?? "Unknown" }

    /// Comments are written in Markdown.
    var text: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        // Pictures between the lines are links to attached files, which are shown below the text.
        let text = body.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                guard let link = line.wholeMatch(of: /\s*!\[[^\]]*\]\(<?([^\s)>]+)>?(\s+"[^"]*")?\)\s*/)?.1 else { return true }
                return !(files ?? []).contains { link.contains("/files/\($0.id)") }
            }
            .joined(separator: "\n")
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// A file attached to a comment.
nonisolated struct CommentFile: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String?
    let mime: String?

    var isImage: Bool { mime?.hasPrefix("image/") ?? false }
}

nonisolated enum AyonDate {
    /// AYON sends microseconds, which Foundation's ISO 8601 parser does not reliably accept.
    static func parse(_ text: String?) -> Date? {
        guard var text else { return nil }
        text = text.replacing(/\.\d+/, with: "")
        if text.wholeMatch(of: /.*(Z|[+-]\d\d:?\d\d)/) == nil { text += "Z" }
        return try? Date(text, strategy: .iso8601)
    }
}
