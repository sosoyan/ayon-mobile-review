import SwiftUI

/// What the page around the feed has to know about it.
@Observable
final class FeedLink {
    /// Knows where the pictures are.
    @ObservationIgnored weak var focus: FeedFocus?
}

/// The products below each other like posts. The one in the middle plays by itself, and its versions are next to each other.
struct FeedView: View {
    let store: ProjectStore
    let products: [Product]
    let scroller: ScrollViewProxy
    let link: FeedLink
    /// Opens the version on the page of its product, unless a finger just moved something.
    let open: (Product, ReviewStart) -> Bool
    let loadMore: (Product) async -> Void

    /// What plays.
    struct Target: Hashable {
        let product: String
        let version: String
        let file: Reviewable
    }

    @Environment(Connection.self) private var connection
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MobileData.savesKey) private var savesMobileData = false
    @State private var focus = FeedFocus()
    /// Starts without sound, whatever was chosen on the page of a product.
    @State private var playback = Playback(followsSettings: false)
    @State private var playing: Target?
    @State private var lastProduct: String?
    /// Someone stopped it, so it stays that way until the next one.
    @State private var isPaused = false
    /// The version to play although that uses mobile data.
    @State private var tapped: String?
    @State private var isOnScreen = false
    @State private var width: CGFloat = 0
    @State private var openDrawing: OpenDrawing?
    /// Opens when the drawing for a comment on it is done.
    @State private var drawn: FeedPost?

    /// Whether videos wait for a tap.
    private var waits: Bool { savesMobileData && MobileData.shared.isUsed }

    var body: some View {
        LazyVStack(spacing: 14) {
            ForEach(products) { product in
                let post = store.post(product)
                FeedPostView(
                    store: store, product: product, post: post, focus: focus, playback: playback,
                    playing: playing?.product == product.id ? playing : nil, width: width, waits: waits,
                    open: { leave(for: post, to: $0) },
                    play: { play(post) },
                    draw: { draw(on: post) })
                    .id(product.id)
                    .task { await loadMore(product) }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
            let isTurned = width != 0
            width = new
            // Everything has another height now, so go back to the same post.
            guard isTurned, let id = focus.keep() else { return }
            Task {
                // The post may have been pushed off the screen. It has to be there before its picture is found.
                scroller.scrollTo(id, anchor: .top)
                try? await Task.sleep(for: .milliseconds(20))
                scroller.scrollTo(FeedPictureID(product: id), anchor: .center)
            }
        }
        .onAppear {
            isOnScreen = true
            link.focus = focus
        }
        .onDisappear {
            isOnScreen = false
            stop()
        }
        .task(id: wanted) { await run(wanted) }
        .task(id: focusedVersion) {
            // Not for those someone only passes by.
            guard let id = focusedVersion, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            store.news.look(atPictureOf: id)
        }
        .task { if store.artists.isEmpty { try? await store.loadArtists() } }
        .onChange(of: scenePhase) {
            // iOS pauses videos when the app is left.
            if scenePhase == .active, isOnScreen, playing != nil, !isPaused { playback.resume() }
        }
        .fullScreenCover(item: $openDrawing) {
            // To the comment it belongs to.
            if let drawn {
                leave(for: drawn, to: .page)
            } else if !isPaused {
                playback.resume()
            }
            drawn = nil
        } content: { open in
            DrawingView(open: open) { drawing in
                open.finish(with: drawing)
                if drawing == nil { drawn = nil }
            }
            .environment(connection)
        }
    }

    // MARK: Playing

    private var focused: FeedPost? {
        products.first { $0.id == focus.productID }.map(store.post)
    }

    private var focusedVersion: String? { isOnScreen ? focused?.versionID : nil }

    private var wanted: Target? {
        guard isOnScreen, let post = focused, let file = post.version.reviewable(matching: nil), file.kind == .video,
              !waits || tapped == post.versionID else { return nil }
        return Target(product: post.product.id, version: post.versionID, file: file)
    }

    private func run(_ target: Target?) async {
        guard playing == nil || playing != target else { return }
        stop()
        guard let target else { return }
        isPaused = false
        // Not for those someone only passes by.
        guard (try? await Task.sleep(for: .seconds(0.2))) != nil else { return }
        // Another version goes on with the same frame, and another product starts at the beginning.
        if target.product != lastProduct { playback.startNextOver() }
        lastProduct = target.product
        playback.resume()
        playing = target
        let (videos, client, id) = (connection.videos, store.client, target.file.fileId)
        let file = await videos.open(id)
        guard !Task.isCancelled else { return }
        let opened = file == nil ? videos.takePlayer(id) : nil
        async let next: Void = prepareNext(after: target)
        await playback.play(
            file ?? client.fileURL(project: store.project.name, fileID: id), cookies: client.mediaCookies, opened: opened)
        await next
    }

    private func stop() {
        guard let playing else { return }
        playback.close()
        connection.videos.stop(after: playing.file.fileId)
        self.playing = nil
    }

    /// Gets the video of the next post ready, but no more than that.
    private func prepareNext(after target: Target) async {
        // `play` has to start first, or there is nothing to wait for.
        try? await Task.sleep(for: .seconds(0.5))
        await playback.waitUntilLoaded()
        guard !Task.isCancelled, !waits, let index = products.firstIndex(where: { $0.id == target.product }),
              products.indices.contains(index + 1) else { return }
        let post = store.post(products[index + 1])
        await post.load(store, orders: connection.versionOrders)
        guard !Task.isCancelled, let file = post.version.reviewable(matching: nil), file.kind == .video else { return }
        connection.videos.prepare([
            .init(reviewable: file, project: store.project.name, isOptional: savesMobileData),
        ]) { .zero }
    }

    /// The play button. It also moves the post to the middle.
    private func play(_ post: FeedPost) {
        if playing?.version == post.versionID, playback.error == nil {
            isPaused = playback.isPlaying
            playback.togglePlaying()
        } else {
            tapped = post.versionID
            focus.pick(post.product.id)
            withAnimation { scroller.scrollTo(FeedPictureID(product: post.product.id), anchor: .center) }
        }
    }

    // MARK: Actions

    private func leave(for post: FeedPost, to start: ReviewStart) {
        guard open(post.shown, start) else { return }
        // Now, because the page of the product may open the same video.
        isOnScreen = false
        stop()
    }

    private func draw(on post: FeedPost) {
        guard let file = post.version.reviewable(matching: nil), openDrawing == nil else { return }
        let isPlaying = playing?.version == post.versionID
        if isPlaying { playback.pause() }
        drawn = post
        openDrawing = OpenDrawing(
            connection: connection, store: store, product: post.product, version: post.version, file: file,
            frame: isPlaying ? playback.frame : 0, draft: nil)
    }
}

extension OpenDrawing {
    /// A frame of a video, or an image.
    init(
        connection: Connection, store: ProjectStore, product: Product, version: ReviewVersion, file: Reviewable,
        frame: Int, draft: DraftDrawing?
    ) {
        let url = store.client.fileURL(project: store.project.name, fileID: file.fileId)
        let isVideo = file.kind == .video
        let frame = draft?.frame ?? (isVideo ? frame : 0)
        self.init(
            store: store, versionID: version.id, frame: isVideo ? frame : nil, title: "\(product.name) \(version.name)",
            draft: draft ?? store.draftDrawings[version.id]?.first { $0.frame == frame }
        ) {
            if isVideo {
                return try await connection.images.frame(
                    frame, of: connection.videos.file(file.fileId) ?? url, maxPixels: 4096)
            }
            return try await file.isVideoFile
                ? connection.images.still(url, mimeType: file.mimetype, maxPixels: 4096)
                : connection.images.image(url, maxPixels: 4096)
        }
    }

    /// Keeps the drawing for the next comment on the version.
    func finish(with drawing: DraftDrawing?) {
        CommentThread().replace(draft, with: drawing, for: versionID, in: store)
        if drawing != nil, let frame, store.draftFrames[versionID] == nil { store.draftFrames[versionID] = frame }
    }
}

// MARK: - Post

/// Where the pictures of a post are, to scroll there.
private struct FeedPictureID: Hashable {
    let product: String
}

private struct FeedPostView: View {
    let store: ProjectStore
    let product: Product
    let post: FeedPost
    let focus: FeedFocus
    let playback: Playback
    /// What plays, when it is a version of this product.
    let playing: FeedView.Target?
    let width: CGFloat
    let waits: Bool
    let open: (ReviewStart) -> Void
    let play: () -> Void
    let draw: () -> Void

    @Environment(Connection.self) private var connection

    private var version: ReviewVersion { post.version }
    private var details: VersionDetails? { post.details[version.id] }
    private var comments: [Comment] { post.comments[version.id] ?? [] }
    private var news: Int { store.news.productCounts[product.id] ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            pictures.id(FeedPictureID(product: product.id))
            buttons
            words
            Divider().padding(.top, 14)
        }
        .frame(width: width == 0 ? nil : width)
        .onAppear {
            focus.appear(product.id)
            // They may have changed on the page of the product.
            for version in post.versions { if let known = store.comments[version.id] { post.comments[version.id] = known } }
        }
        .onDisappear { focus.disappear(product.id) }
        .task(id: product) {
            // Not for posts someone only passes by.
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            post.update(product)
            await post.load(store, orders: connection.versionOrders)
        }
        .task(id: [post.versionID, "\(news)"]) {
            let id = post.versionID
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil,
                  let comments = try? await store.client.comments(project: store.project.name, versionID: id) else { return }
            store.comments[id] = comments
            post.comments[id] = comments
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            if let author = details?.author {
                Avatar(user: author, fullName: store.fullName(of: author), size: 34)
            } else {
                Circle().fill(.quaternary).frame(width: 34, height: 34)
            }
            VStack(spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // Keeps its height until the name is here.
                    Text(details?.author.map { store.fullName(of: $0) ?? $0 } ?? " ").font(.footnote.bold())
                    // Without making the line higher.
                    NewBadge(count: news).padding(.vertical, -4)
                    Spacer(minLength: 0)
                    // Only to look at, so nobody changes the status by accident while scrolling. The page of the product has the menu.
                    let status = store.changedStatuses[version.id] ?? version.status
                    HStack(spacing: 5) {
                        Circle().fill(Color(hex: store.color(ofStatus: status)) ?? .secondary).frame(width: 7, height: 7)
                            .accessibilityElement()
                            .accessibilityLabel(status)
                        Text(version.name).font(.footnote.weight(.medium).monospacedDigit())
                    }
                    .layoutPriority(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(details?.createdAt.map(Self.text) ?? " ").layoutPriority(1)
                    Spacer(minLength: 6)
                    place
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
    }

    /// The last folders, and the task. The folder above goes first when there is no room.
    private var place: some View {
        let task = details?.task.map { product.parents.isEmpty ? $0 : " · \($0)" } ?? ""
        return ViewThatFits(in: .horizontal) {
            Text(product.parents.suffix(2).joined(separator: " / ") + task).fixedSize()
            HStack(spacing: 0) {
                // Shots often have their number at the end.
                Text(product.parents.last ?? "").truncationMode(.middle)
                Text(task).layoutPriority(1)
            }
        }
    }

    /// Like "2 hours ago" at first, and later the day.
    private static func text(_ date: Date) -> String {
        guard Date.now.timeIntervalSince(date) > 6 * 86400 else {
            return min(date, .now).formatted(.relative(presentation: .named))
        }
        let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(isThisYear ? .dateTime.day().month() : .dateTime.day().month().year())
    }

    // MARK: Pictures

    private var pictures: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(post.versions) { version in
                    picture(of: version).frame(width: width, height: width * 9 / 16)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: Binding { post.versionID } set: {
            guard let id = $0, id != post.versionID else { return }
            post.versionID = id
            focus.pick(product.id)
        })
        // Starts over at the chosen version when others come, or when the phone is turned.
        .id([AnyHashable(width), AnyHashable(post.versions.map(\.id))])
        .frame(height: width * 9 / 16)
        // Sideways, the other versions would show next to the camera.
        .clipped()
        .background(.black)
        .overlay(alignment: .bottom) { playerButtons }
        .overlay(alignment: .bottom) {
            if playing?.version == version.id { FeedProgress(playback: playback).allowsHitTesting(false) }
        }
        .onGeometryChange(for: FeedFocus.Place.self) { proxy in
            let shown = proxy.bounds(of: .scrollView(axis: .vertical)) ?? .zero
            return .init(frame: proxy.frame(in: .global), distance: abs(shown.midY - proxy.size.height / 2))
        } action: { focus.move(product.id, to: $0) }
    }

    private func picture(of version: ReviewVersion) -> some View {
        FeedPicture(
            store: store, product: product, version: version,
            playback: playing?.version == version.id ? playback : nil,
            loadsImage: focus.productID == product.id && post.versionID == version.id && !waits
        )
        .contentShape(.rect)
        .onTapGesture { open(.page) }
        .playlistMenu(PlaylistItem(project: store.project, product: post.shown))
        .accessibilityElement()
        .accessibilityLabel("\(product.name) \(version.name)")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var playerButtons: some View {
        if version.reviewable(matching: nil)?.kind == .video {
            let isPlaying = playing?.version == version.id
            HStack(spacing: 0) {
                button(
                    isPlaying && playback.isPlaying ? "Pause" : "Play",
                    isPlaying && playback.isPlaying ? "pause.fill" : "play.fill", action: play)
                Spacer()
                if isPlaying {
                    button(
                        playback.isMuted ? "Unmute" : "Mute",
                        playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                    ) { playback.isMuted.toggle() }
                }
            }
            .padding(.horizontal, 5)
            .padding(.bottom, 4)
        }
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.55), in: .circle)
                // Easier to hit than it looks.
                .frame(width: 40, height: 42)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: Below

    private var buttons: some View {
        let item = PlaylistItem(project: store.project, product: post.shown)
        let isPicked = connection.playlist.contains(item.id)
        return ZStack {
            position
            HStack(spacing: 4) {
                Button { open(.writing) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bubble.right")
                        if !comments.isEmpty { Text("\(comments.count)").font(.footnote.weight(.medium).monospacedDigit()) }
                    }
                    // In line with the words below.
                    .padding(.leading, 6)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .accessibilityLabel("Comments")
                .accessibilityValue("\(comments.count)")
                if version.reviewable(matching: nil) != nil { tool("Draw", "pencil.tip.crop.circle", action: draw) }
                Spacer()
                tool(isPicked ? "Remove from Playlist" : "Add to Playlist", isPicked ? "text.badge.checkmark" : "text.badge.plus") {
                    if isPicked { connection.playlist.remove(item.id) } else { connection.playlist.add(item) }
                }
                .foregroundStyle(isPicked ? Color.accentColor : .primary)
                tool("Full Screen", "arrow.up.left.and.arrow.down.right") { open(.fullScreen) }
            }
            .font(.system(size: 21, weight: .medium))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
    }

    private func tool(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(title)
    }

    /// Where the version is among the others.
    @ViewBuilder
    private var position: some View {
        let versions = post.versions
        if versions.count > 1, let index = versions.firstIndex(where: { $0.id == version.id }) {
            Group {
                if versions.count <= 9 {
                    HStack(spacing: 5) {
                        ForEach(versions.indices, id: \.self) { other in
                            Circle()
                                .fill(other == index ? Color.accentColor : .white.opacity(0.28))
                                .frame(width: other == index ? 7 : 5.5, height: other == index ? 7 : 5.5)
                        }
                    }
                } else {
                    Text("\(index + 1) / \(versions.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Version \(index + 1) of \(versions.count)")
            .accessibilityAdjustableAction { direction in
                let other = index + (direction == .increment ? 1 : -1)
                if versions.indices.contains(other) { post.versionID = versions[other].id }
            }
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(product.name).font(.footnote.bold()).lineLimit(1)
            if let note = details?.note { Text(note).font(.footnote).lineLimit(3) }
            if let comment = comments.first {
                Button { open(.page) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(Text(comment.authorName).bold())  \(summary(of: comment))").font(.footnote).lineLimit(1)
                        if comments.count > 1 {
                            Text("View all \(comments.count) comments").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
    }

    private func summary(of comment: Comment) -> String {
        let text = String(comment.text.characters).replacing("\n", with: " ")
        guard text.isEmpty else { return text }
        return comment.attachments.contains(where: \.isImage) ? "Image" : "File"
    }
}

/// The still picture of a version, and the video on top of it as soon as that plays.
private struct FeedPicture: View {
    let store: ProjectStore
    let product: Product
    let version: ReviewVersion
    /// Missing while something else plays.
    let playback: Playback?
    /// Whether to get an image in full, instead of only its small version.
    let loadsImage: Bool

    @Environment(Connection.self) private var connection
    @State private var image: UIImage?

    private static let pixels = 1600

    var body: some View {
        let latest = product.latestVersion
        let small = store.client.versionThumbnailURL(
            project: store.project.name, versionID: version.id, updatedAt: version.id == latest.id ? latest.updatedAt : nil)
        let file = version.reviewable(matching: nil)
        ZStack {
            if let playback { FeedPlayer(picture: playback.picture?.view, next: playback.next) }
            if playback?.picture == nil {
                RemoteImage(
                    url: file.map { store.client.fileThumbnailURL(project: store.project.name, fileID: $0.fileId) },
                    maxPixels: 1024, fits: true
                ) {
                    RemoteImage(url: small, maxPixels: VersionStrip.thumbnailPixels, fits: true) {
                        Image(systemName: Symbols.product(product.productType)).font(.title).foregroundStyle(.tertiary)
                    }
                }
                if let image { Image(uiImage: image).resizable().scaledToFit() }
                if playback?.error != nil {
                    Label("Cannot play this file", systemImage: "play.slash")
                        .font(.caption)
                        .padding(8)
                        .background(.black.opacity(0.6), in: .capsule)
                } else if playback != nil {
                    DelayedProgress()
                }
            }
        }
        .clipped()
        .task(id: loadsImage ? file : nil) {
            guard loadsImage, image == nil, let file, file.kind == .image,
                  (try? await Task.sleep(for: .seconds(0.2))) != nil else { return }
            let url = store.client.fileURL(project: store.project.name, fileID: file.fileId)
            image = try? await file.isVideoFile
                ? connection.images.still(url, mimeType: file.mimetype, maxPixels: Self.pixels)
                : connection.images.image(url, maxPixels: Self.pixels)
        }
    }
}

/// Holds the video, and the next one below it, which has to be on the screen to load.
private struct FeedPlayer: UIViewRepresentable {
    let picture: UIView?
    let next: UIView?

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ view: UIView, context: Context) {
        for old in view.subviews where old !== picture && old !== next { old.removeFromSuperview() }
        for (index, new) in [next, picture].compactMap(\.self).enumerated() {
            new.frame = view.bounds
            new.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.insertSubview(new, at: index)
        }
    }
}

/// On its own, because it changes with every frame.
private struct FeedProgress: View {
    let playback: Playback

    var body: some View {
        ZStack(alignment: .leading) {
            Color.white.opacity(0.25)
            Color.white.scaleEffect(
                x: playback.frameCount > 1 ? Double(playback.frame) / Double(playback.frameCount - 1) : 0, anchor: .leading)
        }
        .frame(height: 2.5)
        .opacity(playback.frameCount > 1 ? 1 : 0)
        .accessibilityHidden(true)
    }
}
