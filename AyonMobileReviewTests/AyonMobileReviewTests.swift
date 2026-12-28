import CoreMedia
import Foundation
import Testing
import UIKit
@testable import AyonMobileReview

struct AyonMobileReviewTests {
    @Test(arguments: [
        ("ayon.studio.com", "", ["https://ayon.studio.com", "http://ayon.studio.com"]),
        (" 192.168.1.5 ", "5000", ["https://192.168.1.5:5000", "http://192.168.1.5:5000"]),
        ("ayon.local:5000", "", ["https://ayon.local:5000", "http://ayon.local:5000"]),
        ("http://ayon.local:5000/", "", ["http://ayon.local:5000"]),
        ("HTTPS://ayon.studio.com/login", "8443", ["https://ayon.studio.com:8443"]),
        ("", "5000", []),
        ("ayon.local", "99999", []),
        ("ftp://ayon.local", "", []),
        ("user@ayon.local", "", []),
    ])
    func serverAddress(host: String, port: String, expected: [String]) {
        #expect(ServerAddress.candidates(host: host, port: port).map(\.absoluteString) == expected)
    }

    @Test func videoCacheExcess() {
        let sizes = ["a": 40, "b": 30, "c": 50]
        #expect(VideoCache.excess(sizes, in: ["a", "b", "c"], limit: 120) == [])
        #expect(VideoCache.excess(sizes, in: ["a", "b", "c"], limit: 100) == ["a"])
        #expect(VideoCache.excess(sizes, in: ["x", "b", "a"], adding: 20, limit: 100) == ["b", "a"])
    }

    @Test func listChoice() throws {
        let json = """
        [{"id": "1", "label": "Dailies", "entityType": "version", "entityListType": "generic", "active": true, "count": 3,
          "accessLevel": 20, "items": {"edges": [{"id": "a"}, {"id": "b"}]}},
         {"id": "2", "label": "Notes", "entityType": "version", "entityListType": "generic", "active": true, "count": 0,
          "accessLevel": 10, "items": {"edges": []}}]
        """
        let choices = try JSONDecoder().decode([ListChoice].self, from: Data(json.utf8))
        #expect(choices.map(\.entries) == [["a", "b"], []])
        #expect(choices.map(\.canChange) == [true, false])
        #expect(choices.map(\.list.canManage) == [false, false])
        #expect(choices.map(\.count) == [3, 0])
        #expect(choices[0].list.label == "Dailies")
        #expect(ListMembership.newID().wholeMatch(of: /[0-9a-f]{32}/) != nil)
    }

    @Test func searchInLists() {
        let product = Product(
            id: "1", name: "heavyRender", productType: "render", parents: ["assets", "hero"],
            latestVersion: .init(id: "2", name: "v005", status: "New", hasReviewables: true, updatedAt: nil))
        for search in ["heavy", "RENDER", "v005", "v5", "5", "hero heavy", " heavy  v005 "] {
            #expect(product.matches(search), "\(search)")
        }
        for search in ["", " ", "v006", "6", "heavy v004", "villain"] { #expect(!product.matches(search), "\(search)") }
    }

    @Test func accentColor() {
        for color in Appearance.choices { #expect(Appearance.readable(color) == color) }
        #expect(Appearance.readable(0xFFFFFF) == 0xFFFFFF)
        // Dark colors would not be visible on black.
        for color in [0x000000, 0x0000FF, 0x300000] {
            let readable = Appearance.readable(color)
            #expect([16, 8, 0].allSatisfy { readable >> $0 & 255 >= color >> $0 & 255 })
            #expect(Appearance.readable(readable) == readable)
        }
    }

    @Test func appIcons() {
        #expect(AppIcon.choices(alternates: []).map(\.title) == ["Example"])
        let icons = AppIcon.choices(alternates: ["ExampleIcon"])
        #expect(icons.map(\.name) == [nil, "ExampleIcon"])
        #expect(icons.map(\.preview) == ["Preview-AppIcon", "Preview-ExampleIcon"])
    }

    @Test func usesTheAddressTheServerForwardsTo() throws {
        func encrypted(_ server: String, _ answer: String) throws -> String {
            ServerAddress.encrypted(try #require(URL(string: server)), answeredBy: URL(string: answer)).absoluteString
        }
        #expect(try encrypted("http://ayon.example.com", "https://ayon.example.com/api/info") == "https://ayon.example.com")
        #expect(try encrypted("http://ayon.example.com:5000", "https://ayon.example.com/api/info") == "https://ayon.example.com")
        #expect(try encrypted("http://10.0.0.5:80", "https://10.0.0.5:8443/api/info") == "https://10.0.0.5:8443")
        #expect(try encrypted("http://ayon.example.com", "http://ayon.example.com/api/info") == "http://ayon.example.com")
        #expect(try encrypted("http://ayon.example.com", "https://other.example.com/api/info") == "http://ayon.example.com")
    }

    @Test func putsRemovedEntriesBack() throws {
        let items: [[String: Any]] = ["a", "b", "c", "d"].map {
            ["id": $0, "entityId": "version", "position": 7, "label": "take", "attrib": ["note": "x"], "createdBy": "ann"]
        }
        let entry = try #require(RemovedEntry("c", in: items))
        #expect(entry.position(in: ["a", "b", "d"]) == 2)
        #expect(entry.position(in: ["b", "a", "d"]) == 1)
        #expect(entry.position(in: ["new", "a", "d"]) == 2)
        #expect(entry.position(in: ["d"]) == 0)
        #expect(RemovedEntry("a", in: items)?.position(in: ["b", "c", "d"]) == 0)
        #expect(RemovedEntry("e", in: items) == nil)
        let body = try #require(JSONSerialization.jsonObject(with: entry.body(position: 2)) as? [String: Any])
        #expect(Set(body.keys) == ["id", "entityId", "position", "label", "attrib"])
        #expect(body["position"] as? Int == 2)
        #expect(body["attrib"] as? [String: String] == ["note": "x"])
    }

    @Test @MainActor func unreadableLogo() async {
        await #expect(throws: (any Error).self) { try await Appearance().setLogo(Data("no image".utf8)) }
    }

    @Test func folderTree() throws {
        let json = """
        {"folders": [
          {"id": "1", "name": "sh10", "folderType": "Shot", "parentId": "0", "path": "sq/sh10", "status": "In progress"},
          {"id": "2", "name": "sh2", "folderType": "Shot", "parentId": "0", "path": "sq/sh2", "status": "In progress"},
          {"id": "3", "name": "old", "folderType": "Shot", "parentId": "0", "path": "sq/old", "active": false},
          {"id": "0", "name": "sq", "label": "Sequence", "folderType": "Sequence", "parentId": null, "path": "sq"}
        ]}
        """
        let tree = FolderTree(try JSONDecoder().decode(FolderList.self, from: Data(json.utf8)).folders)
        let roots = tree.children(of: nil)
        #expect(roots.map(\.title) == ["Sequence"])
        #expect(tree.children(of: roots[0]).map(\.name) == ["sh2", "sh10"])

        #expect(tree.rows(expanded: []).map(\.folder.name) == ["sq"])
        let open = tree.rows(expanded: ["0"])
        #expect(open.map(\.folder.name) == ["sq", "sh2", "sh10"])
        #expect(open.map(\.depth) == [0, 1, 1])
        #expect(open.map(\.hasChildren) == [true, false, false])
        #expect(tree.ancestors(of: open[1].id).map(\.name) == ["sq"])
        #expect(tree.ancestors(of: "missing").isEmpty)
        #expect(tree.matches("SH1").map(\.name) == ["sh10"])
    }

    private func version(_ number: String, _ files: [(id: String, mime: String, label: String, ready: String, from: String?)]) throws -> ReviewVersion {
        let reviewables = files.map { file in
            """
            {"fileId": "\(file.id)", "filename": "\(file.id).mov", "label": "\(file.label)", "mimetype": "\(file.mime)",
             "availability": "\(file.ready)", "createdFrom": \(file.from.map { "\"\($0)\"" } ?? "null"),
             "mediaInfo": {}, "author": {"name": "ann", "fullName": null}}
            """
        }.joined(separator: ",")
        let json = """
        {"id": "version", "name": "v", "version": \(number), "status": "Approved", "reviewables": [\(reviewables)]}
        """
        return try JSONDecoder().decode(ReviewVersion.self, from: Data(json.utf8))
    }

    @Test func convertedCopyReplacesOriginal() throws {
        let version = try version("\"3\"", [
            ("original", "video/quicktime", "main", "conversionRequired", nil),
            ("converted", "video/mp4", "main", "ready", "original"),
            ("web", "video/webm", "web", "ready", nil),
            ("notes", "application/pdf", "notes", "unknown", nil),
        ])
        #expect(version.number == 3)
        #expect(version.viewable.map(\.id) == ["converted"])
    }

    @Test func reviewableKeepsLabelAcrossVersions() throws {
        let version = try version("2", [
            ("a", "video/quicktime", "beauty", "conversionRequired", nil),
            ("b", "video/mp4", "matte", "ready", nil),
            ("c", "video/mp4", "Wire", "ready", nil),
        ])
        #expect(version.reviewable(matching: "wire")?.id == "c")
        #expect(version.reviewable(matching: "gone")?.id == "b")
        #expect(version.reviewable(matching: nil)?.id == "b")
    }

    @Test(arguments: [
        ("video/mp4", #"{"frameRate": 30, "duration": 0.033333}"#, Reviewable.Kind.image),
        ("video/mp4", #"{"frameRate": 24, "duration": 0.083333}"#, .video),
        ("video/mp4", #"{"frameRate": 24}"#, .video),
        ("video/webm", #"{"frameRate": 30, "duration": 0.033333}"#, .unsupported),
    ])
    func singleFramesAreImages(mime: String, info: String, expected: Reviewable.Kind) throws {
        let json = Data(#"{"fileId": "1", "filename": "a", "mimetype": "\#(mime)", "mediaInfo": \#(info)}"#.utf8)
        #expect(try JSONDecoder().decode(Reviewable.self, from: json).kind == expected)
    }

    @Test func heroComesFirst() throws {
        let versions = [try version("1", []), try version("-2", []), try version("2", [])]
        #expect(versions.sorted { $0.sortKey > $1.sortKey }.map(\.number) == [-2, 2, 1])
    }

    @Test(arguments: [
        "2026-12-25T10:00:00.123456+00:00", "2026-12-25T10:00:00Z", "2026-12-25T10:00:00", "2026-12-25T12:00:00+02:00",
    ])
    func dates(text: String) {
        #expect(AyonDate.parse(text) == Date(timeIntervalSince1970: 1_798_192_800))
    }

    @Test(arguments: [23.976, 24, 25, 29.97, 30, 59.94, 60])
    func framesSurviveRoundTrip(rate: Double) {
        let clock = FrameClock(rate: rate, count: 5000)
        for index in 0..<5000 { #expect(clock.index(at: clock.time(of: index)) == index) }
    }

    @Test func frameSteps() {
        let clock = FrameClock(rate: 24, duration: 8)
        #expect(clock.count == 192)
        #expect(clock.step(from: 191, by: 1) == 0)
        #expect(clock.step(from: 0, by: -1) == 191)
        #expect(clock.step(from: 10, by: 1) == 11)
    }

    @Test(arguments: [("a/b.mp4", "b.mp4"), ("../../c.mov", "c.mov"), ("..", "reviewable"), ("x\\y.mp4", "y.mp4")])
    func downloadNames(filename: String, expected: String) throws {
        let json = try JSONEncoder().encode(["fileId": "1", "filename": filename, "mimetype": "video/mp4"])
        #expect(try JSONDecoder().decode(Reviewable.self, from: json).downloadName == expected)
    }

    @Test func comments() throws {
        let json = """
            [{"activityId": "a", "body": "Fix **this**\\nand [Ann](user:ann)", "createdAt": "2026-12-25T10:00:00Z",
              "author": {"name": "bob", "attrib": {"fullName": ""}}},
             {"activityId": "b", "body": "", "createdAt": "2026-12-25T10:00:00Z", "author": null}]
            """
        let comments = try JSONDecoder().decode([AyonMobileReview.Comment].self, from: Data(json.utf8))
        #expect(comments.map(\.authorName) == ["bob", "Unknown"])
        #expect(String(comments[0].text.characters) == "Fix this\nand Ann")
    }

    @Test func commentAttachments() throws {
        let json = #"""
            {"activityId": "a", "body": "Look\n![a.png](/api/projects/p/files/f1 \"image/png\")\n![x](https://example.com/x.png)",
             "createdAt": "2026-12-25T10:00:00Z", "author": null,
             "activityData": "{\"annotations\": [{\"id\": \"1\", \"composite\": \"f2\", \"transparent\": \"f3\"}]}",
             "files": [{"id": "f1", "name": "a.png", "mime": "image/png"}, {"id": "f2", "name": "b.png", "mime": "image/png"},
                       {"id": "f3", "name": "c.png", "mime": "image/png"}, {"id": "f4", "name": null, "mime": null}]}
            """#
        let comment = try JSONDecoder().decode(AyonMobileReview.Comment.self, from: Data(json.utf8))
        #expect(comment.attachments.map(\.id) == ["f1", "f2", "f4"])
        #expect(comment.attachments.filter(\.isImage).map(\.id) == ["f1", "f2"])
        #expect(String(comment.text.characters) == "Look\nx")
    }

    @Test func commentFramesAndDrawings() throws {
        func comment(_ data: String) throws -> AyonMobileReview.Comment {
            let json: [String: Any] = [
                "activityId": "a", "body": "", "createdAt": "2026-12-25T10:00:00Z", "activityData": data,
                "files": [["id": "f1", "name": "a.png", "mime": "image/png"], ["id": "f2", "name": "b.png", "mime": "image/png"]],
            ]
            return try JSONDecoder().decode(
                AyonMobileReview.Comment.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let drawn = try comment(
            #"{"annotations": [{"id": "1", "composite": "f1", "transparent": "f2", "range": [24, 24]}, {"transparent": "gone", "range": [3, 3]}]}"#)
        #expect(drawn.drawings.map(\.fileID) == ["f2"])
        #expect(drawn.drawings.map(\.frames) == [24...24])
        #expect(drawn.frames == 24...24)
        #expect(drawn.attachments.map(\.id) == ["f1"])
        #expect(try comment(#"{"startFrame": 40, "endFrame": 52}"#).frames == 40...52)
        // The end can be missing or wrong.
        #expect(try comment(#"{"startFrame": 40, "endFrame": 2}"#).frames == 40...40)
        #expect(try comment(#"{"startFrame": "x", "annotations": 5}"#).frames == nil)
    }

    @Test func undoesStrokes() {
        var history = StrokeHistory()
        let first = Stroke(shape: .line, color: 0xFF0000, width: 0.01, start: .zero)
        let second = Stroke(shape: .oval, color: 0x00FF00, width: 0.01, start: .zero)
        history.add(first)
        history.add(second)
        history.erase(first.id)
        #expect(history.strokes == [second])
        history.undo()
        #expect(history.strokes == [first, second])
        history.redo()
        #expect(history.strokes == [second] && !history.canRedo)
        history.undo()
        history.add(first)
        #expect(!history.canRedo && history.canUndo)
        #expect(!second.isVisible && first.isVisible)
    }

    @Test func drawsStrokesInTheSizeOfThePicture() throws {
        var arrow = Stroke(shape: .arrow, color: 0xFF0000, width: 0.02, start: CGPoint(x: 0.1, y: 0.5))
        arrow.add(CGPoint(x: 0.5, y: 0.1))
        arrow.add(CGPoint(x: 0.9, y: 0.5))
        #expect(arrow.points.count == 2)
        let size = CGSize(width: 400, height: 200)
        #expect(arrow.isHit(at: CGPoint(x: 200, y: 100), in: size, reach: 4))
        #expect(!arrow.isHit(at: CGPoint(x: 200, y: 150), in: size, reach: 4))
        let image = try #require(UIImage(data: DraftDrawing.render([arrow], on: nil, size: size))?.cgImage)
        #expect(image.width == 400 && image.height == 200)
        #expect(FrameDrawings.fits(CGSize(width: 1920, height: 1080), CGSize(width: 1280, height: 720)))
        #expect(!FrameDrawings.fits(CGSize(width: 1080, height: 1920), CGSize(width: 1280, height: 720)))
    }

    @MainActor @Test func showsDrawingsOnTheirFrame() {
        let drawings = FrameDrawings()
        let url = URL(filePath: "/x")
        drawings.items = [
            .init(id: "one", frames: 24...24, author: nil, url: url), .init(id: "many", frames: 20...30, author: nil, url: url),
        ]
        drawings.show(frame: 23, isPlaying: false, isStill: false)
        #expect(drawings.visible.map(\.id) == ["one", "many"])
        drawings.show(frame: 23, isPlaying: true, isStill: false)
        #expect(drawings.visible.map(\.id) == ["many"])
        drawings.show(frame: 40, isPlaying: false, isStill: false)
        #expect(drawings.visible.isEmpty)
    }

    @Test(arguments: [("IMG_1.jpg", "IMG_1.jpg"), ("Ünal \"1\".png", "nal 1.png"), ("照片.jpg", "image.jpg"), ("", "image")])
    func attachmentNames(name: String, expected: String) {
        #expect(AyonClient.headerName(name) == expected)
    }

    @MainActor @Test func versionsKeepTheirOrder() throws {
        let name = "version-order-tests"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        func versions(_ ids: String...) -> [ReviewVersion] {
            ids.map { ReviewVersion(.init(id: $0, name: $0, status: "", hasReviewables: true, updatedAt: nil)) }
        }
        let orders = VersionOrders(defaults: defaults)
        orders.save(["a", "c", "b"], of: "p", newestFirst: versions("c", "b", "a"))
        // Also after a restart, with a new version and without a deleted one.
        let later = VersionOrders(defaults: defaults)
        #expect(later.sorted(versions("d", "c", "a"), of: "p").map(\.id) == ["d", "a", "c"])
        #expect(later.sorted(versions("c", "b"), of: "q").map(\.id) == ["c", "b"])
        later.save(["c", "b", "a"], of: "p", newestFirst: versions("c", "b", "a"))
        #expect(later.sorted(versions("b", "d"), of: "p").map(\.id) == ["b", "d"])
    }

    @MainActor @Test func playlistKeepsPickedVersions() throws {
        let name = "playlist-tests"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let server = try #require(URL(string: "http://ayon.local:5000"))
        let project = try JSONDecoder().decode(Project.self, from: Data(#"{"name": "duck", "code": "dk"}"#.utf8))
        func item(_ id: String) -> PlaylistItem {
            PlaylistItem(project: project, product: Product(
                id: "product", name: "render", productType: "render", parents: ["sh10"],
                latestVersion: .init(id: id, name: id, status: "New", hasReviewables: true, updatedAt: nil)))
        }

        let playlist = Playlist(server: server, defaults: defaults)
        for id in ["a", "b", "a", "c"] { playlist.add(item(id)) }
        #expect(playlist.items.map(\.id) == ["a", "b", "c"])
        playlist.reorder(["c", "a", "b"])
        playlist.reorder(["c", "a"])
        #expect(playlist.items.map(\.id) == ["c", "a", "b"])
        playlist.remove("a")
        #expect(!playlist.contains("a"))
        playlist.add([item("b"), item("d"), item("e"), item("d")])
        #expect(playlist.items.map(\.id) == ["c", "b", "d", "e"])
        // Goes back to the order they were added in, also after a restart.
        let restarted = Playlist(server: server, defaults: defaults)
        #expect(restarted.isReordered)
        restarted.resetOrder()
        #expect(restarted.items.map(\.id) == ["b", "c", "d", "e"])
        #expect(!restarted.isReordered)
        playlist.remove(["d", "e", "x"])

        #expect(Playlist(server: server, defaults: defaults).items == [item("c"), item("b")])
        let other = try #require(URL(string: "http://other.local"))
        #expect(Playlist(server: other, defaults: defaults).items.isEmpty)
    }

    @MainActor @Test func ayonIcons() {
        for name in ["folder", "category", "smart_toy", "live_tv", "theaters", "movie", "layers", "subscriptions"] {
            #expect(MaterialSymbol.exists(name))
        }
        #expect(!MaterialSymbol.exists("not_an_icon"))
    }

    /// The colors come from the server's own function.
    @MainActor @Test func avatars() {
        #expect(Avatar.initials(user: "ann.lee", fullName: nil) == "AL")
        #expect(Avatar.initials(user: "ann", fullName: "Ann van Lee") == "AV")
        #expect(Avatar.hue(user: "ann", fullName: "Ann Lee") == 35)
        #expect(Avatar.hue(user: "admin", fullName: "") == 196)
    }

    @Test func notificationLinks() {
        #expect(Notifications.Link(["project": "duck", "product": "abc"])?.product == "abc")
        #expect(Notifications.Link(["project": "duck"])?.project == "duck")
        #expect(Notifications.Link(["project": "duck"])?.product == nil)
        #expect(Notifications.Link(["project": "duck", "product": "abc", "version": "def"])?.version == "def")
        #expect(Notifications.Link(["aps": [:]]) == nil)
    }

    @Test(arguments: [
        ("IMG_4127", "IMG_4127"), ("sh010 lake (final)", "sh010_lake_final_"), ("Ünal", "Unal"), ("..a.b-", "a.b"),
    ])
    func publishNames(text: String, expected: String) {
        let name = PublishName.clean(text)
        #expect(name == expected)
        #expect(PublishName.isValid(name))
        #expect(!PublishName.isValid("a b") && !PublishName.isValid("") && !PublishName.isValid("a."))
    }

    @Test func namesHaveNoSpaces() {
        #expect(NameField.withoutSpaces("hero ") == "hero")
        #expect(NameField.withoutSpaces(" my  hero\tref\n") == "my_hero_ref")
        #expect(NameField.withoutSpaces("  ") == "")
    }

    @Test func referenceTask() throws {
        let json = """
        [{"id": "1", "name": "reference", "taskType": "Generic"},
         {"id": "2", "name": "a", "taskType": "Reference", "active": false},
         {"id": "3", "name": "refs10", "taskType": "Reference", "active": true},
         {"id": "4", "name": "refs2", "label": "Refs", "taskType": "Reference", "active": true}]
        """
        let tasks = try JSONDecoder().decode([FolderTask].self, from: Data(json.utf8))
        #expect(FolderTask.reference(in: tasks)?.id == "4")
        #expect(FolderTask.reference(in: Array(tasks.prefix(2))) == nil)
    }

    @Test func taskProgress() throws {
        let json = """
        [{"name": "Not ready", "state": "not_started"}, {"name": "Ready", "state": "not_started"},
         {"name": "In progress", "state": "in_progress"}, {"name": "Review", "state": "in_progress"},
         {"name": "Approved", "state": "done"}, {"name": "On hold", "state": "blocked"}]
        """
        let statuses = try JSONDecoder().decode([Status].self, from: Data(json.utf8))
        func progress(_ names: [String]) -> TaskProgress {
            TaskProgress(names.enumerated().map {
                ProjectTask(
                    id: "\($0)", name: "a", label: nil, taskType: "FX", status: $1, assignees: [], folderId: "f", active: true)
            }, statuses: statuses)
        }
        let mixed = progress(["Not ready", "Gone", "On hold", "In progress", "Ready", "Approved", "Review", "Ready"])
        #expect(mixed.parts.map(\.status.name) == ["Approved", "Review", "In progress", "On hold", "Ready", "Not ready", "Gone"])
        #expect(mixed.parts.map(\.count) == [1, 1, 1, 1, 2, 1, 1])
        #expect(mixed.done == 1 && mixed.total == 8 && mixed.percent == 13)
        #expect(progress([]).percent == 0)
        #expect(progress(["Approved"]).percent == 100)
        #expect(progress(Array(repeating: "Approved", count: 299) + ["Ready"]).percent == 99)
        #expect(statuses.filter(\.isOpen).count == 4)

        let tasks = ["Approved", "Gone", "On hold", "Not ready", "Review", "In progress", "Ready", "Ready"].enumerated().map {
            ProjectTask(
                id: "\($0)", name: "\(9 - $0)", label: nil, taskType: "FX", status: $1, assignees: [], folderId: "f", active: true)
        }
        let sorted = ProjectTask.sorted(tasks, statuses: statuses)
        #expect(sorted.map(\.status) == ["Not ready", "Ready", "Ready", "Gone", "In progress", "Review", "On hold", "Approved"])
        #expect(sorted.map(\.name)[1...2] == ["2", "3"])

        let order = StatusOrder(statuses)
        func rank(_ names: String...) -> Double { order.rank(tasks.filter { names.contains($0.status) }) }
        #expect(rank("Not ready") < rank("Not ready", "Ready", "On hold"))
        #expect(rank("Ready") < rank("Not ready", "In progress"))
        #expect(rank("Not ready", "Approved") == rank("Not ready"))
        #expect(rank("Review") < rank("Approved", "On hold"))
    }

    @Test func taskPermissions() throws {
        func folder(_ path: String) -> Folder { Folder(id: path, name: path, folderType: "Shot", path: path) }
        let json = """
        {"create": {"enabled": true, "access_list": [{"access_type": "children", "path": "/shots"}]},
         "update": {"enabled": true, "access_list": [{"access_type": "assigned", "path": null},
                                                     {"access_type": "hierarchy", "path": "/assets/char"}]},
         "attrib_write": {"enabled": true, "attributes": [], "fields": ["status"]}}
        """
        var some = try JSONDecoder().decode(TaskPermissions.self, from: Data(json.utf8))
        #expect(some.dependsOnAssignments)
        some.assignedPaths = ["/shots/sh010"]
        #expect(some.canCreate(in: folder("shots/sh010")) && !some.canCreate(in: folder("shots")))
        #expect(!some.canCreate(in: folder("shots2/sh010")))
        #expect(some.canSetStatus(in: folder("/shots/sh010/fx")) && !some.canSetStatus(in: folder("/shots/sh020")))
        #expect(some.canSetStatus(in: folder("assets/char")) && !some.canSetStatus(in: folder("assets")))
        #expect(!some.canAssign(in: folder("assets/char")))
        let all = TaskPermissions.all
        #expect(!all.dependsOnAssignments && all.canCreate(in: folder("a")) && all.canAssign(in: folder("a")))
    }

    @Test func taskNames() {
        #expect(TaskName.suggestion(type: "Animation", taken: []) == "animation")
        #expect(TaskName.suggestion(type: "Cloth Sim", taken: ["Cloth_sim", "cloth_sim_2"]) == "cloth_sim_3")
        #expect(TaskName.problem("", taken: []) != nil)
        #expect(TaskName.problem("a.", taken: []) != nil)
        #expect(TaskName.problem("Polish", taken: ["polish"]) != nil)
        #expect(TaskName.problem("polish_2", taken: ["polish"]) == nil)
    }

    @Test func leastBusyArtistsFirst() {
        let artists = ["zoe", "adam", "mara"].map { Artist(name: $0, fullName: nil) }
        #expect(Artist.sorted(artists, taskCounts: ["adam": 2]).map(\.name) == ["mara", "zoe", "adam"])
    }

    @Test func newProductNames() {
        #expect(PublishName.problem("turntable", taken: ["Turntable"])?.contains("already exists") == true)
        #expect(PublishName.problem("turn table", taken: []) != nil)
        #expect(PublishName.problem("turntable_2", taken: ["turntable"]) == nil)
    }

    @Test func taskTypeFilter() async throws {
        let filter = try #require(await AyonClient.filter(taskTypes: ["Reference", "Anim \"2D\""]))
        let json = try #require(JSONSerialization.jsonObject(with: Data(filter.utf8)) as? [String: [[String: Any]]])
        let condition = try #require(json["conditions"]?.first)
        #expect(condition["key"] as? String == "task_type")
        #expect(condition["operator"] as? String == "in")
        #expect(condition["value"] as? [String] == ["Anim \"2D\"", "Reference"])
    }

    @Test func offersToChangeOnlyAllowedComments() throws {
        func user(_ json: String) throws -> CurrentUser { try JSONDecoder().decode(CurrentUser.self, from: Data(json.utf8)) }
        let json = #"{"activityId": "1", "body": "", "createdAt": "", "author": {"name": "mika"}}"#
        let comment = try JSONDecoder().decode(AyonMobileReview.Comment.self, from: Data(json.utf8))
        #expect(try user(#"{"name": "mika"}"#).canChange(comment))
        #expect(try !user(#"{"name": "robin", "data": {"isManager": true}}"#).canChange(comment))
        #expect(try user(#"{"name": "admin", "data": {"isAdmin": true}}"#).canChange(comment))
    }

    // MARK: News

    private func work(_ id: String) -> NewsItem.Work { .init(id: id, title: id, type: "Animation", folderID: "f", folder: "sh010") }

    private func news(_ id: String, _ change: NewsItem.Change, task: String, at seconds: Double, by author: String = "mika") -> NewsItem {
        NewsItem(id: id, change: change, subject: .task(work(task)), date: Date(timeIntervalSince1970: seconds), author: author)
    }

    private func news(_ id: String, _ change: NewsItem.Change = .version, product: String, version: String, at seconds: Double) -> NewsItem {
        let version = Product.Version(id: version, name: version, status: "", hasReviewables: true)
        return NewsItem(
            id: id, change: change,
            subject: .version(Product(id: product, name: product, productType: "render", parents: [], latestVersion: version)),
            date: Date(timeIntervalSince1970: seconds), author: "mika")
    }

    @Test func newsAboutOwnTasksOnly() {
        var assigned: [String: Date] = [:]
        let items = NewsItem.tasks(
            assignments: [
                news("1", .added, task: "a", at: 100), news("2", .removed, task: "b", at: 200),
                news("3", .added, task: "c", at: 100, by: "robin"),
            ],
            statuses: [
                news("before it was given", .status(from: nil, to: "x"), task: "a", at: 50),
                news("after", .status(from: nil, to: "x"), task: "a", at: 150),
                news("before it was taken", .status(from: nil, to: "x"), task: "b", at: 150),
                news("later", .status(from: nil, to: "x"), task: "b", at: 250),
            ],
            mine: [("a", "mika"), ("c", "robin"), ("d", "mika"), ("e", "robin")].map {
                .init(work: work($0.0), date: Date(timeIntervalSince1970: 90), author: $0.1)
            },
            user: "robin", since: .distantPast, assigned: &assigned)
        #expect(Set(items.map(\.id)) == ["1", "2", "after", "before it was taken", "created-d"])
        #expect(assigned["a"] == Date(timeIntervalSince1970: 100))
    }

    @MainActor @Test func newsUntilSeen() throws {
        let suite = "news-test"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        func page(_ items: [NewsItem]) -> NewsPage { .init(items: items, reached: .distantPast, assigned: [:]) }
        let old = [news("old", product: "p", version: "1", at: 1)]
        let all = old + [
            news("v2", product: "p", version: "2", at: 2), news("note", .comment(""), product: "p", version: "1", at: 3),
            news("q1", product: "q", version: "q1", at: 4), news("gone", .removed, task: "t", at: 5),
        ]

        let news = News(project: "a", defaults: defaults)
        news.show(page(old), key: "robin")
        #expect(news.unseen.isEmpty && news.unread.isEmpty)
        news.show(page(all), key: "robin")
        #expect(news.items.map(\.id) == ["gone", "q1", "note", "v2", "old"])
        #expect(news.productCounts == ["p": 2, "q": 1] && news.changedTasks == ["t"] && news.unread.count == 4)

        #expect(news.look(atProduct: "p", version: "1").map(\.id) == ["note"])
        #expect(news.look(atProduct: "p").map(\.id) == ["v2"])
        #expect(news.productCounts == ["q": 1] && news.unread == ["q1", "gone"])

        // The list clears the tasks, but products still have to be opened.
        #expect(news.list() == ["q1", "gone"])
        #expect(news.changedTasks.isEmpty && news.unread.isEmpty && news.productCounts == ["q": 1])

        let next = News(project: "a", defaults: defaults)
        next.show(page(all), key: "robin")
        #expect(next.unseen == ["q1"] && next.unread.isEmpty)
        // Someone else starts anew.
        let other = News(project: "a", defaults: defaults)
        other.show(page(all), key: "mika")
        #expect(other.unseen.isEmpty)
    }

    @MainActor @Test func feedStartsAtTheLatestVersion() throws {
        func versions(_ numbers: [Int]) throws -> [ReviewVersion] {
            let items = numbers.map { number in
                #"{"id":"\#(number)","name":"v\#(number)","version":"\#(number)","status":"","reviewables":[{"fileId":"f","filename":"a.mp4","mimetype":"video/mp4","availability":"ready"}]}"#
            }
            return try JSONDecoder().decode([ReviewVersion].self, from: Data("[\(items.joined(separator: ","))]".utf8))
        }
        func product(_ latest: Int) -> Product {
            Product(
                id: "p", name: "p", productType: "render", parents: [],
                latestVersion: .init(id: "\(latest)", name: "v\(latest)", status: "", hasReviewables: true, updatedAt: nil))
        }
        let post = FeedPost(product(3))
        #expect(post.versionID == "3" && post.versions.count == 1)
        post.show(try versions([3, 2, 1]))
        #expect(post.versions.map(\.id) == ["1", "2", "3"] && post.versionID == "3")
        // Someone who looks at the latest gets the next one, but not someone who looks at another.
        post.update(product(4))
        post.show(try versions([4, 3, 2, 1]))
        #expect(post.versionID == "4")
        post.versionID = "2"
        #expect(post.shown.latestVersion.id == "2")
        post.update(product(5))
        post.show(try versions([5, 4, 3, 2, 1]))
        #expect(post.versionID == "2" && post.versions.count == 5)
    }

    @MainActor @Test func productsOpenAsFeed() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ProductLayout.initial(defaults) == .feed)
        // What someone chose before there was a feed stays.
        defaults.set(true, forKey: "showsList")
        #expect(ProductLayout.initial(defaults) == .list)
        defaults.set(false, forKey: "showsList")
        #expect(ProductLayout.initial(defaults) == .grid)
    }

    @MainActor @Test func feedPlaysWhatIsInTheMiddle() {
        func place(_ distance: CGFloat) -> FeedFocus.Place {
            .init(frame: CGRect(x: 0, y: distance, width: 100, height: 50), distance: distance)
        }
        let focus = FeedFocus()
        focus.move("a", to: place(100))
        #expect(focus.productID == nil)
        focus.appear("a")
        focus.appear("b")
        focus.move("b", to: place(300))
        #expect(focus.productID == "a")
        #expect(focus.isPicture(at: CGPoint(x: 5, y: 310)) && !focus.isPicture(at: CGPoint(x: 5, y: 200)))
        // One that was tapped counts until the feed scrolls again.
        focus.pick("b")
        focus.move("b", to: place(290))
        #expect(focus.productID == "b")
        focus.move("b", to: place(280), at: .now + 2)
        #expect(focus.productID == "a")
        focus.disappear("a")
        #expect(focus.productID == "b" && !focus.isPicture(at: CGPoint(x: 5, y: 110)))
    }

    /// Browsers cannot show HEIC, so it has to become a JPEG.
    @Test func publishesPhotosAsJPEG() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 20)) }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appending(path: "IMG_1.HEIC")
        try #require(image.heicData()).write(to: original)
        let file = try await PublishFile.read(try PublishFile.copy(original))
        #expect(file.name == "IMG_1.jpg")
        #expect(file.mimeType == "image/jpeg")
        #expect(!file.isVideo && file.thumbnail != nil)
        #expect(try Data(contentsOf: file.url).starts(with: [0xFF, 0xD8]))
        file.delete()
        #expect(!FileManager.default.fileExists(atPath: file.url.path()))
        #expect(FileManager.default.fileExists(atPath: original.path()))
    }
}
