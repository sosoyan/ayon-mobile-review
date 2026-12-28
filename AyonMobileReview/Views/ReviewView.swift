import AVFoundation
import SwiftUI

/// How the page of a version opens.
enum ReviewStart {
    case page, writing, fullScreen
}

/// Plays the reviewables of a product and switches between its versions, or between the versions of the playlist.
struct ReviewView: View {
    private let startStore: ProjectStore
    private let startProduct: Product
    /// The version to start with, instead of the one shown on the card.
    private let openVersion: String?
    private let start: ReviewStart
    /// When set, its versions take the place of the versions of the product.
    private let playlist: Playlist?

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// From right to left in the row of thumbnails: newest first, unless someone changed the order.
    @State private var versions: [ReviewVersion]?
    /// The picked versions that have arrived.
    @State private var loaded: [String: ReviewVersion] = [:]
    @State private var versionID: String?
    @State private var reviewableID: String?
    @State private var error: String?
    /// What was new when the page opened, or came since. It stays marked until the page closes.
    @State private var new: [NewsItem] = []
    /// The versions that were on screen.
    @State private var seen: Set<String> = []
    @State private var isOnScreen = false
    @State private var hasStarted = false
    /// Until the field of the comment is active.
    @State private var startsWriting: Bool
    /// Opened in full screen, so the page is never shown without it.
    @State private var leavesWithFullScreen = false
    @State private var isLeaving = false
    @State private var download = Download()
    @State private var wantsFullScreen = false
    @State private var thread = CommentThread()
    @State private var drawings = FrameDrawings()
    @State private var openDrawing: OpenDrawing?
    @AppStorage("hidesDrawings") private var hidesDrawings = false
    @State private var representations: Result<[Representation], Error>?
    /// Why a status or comment was not saved.
    @State private var failure: String?
    @State private var playback = Playback()
    @State private var showsControls = true
    @State private var isChoosingSpeed = false
    @State private var isZoomed = false
    /// The same for a zoomed picture, which starts without them.
    @State private var showsZoomedControls = false
    /// Whether the menu of a thumbnail is open.
    @State private var holdsThumbnail = false
    /// Counts the moves of the thumbnails, because they should not disappear under a finger.
    @State private var stripMoves = 0
    /// Counts the swipes to other versions in full screen, each of which shows the version's name for a moment.
    @State private var flips = 0
    @State private var showsVersionName = false
    /// The version that came by itself, because the one before was over or the playlist starts with it.
    @State private var followedID: String?
    /// When the part below the player was last touched. The version on screen stays for a while then.
    @State private var lastTouch = Date.distantPast
    @State private var header = HeaderScroll()
    @State private var barHeight: CGFloat = 0
    /// How far a finger has pulled the screen down.
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var pull: CGFloat?
    @State private var isPulling = false
    /// Where the screen was let go to leave it.
    @State private var leftAt: CGFloat?
    @FocusState private var isWriting: Bool

    @Environment(Connection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(store: ProjectStore, product: Product, openVersion: String? = nil, start: ReviewStart = .page) {
        startStore = store
        startProduct = product
        self.openVersion = openVersion
        self.start = start
        playlist = nil
        _startsWriting = State(initialValue: start == .writing)
    }

    /// `first` is one of the picked versions, with the store of its project.
    init(playlist: Playlist, first: PlaylistItem, store: ProjectStore) {
        startStore = store
        startProduct = first.product
        openVersion = nil
        start = .page
        self.playlist = playlist
        _startsWriting = State(initialValue: false)
    }

    /// Those of the version on screen. Picked versions can be from different products and projects.
    private var store: ProjectStore { store(of: versionID) }
    private var product: Product { product(of: versionID) }

    private func store(of id: String?) -> ProjectStore {
        playlist?.items.first { $0.id == id }.map { connection.store(for: $0.project) } ?? startStore
    }

    private func product(of id: String?) -> Product {
        playlist?.items.first { $0.id == id }?.product ?? startProduct
    }

    /// Turning the phone sideways shows nothing but the media.
    private var isLandscape: Bool { verticalSizeClass == .compact }
    private var isFullScreen: Bool { isLandscape || wantsFullScreen || leavesWithFullScreen }
    /// Whether the media and the controls scroll away with what is below them.
    private var movesHeader: Bool { !isFullScreen && !isZoomed }

    /// Whether the controls and thumbnails lie on top of the media in full screen.
    private var showsBar: Bool { isZoomed ? showsZoomedControls : showsControls || reviewable == nil }
    private var hidesControls: Bool {
        isFullScreen && !isZoomed && showsControls && !isChoosingSpeed && !holdsThumbnail && playback.isPlaying
            // Also over the images of a sequence.
            && (reviewable?.kind == .video || playback.playsAll && followedID == versionID)
    }

    private var version: ReviewVersion? { versions?.first { $0.id == versionID } }
    private var reviewable: Reviewable? { version?.viewable.first { $0.id == reviewableID } }

    var body: some View {
        GeometryReader { geometry in
            let height = isFullScreen ? geometry.size.height : geometry.size.width * 9 / 16
            let headerHeight = height + (isWriting ? 0 : barHeight)
            ZStack(alignment: .top) {
                if !isFullScreen, let version {
                    information(version, top: geometry.safeAreaInsets.top, headerHeight: headerHeight)
                        .frame(height: geometry.size.height)
                        .opacity(isZoomed ? 0 : 1)
                        .allowsHitTesting(!isZoomed)
                        .accessibilityHidden(isZoomed)
                        .onChange(of: headerHeight, initial: true) { header.limit = $1 }
                }
                // Always as large as the screen, so zooming has room without a new layout.
                media(height: height)
                    // The same with and without the tab bar, which makes room while zooming.
                    .frame(
                        width: geometry.size.width, height: geometry.size.height + geometry.safeAreaInsets.bottom,
                        alignment: .top)
                    .background(alignment: .top) {
                        Color.black.frame(height: isFullScreen || isZoomed ? nil : height)
                    }
                    .contentShape(.accessibility, Rectangle().size(
                        width: geometry.size.width, height: isZoomed ? geometry.size.height : height))
                    .simultaneousGesture(headerDrag, isEnabled: movesHeader)
                    .simultaneousGesture(
                        swipeDown, isEnabled: !isZoomed && (playlist == nil || isFullScreen || isWriting))
                    // Tapping next to the comment stops writing.
                    .simultaneousGesture(TapGesture().onEnded { isWriting = false }, isEnabled: isWriting)
                    .scrollsAway(with: header, isEnabled: movesHeader)
                controls(mediaHeight: height)
                    .frame(height: geometry.size.height, alignment: .top)
                    .scrollsAway(with: header, isEnabled: movesHeader)
                    .offset(y: isZoomed ? geometry.size.height - height : 0)
                    // In full screen they can also show while zoomed in.
                    .opacity(isZoomed && !isFullScreen ? 0 : 1)
                    .allowsHitTesting(!isZoomed || isFullScreen)
                    .accessibilityHidden(isZoomed && !isFullScreen)
                if !isZoomed {
                    DrawingBadge(drawings: drawings, isHidden: $hidesDrawings)
                        .frame(height: isFullScreen ? nil : height, alignment: .bottom)
                        .padding(.top, isFullScreen ? 8 : 0)
                        .padding(.trailing, isFullScreen && showsBar ? 52 : 0)
                        .scrollsAway(with: header, isEnabled: movesHeader)
                    if isFullScreen, showsBar, reviewable != nil { fullScreenDrawButton }
                }
                // What scrolls away cannot be seen or tapped behind the title and the clock.
                Color.black
                    .frame(height: geometry.safeAreaInsets.top)
                    .offset(y: -geometry.safeAreaInsets.top)
                    .opacity(movesHeader ? 1 : 0)
                    .allowsHitTesting(movesHeader)
                    .accessibilityHidden(true)
                if isZoomed, !isFullScreen, showsBar {
                    floatingBar.frame(height: geometry.size.height, alignment: .bottom)
                }
            }
            .offset(y: isFullScreen ? 0 : leftAt ?? pull ?? 0)
            .overlay(alignment: .top) { if isFullScreen, showsVersionName, !showsBar, let version { versionName(version) } }
        }
        .onChange(of: pull != nil) {
            // Reset a moment later, because the end of the swipe still needs it.
            if pull != nil { isPulling = true } else { Task { isPulling = false } }
        }
        .onChange(of: isFullScreen) { showsControls = true }
        .onChange(of: isZoomed) {
            // Controls that are on screen stay there when zooming out.
            if !isZoomed, showsZoomedControls { showsControls = true }
            showsZoomedControls = false
        }
        .onChange(of: playback.isPlaying) { if !playback.isPlaying { showsControls = true } }
        .task(id: [hidesControls ? 1 : 0, stripMoves]) {
            guard hidesControls, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            withAnimation { showsControls = false }
        }
        .task(id: flips) {
            guard flips > 0, (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            withAnimation { showsVersionName = false }
        }
        .onChange(of: playback.ends) { playNext() }
        .task(id: pictureToPass) {
            guard pictureToPass != nil else { return }
            repeat {
                guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            } while isInUse
            playNext()
        }
        .task(id: reviewableID) { await prepareVideos() }
        .task(id: versionID) { await loadComments() }
        .task { await connection.loadUser() }
        .onAppear {
            // Not again when the page comes back.
            if start == .fullScreen, !hasStarted, !isFullScreen {
                toggleFullScreen()
                leavesWithFullScreen = true
            }
            hasStarted = true
        }
        .onAppear {
            isOnScreen = true
            lookAtNews()
        }
        .onDisappear { isOnScreen = false }
        .onChange(of: store.news.unseen) { lookAtNews() }
        .onChange(of: versionID) { lookAtNews() }
        // The comments on screen may be newer than the last look at what is new.
        .task { if playlist == nil { await store.news.load(connection) } }
        .task(id: versionID) { await loadRepresentations() }
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await loadComments() } } }
        .task(id: drawingItems) { drawings.items = drawingItems }
        .fullScreenCover(item: $openDrawing) { open in
            DrawingView(open: open) { finish(open, with: $0) }
        }
        .commentImages(thread, client: store.client) { failure = $0 }
        .sentComments(thread) { failure = $0 }
        .alert("Could Not Save", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
        } message: {
            Text(failure ?? "")
        }
        .toolbar(isFullScreen ? .hidden : .automatic, for: .navigationBar)
        .toolbar((isFullScreen || isZoomed) && !isLeaving ? .hidden : .automatic, for: .tabBar)
        .statusBarHidden(isFullScreen)
        .onChange(of: isLandscape) {
            guard !isLandscape else { return }
            wantsFullScreen = false
            // Turned while drawing, the page stays, or the drawing would be gone.
            if openDrawing != nil { leavesWithFullScreen = false }
            if leavesWithFullScreen {
                isLeaving = true
                showsControls = false
            }
        }
        // Back to where the full screen was opened. Not before the screen has turned, because until then the page
        // below has the wrong size and would jump.
        .background {
            TurnWatcher {
                if leavesWithFullScreen, isOnScreen, !isLandscape { dismiss() }
            }
        }
        .onChange(of: reviewableID) { download.cancel() }
        .onDisappear { download.cancel() }
        .sheet(item: $download.file) { file in
            ShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .navigationTitle(product.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if playlist != nil {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(product.name).font(.subheadline.bold()).truncationMode(.middle)
                        Text(version?.name ?? "").font(.caption2).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
            }
        }
        .onChange(of: playlist?.items) { if let playlist { arrange(playlist) } }
        // Again whenever the page comes back, because picked versions may have changed.
        .task(id: Set(playlist?.items.map(\.id) ?? [])) {
            if playlist != nil || versions == nil { await load() }
            await store.load()
        }
    }

    /// Goes back, the way a photo is closed in Photos. In full screen it only leaves that.
    private var swipeDown: some Gesture {
        // Global, because the screen moves along with the finger.
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($pull) { value, pull, _ in
                let (x, y) = (value.translation.width, value.translation.height)
                guard !isZoomed else {
                    pull = nil
                    return
                }
                // Scrolled up, it scrolls back instead.
                guard pull != nil || y > abs(x) * 1.5 && (isFullScreen || header.offset == 0) else { return }
                pull = max(y, 0)
            }
            .onEnded { value in
                guard !isZoomed, pull != nil || isPulling, value.predictedEndTranslation.height > 150 else { return }
                if isWriting {
                    isWriting = false
                } else if isFullScreen {
                    toggleFullScreen()
                } else {
                    leftAt = max(value.translation.height, 0)
                    dismiss()
                }
            }
    }

    /// The media and the controls scroll the list as well.
    private var headerDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { header.drag($0) }
            .onEnded { header.endDrag($0) }
    }

    @ViewBuilder
    private func media(height: CGFloat) -> some View {
        if let reviewable {
            ReviewMedia(
                playback: playback, reviewable: reviewable,
                url: store.client.fileURL(project: store.project.name, fileID: reviewable.fileId),
                thumbnailURL: store.client.fileThumbnailURL(project: store.project.name, fileID: reviewable.fileId),
                previewURL: thumbnailURL(versionID ?? ""), cookies: store.client.mediaCookies,
                drawings: drawings, hidesDrawings: hidesDrawings, fittedHeight: height, isZoomed: $isZoomed,
                neighbors: .init(older: page(-1), newer: page(1), flip: { flip(by: $0) }), slides: isFullScreen
            ) {
                // Only the play button plays and pauses.
                if isZoomed {
                    withAnimation { showsZoomedControls.toggle() }
                } else if isFullScreen {
                    withAnimation { showsControls.toggle() }
                }
            }
        } else {
            noMedia
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 40).onEnded { value in
                    let (x, y) = (value.translation.width, value.translation.height)
                    if isFullScreen, abs(x) > abs(y) { flip(by: x < 0 ? 1 : -1) }
                })
        }
    }

    /// Below the media, or on top of it in full screen.
    private func controls(mediaHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            if isFullScreen { Spacer(minLength: 0) } else { Spacer().frame(height: mediaHeight) }
            // While writing, only the media stays above the comment, because the keyboard needs the space.
            if isFullScreen ? showsBar : !isWriting {
                if isFullScreen {
                    floatingBar
                } else {
                    bar
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                        .simultaneousGesture(headerDrag, isEnabled: !holdsThumbnail)
                }
            }
        }
    }

    /// The comments and everything else about the version. It starts below the header, and scrolls that away.
    private func information(_ version: ReviewVersion, top: CGFloat, headerHeight: CGFloat) -> some View {
        List {
            Group {
                Section {
                    CommentRows(
                        store: store, versionID: version.id, thread: thread, playback: playback, user: connection.user,
                        new: Set(new.map(\.id)),
                        hasFrames: reviewable?.kind == .video, isWriting: $isWriting,
                        draw: reviewable == nil ? nil : { draw($0) },
                        showsFrame: { header.reveal(height: headerHeight) }
                    ) { send(version.id) }
                } header: {
                    Text("Comments").background { ScrollFinder { header.follow($0) } }
                }
                versionSection(version)
                if version.viewable.count > 1 { reviewablesSection(version) }
                if playlist == nil {
                    detailsSection(version)
                    representationsSection
                }
            }
            .listRowInsets(CommentRows.insets)
        }
        .font(.footnote)
        .controlSize(.small)
        .environment(\.defaultMinListRowHeight, 34)
        .listSectionSpacing(.compact)
        .contentMargins(.top, headerHeight, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .background {
            TouchWatcher {
                header.lastTouch = $0
                if $0.y > top + headerHeight - header.offset { lastTouch = .now }
            }
        }
        .task {
            // The field has to be on the screen first.
            for _ in 0..<20 where startsWriting {
                isWriting = true
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
                if isWriting { startsWriting = false }
            }
            startsWriting = false
        }
        .task(id: isWriting) {
            // The list only gets its new height when the keyboard is up.
            guard isWriting, (try? await Task.sleep(for: .seconds(0.4))) != nil else { return }
            header.scrollToTop()
        }
    }

    private func playerControls(isFloating: Bool) -> some View {
        PlayerControls(
            playback: playback, marks: marks, isFullScreen: isFullScreen, isFloating: isFloating,
            // The controls below the media are still there while others lie on top of it.
            isChoosingSpeed: isFloating == (isFullScreen || isZoomed) ? $isChoosingSpeed : .constant(false),
            toggleFullScreen: toggleFullScreen)
    }

    private var bar: some View {
        VStack(spacing: 8) {
            if reviewable?.kind == .video {
                playerControls(isFloating: false).padding(.horizontal, 10)
            }
            versionStrip
        }
        .padding(.top, 8)
        .background(.black)
    }

    /// Lies on top of the media in full screen, and while zoomed in.
    private var floatingBar: some View {
        VStack(spacing: 8) {
            if reviewable?.kind == .video { playerControls(isFloating: true) }
            versionStrip
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .clearGlass(RoundedRectangle(cornerRadius: 30))
                // Also without the buttons, so the row stays the same between videos and images.
                .padding(.leading, isLandscape ? 2 * (PlayerControls.height + 8) : 0)
                .padding(.trailing, isLandscape ? 2 * (PlayerControls.height + 8) : 0)
                .overlay {
                    if isLandscape, reviewable?.kind == .video {
                        HStack(spacing: 8) {
                            SpeedButton(playback: playback, isFloating: true, isChoosing: $isChoosingSpeed)
                            MuteButton(playback: playback, isFloating: true)
                            Spacer()
                            LoopButton(playback: playback, isFloating: true)
                            FullScreenButton(isFullScreen: true, isFloating: true, action: toggleFullScreen)
                        }
                    }
                }
        }
        .foregroundStyle(.white, .white.opacity(0.8))
        .contentShape(.rect)
        // Fingers between the controls do not reach the media.
        .onTapGesture {}
        .frame(maxWidth: 760)
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private var versionStrip: some View {
        if let versions, let version {
            VersionStrip(
                versions: versions, selection: version.id,
                // Picked versions need the width for their names.
                size: isFullScreen
                    ? CGSize(width: playlist == nil ? 66 : 88, height: 37) : CGSize(width: 88, height: 50),
                product: playlist == nil ? nil : { product(of: $0.id) },
                statusColor: { Color(hex: store(of: $0.id).color(ofStatus: $0.status)) ?? .secondary },
                thumbnailURL: thumbnailURL,
                playlistItem: playlistItem,
                held: { holdsThumbnail = $0 },
                moved: { stripMoves += 1 },
                isReady: { version in
                    guard let item = version.reviewable(matching: reviewable?.label) else { return true }
                    return item.kind == .image || connection.videos.isStored(item.fileId)
                },
                isNew: { version in
                    !seen.contains(version.id) && new.contains { $0.product?.latestVersion.id == version.id }
                },
                select: {
                    guard $0 != versionID else { return }
                    stripMoves += 1
                    select($0)
                },
                reorder: reorder
            )
            // On both sides, so the chosen version stays in the middle.
            .padding(.horizontal, isReordered ? 48 : 0)
            .overlay(alignment: .topTrailing) {
                if isReordered {
                    Button(action: resetOrder) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.footnote.bold())
                            .frame(width: 34, height: 34)
                            .glass(.circle, isInteractive: true)
                            .frame(width: 44, height: isFullScreen ? 49 : 62)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset Order")
                    .padding(.trailing, isFullScreen ? 0 : 5)
                }
            }
        }
    }

    private var isReordered: Bool {
        if let playlist { return playlist.isReordered }
        guard let versions, let usual = store.versions[product.id] else { return false }
        return versions.map(\.id) != usual.map(\.id)
    }

    /// Newest first again, or the order the playlist was put together in.
    private func resetOrder() {
        // Keeps the controls on screen in full screen.
        stripMoves += 1
        if let playlist {
            playlist.resetOrder()
        } else if let usual = store.versions[product.id] {
            versions = usual
            connection.versionOrders.save(usual.map(\.id), of: product.id, newestFirst: usual)
        }
    }

    /// `ids` are from left to right.
    private func reorder(_ ids: [String]) {
        if let playlist {
            playlist.reorder(ids)
        } else if let versions {
            let known = Dictionary(versions.map { ($0.id, $0) }) { $1 }
            let sorted = ids.reversed().compactMap { known[$0] }
            // Others came while the thumbnail was held.
            guard sorted.count == versions.count else { return }
            self.versions = sorted
            connection.versionOrders.save(
                sorted.map(\.id), of: product.id, newestFirst: store.versions[product.id] ?? [])
        }
    }

    private func toggleFullScreen() {
        let enters = !isFullScreen
        wantsFullScreen = enters
        if leavesWithFullScreen, !isLandscape {
            dismiss()
            return
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: enters ? .landscapeRight : .portrait))
    }

    @ViewBuilder
    private var noMedia: some View {
        if let error {
            LoadFailure(message: error) { await load() }
        } else if versions == nil || version.map(isLoading) == true {
            if let preview {
                Image(uiImage: preview).resizable().scaledToFit()
            } else {
                ProgressView()
            }
        } else {
            ContentUnavailableView {
                Label(
                    versions?.isEmpty == true ? "No versions"
                        : version?.reviewables.isEmpty == false ? "File not supported"
                        : "This version has no online reviewables",
                    systemImage: "eye.slash"
                )
            } actions: {
                // A notification can arrive before the publish has finished.
                Button("Check Again") { Task { await load() } }
            }
        }
    }

    private func versionSection(_ version: ReviewVersion) -> some View {
        Section {
            LabeledContent("Status") {
                VersionStatusMenu(store: store, status: version.status) { setStatus($0, of: version) }
                    // An open menu closes when the next version comes, so its choice never goes to that one.
                    .id(version.id)
            }
            if let reviewable {
                DownloadRow(download: download, reviewable: reviewable, store: store)
            }
        }
    }

    private func reviewablesSection(_ version: ReviewVersion) -> some View {
        Section("Reviewables") {
            ForEach(version.viewable) { item in
                Button { reviewableID = item.id } label: {
                    HStack(spacing: 12) {
                        RemoteImage(
                            url: store.client.fileThumbnailURL(project: store.project.name, fileID: item.fileId),
                            maxPixels: 240
                        ) {
                            Image(systemName: item.kind == .video ? "film" : "photo").foregroundStyle(.secondary)
                        }
                        .frame(width: 53, height: 30)
                        .clipShape(.rect(cornerRadius: 4))
                        Text(item.title).lineLimit(2)
                        Spacer()
                        if item.id == reviewableID { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
                .foregroundStyle(.primary)
            }
        }
    }

    private func detailsSection(_ version: ReviewVersion) -> some View {
        Section("Details") {
            if let folder = product.parents.last { LabeledContent("Folder", value: folder) }
            LabeledContent("Product type", value: product.productType)
            if let reviewable {
                if let author = reviewable.author?.fullName.nonEmpty ?? reviewable.author?.name {
                    LabeledContent("Author", value: author)
                }
                if let date = AyonDate.parse(reviewable.createdAt) {
                    LabeledContent("Submitted", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                if let info = reviewable.mediaInfo {
                    if let width = info.width, let height = info.height {
                        LabeledContent("Resolution", value: "\(width) × \(height)")
                    }
                    if reviewable.kind == .video, let rate = info.frameRate {
                        LabeledContent("Frame rate", value: "\(rate.formatted(.number.precision(.fractionLength(0...3)))) fps")
                    }
                }
            }
        }
    }

    /// The same list as in the web app: names and numbers of files.
    private var representationsSection: some View {
        Section("Representations") {
            switch representations {
            case .success(let list) where list.isEmpty:
                Text("No representation found").foregroundStyle(.secondary)
            case .success(let list):
                ForEach(list) { item in
                    LabeledContent(item.name, value: "\(item.fileCount) \(item.fileCount == 1 ? "file" : "files")")
                }
            case .failure(let error):
                Text(error.localizedDescription).foregroundStyle(.secondary)
            case nil:
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    /// The picture from the card, until the video or image is there.
    private var preview: UIImage? {
        guard product.latestVersion.hasReviewables, openVersion == nil || openVersion == product.latestVersion.id
        else { return nil }
        return connection.images.cached(thumbnailURL(product.latestVersion.id), maxPixels: VersionStrip.thumbnailPixels)
    }

    private func thumbnailURL(_ version: ReviewVersion) -> URL { thumbnailURL(version.id) }

    private func thumbnailURL(_ id: String) -> URL {
        let (store, latest) = (store(of: id), product(of: id).latestVersion)
        return store.client.versionThumbnailURL(
            project: store.project.name, versionID: id, updatedAt: id == latest.id ? latest.updatedAt : nil)
    }

    /// Picked versions also say what they are, because their numbers alone say little.
    private func label(_ version: ReviewVersion) -> String {
        guard playlist != nil else { return version.name }
        let product = product(of: version.id)
        return [product.name, product.parents.last, version.name].compactMap(\.self).joined(separator: "  ")
    }

    private func playlistItem(_ version: ReviewVersion) -> PlaylistItem {
        let product = product(of: version.id)
        let latest = product.latestVersion
        return PlaylistItem(
            project: store(of: version.id).project,
            product: Product(
                id: product.id, name: product.name, productType: product.productType, parents: product.parents,
                latestVersion: .init(
                    id: version.id, name: version.name, status: version.status,
                    hasReviewables: !version.viewable.isEmpty,
                    updatedAt: version.id == latest.id ? latest.updatedAt : nil)))
    }

    private func versionName(_ version: ReviewVersion) -> some View {
        HStack(spacing: 5) {
            Circle().fill(Color(hex: store.color(ofStatus: version.status)) ?? .secondary).frame(width: 7, height: 7)
            Text(label(version)).font(.footnote.bold().monospacedDigit())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .clearGlass(.capsule)
        .padding(.top, 12)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// The next newer (1) or older (-1) version that has something to show, in the order of the thumbnails.
    private func neighbor(_ step: Int) -> ReviewVersion? {
        guard let versions, let index = versions.firstIndex(where: { $0.id == versionID }) else { return nil }
        // They come newest first.
        let others = step > 0 ? Array(versions[..<index].reversed()) : Array(versions[(index + 1)...])
        return others.first { !$0.viewable.isEmpty }
    }

    private func page(_ step: Int) -> ReviewMedia.Neighbors.Page? {
        guard let version = neighbor(step), let item = version.reviewable(matching: reviewable?.label) else { return nil }
        let (client, project) = (store.client, store(of: version.id).project.name)
        return .init(
            reviewable: item, url: client.fileURL(project: project, fileID: item.fileId),
            thumbnailURL: client.fileThumbnailURL(project: project, fileID: item.fileId),
            previewURL: thumbnailURL(version))
    }

    private func flip(by step: Int) {
        guard let next = neighbor(step) else { return }
        select(next.id)
        showsVersionName = true
        flips += 1
    }

    /// Whether going to another version now would take something away.
    private var isBusy: Bool {
        isWriting || isZoomed || holdsThumbnail || download.progress != nil || download.file != nil || failure != nil
            || openDrawing != nil || thread.opened != nil || thread.choosesPhotos || thread.choosesFiles
            || thread.editing != nil || thread.deleting != nil
    }

    private var isInUse: Bool { Date.now.timeIntervalSince(lastTouch) < 10 || !isFullScreen && header.isAway }

    /// An image has no end, and neither has a video that cannot play. When one of them came by itself, it stays for a moment.
    private var pictureToPass: String? {
        guard playback.playsAll, playback.isPlaying, let versionID, versionID == followedID, !isBusy, !playback.isWaiting,
              reviewable?.kind == .image || playback.error != nil else { return nil }
        return versionID
    }

    /// Goes to the next version in the order of the thumbnails, and after the last to the first.
    private func playNext() {
        // The first one is on the left, and so the last here.
        let next = neighbor(1) ?? versions?.last { !$0.viewable.isEmpty }
        guard !isBusy, !isInUse, let next, next.id != versionID else {
            Task { await playback.startOver() }
            return
        }
        playback.startNextOver()
        select(next.id)
        followedID = next.id
        showsVersionName = true
        flips += 1
    }

    private func select(_ id: String) {
        guard let next = versions?.first(where: { $0.id == id }) else { return }
        let label = reviewable?.label
        followedID = nil
        versionID = id
        reviewableID = next.reviewable(matching: label)?.id
    }

    /// Shows the new status at once, and takes it back when AYON refuses it.
    private func setStatus(_ status: String, of version: ReviewVersion) {
        guard status != version.status else { return }
        let store = store(of: version.id)
        show(status, of: version.id)
        Task {
            do {
                try await store.client.setStatus(status, project: store.project.name, versionID: version.id)
            } catch {
                show(version.status, of: version.id)
                failure = error.localizedDescription
            }
        }
    }

    private func show(_ status: String, of id: String) {
        if let index = versions?.firstIndex(where: { $0.id == id }) { versions?[index].status = status }
        loaded[id]?.status = status
        store(of: id).show(status, of: id, productID: product(of: id).id)
    }

    private func send(_ versionID: String) {
        let store = store(of: versionID)
        Task {
            do {
                try await thread.send(store, versionID: versionID)
                isWriting = false
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    // MARK: Drawings

    /// The comments that are loaded, unless they still belong to the version before.
    private var comments: [Comment] { thread.versionID == versionID ? thread.comments ?? [] : [] }

    private var marks: [PlayerControls.Mark] {
        var known: Set<Int> = []
        return comments.compactMap { comment in
            guard let frame = comment.frames?.lowerBound, known.insert(frame).inserted else { return nil }
            return .init(
                frame: frame - 1,
                color: comment.author.map { Avatar.color(user: $0.name, fullName: $0.attrib?.fullName) } ?? .gray)
        }
    }

    /// Those in the comments, and the ones that are not sent yet.
    private var drawingItems: [FrameDrawings.Item] {
        guard let versionID else { return [] }
        let sent = comments.reversed().flatMap { comment in
            comment.drawings.map { drawing in
                FrameDrawings.Item(
                    id: drawing.fileID, frames: drawing.frames, author: comment.author,
                    url: store.client.fileURL(project: store.project.name, fileID: drawing.fileID))
            }
        }
        return sent + (store.draftDrawings[versionID] ?? []).map {
            .init(id: $0.layer.url.path(), frames: $0.frame + 1...$0.frame + 1, author: nil, url: $0.layer.url)
        }
    }

    /// The controls of the comment are not there in full screen.
    private var fullScreenDrawButton: some View {
        Button { draw(nil) } label: {
            Image(systemName: "pencil.tip.crop.circle")
                .font(.body)
                .frame(width: PlayerControls.height, height: PlayerControls.height)
                .clearGlass(.circle, isInteractive: true)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel("Draw")
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 8)
        .padding(.trailing, 10)
        .transition(.opacity)
    }

    /// Goes on with a drawing, or with the one on this frame, or starts a new one.
    private func draw(_ draft: DraftDrawing?) {
        guard let versionID, let version, let reviewable, openDrawing == nil else { return }
        let isVideo = reviewable.kind == .video
        // An image starts as a small picture.
        guard isVideo || !playback.isWaiting else { return }
        isWriting = false
        playback.pause()
        let frame = draft?.frame ?? (isVideo ? playback.frame : 0)
        if isVideo, playback.frame != frame { playback.show(frame) }
        let url = store.client.fileURL(project: store.project.name, fileID: reviewable.fileId)
        let still = (playback.picture?.view as? UIImageView)?.image
        openDrawing = OpenDrawing(
            store: store, versionID: versionID, frame: isVideo ? frame : nil, title: "\(product.name) \(version.name)",
            draft: draft ?? store.draftDrawings[versionID]?.first { $0.frame == frame }
        ) { [connection] in
            guard isVideo else { return still }
            return try await connection.images.frame(
                frame, of: connection.videos.file(reviewable.fileId) ?? url, maxPixels: 4096)
        }
    }

    private func finish(_ open: OpenDrawing, with drawing: DraftDrawing?) {
        thread.replace(open.draft, with: drawing, for: open.versionID, in: open.store)
        guard drawing != nil else { return }
        hidesDrawings = false
        if let frame = open.frame, open.store.draftFrames[open.versionID] == nil {
            open.store.draftFrames[open.versionID] = frame
        }
        // To the comment it belongs to.
        leavesWithFullScreen = false
        if isFullScreen { toggleFullScreen() }
    }

    /// Gets the videos ready that are likely to be next.
    private func prepareVideos() async {
        guard let versions, let index = versions.firstIndex(where: { $0.id == versionID }), let reviewable else { return }
        // Something to show of every version close by, however fast someone gets there.
        await withTaskGroup(of: Void.self) { group in
            for version in versions[max(index - 5, 0)...min(index + 5, versions.count - 1)] {
                let url = thumbnailURL(version)
                group.addTask {
                    _ = try? await connection.images.image(url, maxPixels: VersionStrip.thumbnailPixels)
                }
            }
        }
        await playback.waitUntilLoaded()
        guard !Task.isCancelled else { return }
        let items = versions.enumerated().compactMap { offset, version -> (distance: Int, reviewable: Reviewable, project: String)? in
            let item = offset == index ? reviewable : version.reviewable(matching: reviewable.label)
            guard let item, item.kind == .video, abs(offset - index) <= 3 else { return nil }
            return (abs(offset - index), item, store(of: version.id).project.name)
        }
        // First the neighbors, then this one for the way back, and then the others.
        let order = items.sorted { ($0.distance == 0 ? 1.5 : Double($0.distance)) < ($1.distance == 0 ? 1.5 : Double($1.distance)) }
        let videos = order.map {
            VideoCache.Item(reviewable: $0.reviewable, project: $0.project, isOptional: $0.distance > 1)
        }
        connection.videos.prepare(videos) { [playback] in playback.position }
    }

    private func loadRepresentations() async {
        // The Playlist page does not show them.
        guard playlist == nil else { return }
        representations = versionID.flatMap { store.representations[$0] }.map { .success($0) }
        guard let versionID, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        let result: Result<[Representation], Error>
        do {
            result = .success(try await store.client.representations(project: store.project.name, versionID: versionID))
        } catch {
            result = .failure(error)
        }
        // Another version was chosen in the meantime.
        guard !Task.isCancelled else { return }
        representations = result
        store.representations[versionID] = try? result.get()
    }

    /// Opening a product clears its badge. In the playlist, that takes looking at each version.
    private func lookAtNews() {
        guard isOnScreen else { return }
        if let versionID { seen.insert(versionID) }
        if playlist == nil {
            new += store.news.look(atProduct: product.id)
        } else if let versionID {
            new += store.news.look(atProduct: product.id, version: versionID)
        }
    }

    private func loadComments() async {
        if let versionID { await thread.load(store, versionID: versionID) }
    }

    private func load() async {
        if let playlist {
            await load(playlist)
            return
        }
        // Only when the newest version is among them.
        if versions == nil, openVersion == nil, let known = store.versions[product.id],
           known.contains(where: { $0.id == product.latestVersion.id }) {
            versions = connection.versionOrders.sorted(known, of: product.id)
            open(known)
        }
        do {
            let result = try await store.client.versions(project: store.project.name, productID: product.id)
            versions = connection.versionOrders.sorted(result, of: product.id)
            store.versions[product.id] = result
            store.updateStatuses(result.map { .init(id: $0.id, name: $0.name, status: $0.status, hasReviewables: true) })
            error = nil
            open(result)
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
    }

    // MARK: Playlist

    private func isLoading(_ version: ReviewVersion) -> Bool {
        playlist != nil && loaded[version.id] == nil && version.reviewables.isEmpty
    }

    private func load(_ playlist: Playlist) async {
        arrange(playlist)
        error = nil
        // One request for all versions of a product, first for the ones at the start.
        var groups: [[PlaylistItem]] = []
        var positions: [String: Int] = [:]
        for item in playlist.items {
            let key = "\(item.project.name)/\(item.product.id)"
            if let position = positions[key] {
                groups[position].append(item)
            } else {
                positions[key] = groups.count
                groups.append([item])
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for project in Set(playlist.items.map(\.project)) {
                group.addTask { await connection.store(for: project).load() }
            }
            // A whole list can be a lot, so only a few at once.
            for (position, items) in groups.enumerated() {
                if position >= 6 { await group.next() }
                group.addTask { await load(items, for: playlist) }
            }
        }
    }

    private func load(_ items: [PlaylistItem], for playlist: Playlist) async {
        guard let first = items.first else { return }
        let store = connection.store(for: first.project)
        do {
            let result = try await store.client.versions(project: first.project.name, productID: first.product.id)
            store.versions[first.product.id] = result
            for item in items {
                // It may have been deleted since.
                loaded[item.id] = result.first { $0.id == item.id } ?? ReviewVersion(item.product.latestVersion)
            }
            arrange(playlist)
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
    }

    /// Shows the picked versions in their order, and keeps the one on screen as long as it is among them.
    private func arrange(_ playlist: Playlist) {
        let items = playlist.items
        let position = versions.flatMap { old in Array(old.reversed()).firstIndex { $0.id == versionID } }
        versions = items.reversed().map { item in
            loaded[item.id]
                ?? connection.store(for: item.project).versions[item.product.id]?.first { $0.id == item.id }
                ?? ReviewVersion(item.product.latestVersion)
        }
        guard !items.isEmpty else { return }
        if let versionID, items.contains(where: { $0.id == versionID }) {
            if reviewable == nil {
                let followed = followedID
                select(versionID)
                followedID = followed
            }
        } else {
            // The next one takes the place of one that was removed.
            select(items[min(position ?? 0, items.count - 1)].id)
            // Nobody chose it, so an image at the start does not stay.
            followedID = versionID
        }
    }

    /// Chooses the version to start with, unless one that can be viewed is on screen.
    private func open(_ result: [ReviewVersion]) {
        guard reviewable == nil else { return }
        if playback.picture == nil, let preview {
            playback.cover(with: .init(view: UIImageView(image: preview), size: preview.size))
        }
        if let openVersion, result.contains(where: { $0.id == openVersion }) {
            select(openVersion)
            return
        }
        // Open the version shown on the card, or the newest one that can be viewed.
        let latest = result.first { $0.id == product.latestVersion.id }
        let newest = result.first { !$0.viewable.isEmpty }
        if let first = latest?.viewable.isEmpty == false ? latest : newest ?? latest ?? result.first {
            select(first.id)
        }
    }
}
