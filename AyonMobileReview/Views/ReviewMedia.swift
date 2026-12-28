import AVFoundation
import SwiftUI

/// Shows a video or image from AYON. Dragging sideways goes through the frames of a video, or to another version.
struct ReviewMedia: View {
    let playback: Playback
    let reviewable: Reviewable
    let url: URL
    let thumbnailURL: URL
    /// The smaller picture from the row of versions.
    let previewURL: URL
    let cookies: [HTTPCookie]
    let drawings: FrameDrawings
    let hidesDrawings: Bool
    let fittedHeight: CGFloat
    @Binding var isZoomed: Bool
    let neighbors: Neighbors
    /// Whether dragging slides to the neighbors instead of changing the frame.
    let slides: Bool
    let onTap: () -> Void

    /// The versions next to this one.
    struct Neighbors {
        struct Page: Equatable {
            let reviewable: Reviewable
            let url: URL
            let thumbnailURL: URL
            /// The smaller picture from the row of versions, which is there earlier.
            let previewURL: URL
        }

        let older: Page?
        let newer: Page?
        /// Goes to the newer (1) or older (-1) version.
        let flip: (Int) -> Void

        subscript(step: Int) -> Page? { step > 0 ? newer : older }
    }

    @Environment(Connection.self) private var connection
    @State private var dragStart: Int?

    /// How far a finger moves on the video to go one frame further.
    private static let pointsPerFrame: CGFloat = 8
    private static let imagePixels = 4096
    private static let thumbnailPixels = 1024

    private var isVideo: Bool { reviewable.kind == .video }

    var body: some View {
        ZoomableMedia(
            picture: playback.picture, next: playback.next, drawings: hidesDrawings ? [] : drawings.images,
            fittedHeight: fittedHeight, isZoomed: $isZoomed,
            onTap: onTap,
            onDrag: isVideo ? { drag($0) } : nil,
            pages: slides ? pages(neighbors) : nil
        )
        .overlay(alignment: .top) { status.frame(height: fittedHeight).allowsHitTesting(false) }
        .accessibilityElement()
        .accessibilityLabel(isVideo ? "Video" : "Reviewable image")
        .accessibilityAddTraits(isVideo ? AccessibilityTraits() : .isImage)
        .accessibilityAction { if isVideo { playback.togglePlaying() } }
        // The view stays the same for every version, so the last picture can stay until the next one is ready.
        .task(id: url) {
            if isVideo {
                let videos = connection.videos
                let file = await videos.open(reviewable.fileId)
                await playback.play(
                    file ?? url, cookies: cookies, opened: file == nil ? videos.takePlayer(reviewable.fileId) : nil)
            } else {
                if connection.images.cached(url, maxPixels: Self.imagePixels) == nil {
                    // Large images take a moment, so their thumbnail comes first.
                    async let thumbnail: Void = showThumbnail()
                    await playback.showImage { try await image(reviewable, url) }
                    await thumbnail
                } else {
                    await playback.showImage { try await image(reviewable, url) }
                }
            }
        }
        .task(id: [neighbors.newer, neighbors.older]) { await prepareNeighbors() }
        .background { DrawingWatcher(playback: playback, drawings: drawings, isStill: !isVideo) }
        .task(id: drawings.visible.map(\.id)) {
            await drawings.load(for: playback.picture?.size, with: connection.images)
        }
        .onDisappear {
            playback.close()
            connection.videos.stop(after: reviewable.fileId)
            isZoomed = false
        }
    }

    @ViewBuilder
    private var status: some View {
        if let error = playback.error {
            ContentUnavailableView(
                isVideo ? "Cannot Play This File" : "Cannot Show This Image",
                systemImage: isVideo ? "play.slash" : "photo", description: Text(error))
        } else if playback.isWaiting {
            DelayedProgress()
        }
    }

    private func image(_ reviewable: Reviewable, _ url: URL) async throws -> UIImage? {
        try await reviewable.isVideoFile
            ? connection.images.still(url, mimeType: reviewable.mimetype, maxPixels: Self.imagePixels)
            : connection.images.image(url, maxPixels: Self.imagePixels)
    }

    /// Shows the best small picture there is until the image is ready.
    private func showThumbnail() async {
        let images = connection.images
        let info = reviewable.mediaInfo
        let size = info?.width.flatMap { width in info?.height.map { CGSize(width: width, height: $0) } }
        if let thumbnail = images.cached(thumbnailURL, maxPixels: Self.thumbnailPixels) {
            playback.preview(thumbnail, size: size)
            return
        }
        if let preview = images.cached(previewURL, maxPixels: VersionStrip.thumbnailPixels) {
            playback.preview(preview, size: size)
        }
        if let thumbnail = try? await images.image(thumbnailURL, maxPixels: Self.thumbnailPixels), !Task.isCancelled {
            playback.preview(thumbnail, size: size)
        }
    }

    /// Loads what can be seen of the neighbors as soon as they slide in.
    private func prepareNeighbors() async {
        let pages = [neighbors.newer, neighbors.older].compactMap { $0 }
        guard !pages.isEmpty else { return }
        for page in pages {
            _ = try? await connection.images.image(page.thumbnailURL, maxPixels: Self.thumbnailPixels)
        }
        // Not for versions someone only passes by.
        guard (try? await Task.sleep(for: .seconds(0.5))) != nil else { return }
        for page in pages where page.reviewable.kind == .image && !Task.isCancelled {
            _ = try? await image(page.reviewable, page.url)
        }
    }

    private func pages(_ neighbors: Neighbors) -> MediaPages {
        MediaPages(
            exists: { neighbors[$0] != nil },
            fill: { step, view in if let page = neighbors[step] { fill(view, with: page) } },
            flip: { step, picture in
                drawings.hide()
                playback.cover(with: picture)
                neighbors.flip(step)
            }
        )
    }

    /// Shows the image, or the same frame of a video. Until that is there, the thumbnail has to do.
    private func fill(_ view: UIImageView, with page: Neighbors.Page) {
        let images = connection.images
        if page.reviewable.kind == .image, let image = images.cached(page.url, maxPixels: Self.imagePixels) {
            view.image = image
            return
        }
        view.image = images.cached(page.thumbnailURL, maxPixels: Self.thumbnailPixels)
            ?? images.cached(page.previewURL, maxPixels: VersionStrip.thumbnailPixels)
        let frame = playback.frame
        Task { [weak view] in
            if let thumbnail = try? await images.image(page.thumbnailURL, maxPixels: Self.thumbnailPixels) {
                view?.image = thumbnail
            }
            guard page.reviewable.kind == .video, view?.window != nil,
                  let still = try? await images.frame(
                      frame, of: connection.videos.file(page.reviewable.fileId) ?? page.url, maxPixels: 1920) else { return }
            view?.image = still
        }
    }

    private func drag(_ distance: CGFloat?) {
        guard let distance else {
            dragStart = nil
            return
        }
        if dragStart == nil {
            playback.pause()
            dragStart = playback.frame
        }
        playback.show((dragStart ?? 0) + Int(distance / Self.pointsPerFrame))
    }
}

/// Finds the drawings for the frame. On its own, so the rest is not redrawn with every frame.
private struct DrawingWatcher: View {
    let playback: Playback
    let drawings: FrameDrawings
    let isStill: Bool

    private struct Moment: Equatable {
        let items: [FrameDrawings.Item]
        let frame: Int
        let isPlaying: Bool
        let isWaiting: Bool
    }

    var body: some View {
        let state = Moment(
            items: drawings.items, frame: playback.frame, isPlaying: playback.isPlaying, isWaiting: playback.isWaiting)
        // After the update instead of within it, where a second change in the same moment would get lost.
        Color.clear.task(id: state) {
            if state.isWaiting {
                drawings.hide()
            } else {
                drawings.show(frame: state.frame, isPlaying: state.isPlaying, isStill: isStill)
            }
        }
    }
}

/// Stays hidden during short waits, so flipping through versions does not flicker.
struct DelayedProgress: View {
    @State private var isShown = false

    var body: some View {
        ProgressView()
            .opacity(isShown ? 1 : 0)
            .task { if (try? await Task.sleep(for: .seconds(0.5))) != nil { isShown = true } }
    }
}

/// The frame slider and buttons.
struct PlayerControls: View {
    /// A comment on a frame.
    struct Mark: Hashable {
        /// Counts from 0.
        let frame: Int
        let color: Color
    }

    let playback: Playback
    let marks: [Mark]
    let isFullScreen: Bool
    /// Whether they lie on top of the media.
    let isFloating: Bool
    @Binding var isChoosingSpeed: Bool
    let toggleFullScreen: () -> Void

    @Environment(Connection.self) private var connection
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    static let height: CGFloat = 44

    var body: some View {
        Group {
            // When the phone is sideways, the other buttons are next to the versions, which leaves more room for the slider.
            if verticalSizeClass == .compact {
                HStack(spacing: 8) {
                    playButton
                    previousButton
                    slider
                    nextButton
                }
            } else {
                VStack(spacing: 8) {
                    slider
                    // Without more space between the groups, so everything fits on narrow iPhones.
                    HStack(spacing: 0) {
                        HStack(spacing: 8) {
                            SpeedButton(playback: playback, isFloating: isFloating, isChoosing: $isChoosingSpeed)
                            MuteButton(playback: playback, isFloating: isFloating)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 8) {
                            previousButton
                            playButton
                            nextButton
                        }
                        HStack(spacing: 8) {
                            LoopButton(playback: playback, isFloating: isFloating)
                            FullScreenButton(isFullScreen: isFullScreen, isFloating: isFloating, action: toggleFullScreen)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
        }
        .controlSize(.small)
        // Switching versions of a paused frame is quick then, also for videos that are not stored.
        .task(id: playback.isPlaying ? nil : playback.frame) {
            guard !playback.isPlaying, (try? await Task.sleep(for: .seconds(0.3))) != nil else { return }
            connection.videos.updatePosition()
        }
    }

    private var slider: some View {
        HStack(spacing: 10) {
            Scrubber(playback: playback, marks: marks)
            // Sized for the last frame, so the slider keeps its width.
            Text("\(playback.frameCount) / \(playback.frameCount)")
                .hidden()
                .overlay(alignment: .trailing) { Text("\(playback.frame + 1) / \(playback.frameCount)") }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, isFloating ? 16 : 8)
        .frame(height: 30)
        // Only needed on top of the media.
        .background { if isFloating { Color.clear.clearGlass(.capsule) } }
    }

    // Holding one of these down keeps stepping.
    private var previousButton: some View {
        button("Previous Frame", "backward.frame.fill") { playback.step(by: -1) }
            .buttonRepeatBehavior(.enabled)
            .font(.subheadline)
    }

    private var nextButton: some View {
        button("Next Frame", "forward.frame.fill") { playback.step(by: 1) }
            .buttonRepeatBehavior(.enabled)
            .font(.subheadline)
    }

    private var playButton: some View {
        button(playback.isPlaying ? "Pause" : "Play", playback.isPlaying ? "pause.fill" : "play.fill") {
            playback.togglePlaying()
        }
        .font(.title3)
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        ControlButton(title: title, symbol: symbol, isFloating: isFloating, action: action)
    }
}

/// A thin line without a knob, like in Photos, that gets thicker under a finger. A drag can start anywhere on it.
private struct Scrubber: View {
    let playback: Playback
    let marks: [PlayerControls.Mark]

    /// The frame a drag started from.
    @State private var start: Int?
    /// Also ends when the system takes the touch away.
    @GestureState private var isTouched = false

    private var last: Int { max(playback.frameCount - 1, 1) }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.28))
                Rectangle().fill(.white).frame(width: width * CGFloat(playback.frame) / CGFloat(last))
            }
            .frame(height: start == nil ? 5 : 11)
            .clipShape(.capsule)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                ForEach(marks.filter { $0.frame < playback.frameCount }, id: \.self) { mark in
                    Circle()
                        .fill(mark.color)
                        .stroke(.white, lineWidth: 1.5)
                        .frame(width: 9, height: 9)
                        .offset(x: width * CGFloat(mark.frame) / CGFloat(last) - 4.5)
                }
            }
            // Easier to hit than it looks.
            .contentShape(Rectangle().inset(by: -7))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouched) { _, isTouched, _ in isTouched = true }
                    .onChanged { drag(by: $0.translation.width / width) }
                    .onEnded { value in
                        // A tap goes to that place, or to the comment there.
                        let isTap = abs(value.translation.width) < 3
                        let mark = isTap ? mark(at: value.location.x, width: width) : nil
                        if isTap { show(mark.map(CGFloat.init) ?? value.location.x / width * CGFloat(last)) }
                        finish(plays: mark == nil)
                    })
        }
        .onChange(of: isTouched) { if !isTouched { finish() } }
        .onDisappear { finish() }
        .accessibilityElement()
        .accessibilityLabel("Frame")
        .accessibilityValue("\(playback.frame + 1) of \(playback.frameCount)")
        .accessibilityAdjustableAction { playback.step(by: $0 == .increment ? 1 : -1) }
    }

    private func drag(by part: CGFloat) {
        if start == nil {
            playback.beginScrubbing()
            withAnimation(.snappy) { start = playback.frame }
        }
        if let start { show(CGFloat(start) + part * CGFloat(last)) }
    }

    private func show(_ position: CGFloat) {
        let frame = min(max(Int(position.rounded()), 0), last)
        if frame != playback.frame { playback.show(frame) }
    }

    private func mark(at x: CGFloat, width: CGFloat) -> Int? {
        let frames = marks.map(\.frame).filter { $0 < playback.frameCount }
        let distance = { (frame: Int) in abs(width * CGFloat(frame) / CGFloat(last) - x) }
        return frames.min { distance($0) < distance($1) }.flatMap { distance($0) < 14 ? $0 : nil }
    }

    /// Stays on the frame of a comment, so it can be looked at.
    private func finish(plays: Bool = true) {
        guard start != nil else { return }
        withAnimation(.snappy) { start = nil }
        if plays { playback.endScrubbing() }
    }
}

private struct ControlButton: View {
    let title: String
    let symbol: String
    let isFloating: Bool
    var isTinted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .foregroundStyle(isTinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: PlayerControls.height, height: PlayerControls.height)
                .contentShape(.circle)
                .modifier(ControlGlass(shape: .circle, isClear: isFloating))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}

struct FullScreenButton: View {
    let isFullScreen: Bool
    let isFloating: Bool
    let action: () -> Void

    var body: some View {
        ControlButton(
            title: isFullScreen ? "Exit Full Screen" : "Full Screen",
            symbol: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            isFloating: isFloating, action: action
        )
        .font(.footnote)
    }
}

struct MuteButton: View {
    let playback: Playback
    let isFloating: Bool

    var body: some View {
        ControlButton(
            title: playback.isMuted ? "Unmute" : "Mute",
            symbol: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", isFloating: isFloating
        ) { playback.isMuted.toggle() }
            .font(.footnote)
    }
}

/// Switches between playing one version again and again, and all of them one after the other.
struct LoopButton: View {
    let playback: Playback
    let isFloating: Bool

    var body: some View {
        ControlButton(
            title: "Loop", symbol: playback.playsAll ? "repeat" : "repeat.1", isFloating: isFloating,
            isTinted: playback.playsAll
        ) { playback.playsAll.toggle() }
            .font(.footnote.weight(.semibold))
            .accessibilityValue(playback.playsAll ? "All Versions" : "This Version")
    }
}

struct SpeedButton: View {
    let playback: Playback
    let isFloating: Bool
    @Binding var isChoosing: Bool

    var body: some View {
        Button { isChoosing = true } label: {
            Text(Self.name(of: playback.speed))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(playback.speed == 1 ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                .frame(width: PlayerControls.height, height: PlayerControls.height)
                .contentShape(.circle)
                .modifier(ControlGlass(shape: .circle, isClear: isFloating))
        }
        .accessibilityLabel("Speed")
        .accessibilityValue(Self.name(of: playback.speed))
        .popover(isPresented: $isChoosing) {
            SpeedPicker(playback: playback)
                .presentationCompactAdaptation(.popover)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .controlSize(.small)
        .onDisappear { isChoosing = false }
    }

    static func name(of speed: Double) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "x"
    }
}

/// Changes the speed while the video keeps playing.
private struct SpeedPicker: View {
    @Bindable var playback: Playback

    private static let range = 0.25...4.0
    private static let step = 0.25

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(SpeedButton.name(of: playback.speed)).font(.headline.monospacedDigit())
                Spacer()
                Button("Normal") { playback.speed = 1 }
                    .font(.subheadline)
                    .opacity(playback.speed == 1 ? 0 : 1)
                    .disabled(playback.speed == 1)
            }
            HStack(spacing: 12) {
                button("Slower", "minus", -Self.step)
                Slider(value: $playback.speed, in: Self.range, step: Self.step)
                    .accessibilityLabel("Speed")
                    .accessibilityValue(SpeedButton.name(of: playback.speed))
                button("Faster", "plus", Self.step)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func button(_ title: String, _ symbol: String, _ change: Double) -> some View {
        let speed = playback.speed + change
        return Button { playback.speed = speed } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 36, height: 36)
                .contentShape(.rect)
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(!Self.range.contains(speed))
    }
}

/// Glass that reacts to touches, clear on top of the media.
private struct ControlGlass<S: Shape>: ViewModifier {
    let shape: S
    let isClear: Bool

    func body(content: Content) -> some View {
        if isClear {
            content.clearGlass(shape, isInteractive: true)
        } else {
            content.glass(shape, isInteractive: true)
        }
    }
}

/// Shows the videos and images of a product one after the other, and counts in frames.
///
/// The next one opens underneath, on the same frame, and replaces the one before when it can be seen.
@Observable
final class Playback {
    struct Picture {
        let view: UIView
        let size: CGSize
    }

    private(set) var picture: Picture?
    /// Has to be on the screen to load, but must not be seen yet.
    private(set) var next: UIView?
    private(set) var frame = 0
    private(set) var frameCount = 0
    /// Also applies to the next video.
    private(set) var isPlaying = true
    /// Whether the sound and what follows are as chosen on the page of a product. Otherwise it starts without sound.
    @ObservationIgnored private let followsSettings: Bool
    private(set) var isWaiting = false
    private(set) var error: String?
    /// How fast videos play. Also applies to the next video.
    var speed = 1.0 {
        didSet {
            player?.defaultRate = Float(speed)
            if let player, player.timeControlStatus != .paused { player.rate = Float(speed) }
        }
    }

    /// Stays the same for all videos, also when the app is opened again.
    var isMuted = UserDefaults.standard.bool(forKey: mutedKey) {
        didSet {
            guard isMuted != oldValue else { return }
            if followsSettings { UserDefaults.standard.set(isMuted, forKey: Self.mutedKey) }
            updateSound()
        }
    }
    private static let mutedKey = "isMuted"

    /// Whether the next version follows at the end, instead of the same one again. Also stays the same.
    var playsAll = UserDefaults.standard.bool(forKey: playsAllKey) {
        didSet { if followsSettings, playsAll != oldValue { UserDefaults.standard.set(playsAll, forKey: Self.playsAllKey) } }
    }
    private static let playsAllKey = "playsAll"
    /// Counts the videos that got to their end while `playsAll` is on. Whoever shows them then goes on or starts over.
    private(set) var ends = 0
    @ObservationIgnored private var startsNextOver = false

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var hasAudioFocus = false
    @ObservationIgnored private var isGivingFocusBack = false
    @ObservationIgnored private var soundUpdate: Task<Void, Never>?
    @ObservationIgnored private var frames = FrameClock(rate: 24, count: 0)
    /// The frame to keep when switching. A shorter version shows its last frame instead.
    @ObservationIgnored private var wantedFrame = 0
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var failure: NSKeyValueObservation?
    @ObservationIgnored private var target: Int?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var resumesAfterScrubbing = false

    init(followsSettings: Bool = true) {
        self.followsSettings = followsSettings
        guard !followsSettings else { return }
        isMuted = true
        playsAll = false
    }

    /// Returns when the video plays without needing the network much, or there is none to play.
    func waitUntilLoaded() async {
        var loaded = 0.0
        var pauses = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            if isOpening { continue }
            guard let item = player?.currentItem, (item.asset as? AVURLAsset)?.url.isFileURL != true else { return }
            let end = item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? 0
            if item.isPlaybackBufferFull || end > item.duration.seconds - 0.5 { return }
            // A paused player stops loading at some point, without calling its buffer full.
            pauses = end == loaded && item.isPlaybackLikelyToKeepUp ? pauses + 1 : 0
            if pauses == 5 { return }
            loaded = end
        }
    }

    /// The time of the frame to keep when switching.
    var position: CMTime { frames.time(of: wantedFrame) }

    /// Plays until the surrounding task is cancelled. With a player that has the video open already, that starts earlier.
    func play(_ url: URL, cookies: [HTTPCookie], opened: AVPlayer? = nil) async {
        startOpening()
        let options = url.isFileURL ? [:] : [AVURLAssetHTTPCookiesKey: cookies]
        let item = opened?.currentItem ?? AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        let player = opened ?? AVPlayer(playerItem: item)
        player.isMuted = true
        item.preferredForwardBufferDuration = 0
        let screen = PlayerLayerView(player)
        next = screen
        do {
            // Not `isPlayable`, which is false for very large videos that do play.
            guard let track = try await item.asset.loadTracks(withMediaType: .video).first,
                  try await track.load(.isDecodable) else { throw PlaybackError.unsupported }
            let (rate, range) = try await track.load(.nominalFrameRate, .timeRange)
            let clock = FrameClock(rate: Double(rate), duration: range.duration.seconds)
            await Self.wait(item, \.status, until: { $0 != .unknown })
            try Task.checkCancellation()
            guard item.status == .readyToPlay else { throw item.error ?? PlaybackError.unsupported }
            var start = opened == nil ? 0 : -1
            // Again when someone went to another frame in the meantime.
            while clock.clamp(wantedFrame) != start {
                start = clock.clamp(wantedFrame)
                await player.seek(to: clock.time(of: start), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
            }
            await Self.wait(screen.playerLayer, \.isReadyForDisplay, until: { $0 })
            try Task.checkCancellation()

            stop()
            self.player = player
            frames = clock
            frameCount = clock.count
            frame = start
            picture = Picture(view: screen, size: item.presentationSize)
            next = nil
            isOpening = false
            isWaiting = false
        } catch {
            if !Task.isCancelled { fail(error) }
            return
        }
        failure = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                if let self, self.player?.currentItem === item { self.fail(item.error ?? PlaybackError.unsupported) }
            }
        }
        // Starts over at the end, or stays there until the next one is ready.
        player.actionAtItemEnd = .none
        player.defaultRate = Float(speed)
        updateSound()
        if isPlaying, !isGivingFocusBack { player.play() }
        observeTime(of: player)
        let ends = NotificationCenter.default.notifications(named: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        for await _ in ends.map({ _ in () }) {
            if playsAll { self.ends += 1 } else { await startOver() }
        }
    }

    func startOver() async {
        await player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Lets the next video start with its first frame, instead of the one that is on screen.
    func startNextOver() { startsNextOver = true }

    func showImage(_ load: () async throws -> UIImage?) async {
        startOpening()
        do {
            guard let image = try await load() else { throw PlaybackError.unsupported }
            try Task.checkCancellation()
            close()
            picture = Picture(view: UIImageView(image: image), size: image.size)
        } catch {
            if !Task.isCancelled { fail(error) }
        }
    }

    /// Shows a still picture of the next video or image until that is ready.
    func cover(with still: Picture) {
        picture = still
        next = nil
    }

    /// The same with a small version of the image that is on its way. Does nothing once that is there.
    /// `size` is the one of the image, so that zooming in goes on when it comes.
    func preview(_ image: UIImage, size: CGSize?) {
        guard isOpening else { return }
        cover(with: Picture(view: UIImageView(image: image), size: size ?? image.size))
    }

    /// Keeps the frame, and whether it plays, for the next video.
    func close() {
        stop()
        picture = nil
        next = nil
        frame = 0
        frameCount = 0
        isOpening = false
        isWaiting = false
        updateSound()
    }

    /// Stops music from other apps before a video gets audible, and lets it go on when none is anymore.
    private func updateSound() {
        if isMuted { player?.isMuted = true }
        let previous = soundUpdate
        soundUpdate = Task {
            await previous?.value
            let needsFocus = !isMuted && player != nil
            if needsFocus, !hasAudioFocus {
                await AudioFocus.shared.take()
                hasAudioFocus = true
            } else if !needsFocus, hasAudioFocus {
                // The audio system only lets go while nothing plays.
                isGivingFocusBack = true
                player?.pause()
                await AudioFocus.shared.giveBack()
                hasAudioFocus = false
                isGivingFocusBack = false
                if isPlaying, !isOpening { player?.play() }
            }
            player?.isMuted = isMuted || !hasAudioFocus
        }
    }

    /// Returns early when the surrounding task is cancelled.
    private static func wait<Object: NSObject, Value>(
        _ object: Object, _ keyPath: KeyPath<Object, Value> & Sendable, until isDone: @escaping @Sendable (Value) -> Bool
    ) async {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        let observation = object.observe(keyPath, options: .initial) { object, _ in
            if isDone(object[keyPath: keyPath]) { continuation.finish() }
        }
        for await _ in changes {}
        observation.invalidate()
    }

    private func startOpening() {
        isOpening = true
        isWaiting = true
        // May have changed on another page.
        if followsSettings {
            isMuted = UserDefaults.standard.bool(forKey: Self.mutedKey)
            playsAll = UserDefaults.standard.bool(forKey: Self.playsAllKey)
        }
        error = nil
        let startsOver = startsNextOver
        startsNextOver = false
        player?.pause()
        if startsOver {
            wantedFrame = 0
        } else if let player, isPlaying, !isSeeking, frameCount > 0 {
            wantedFrame = frames.index(at: player.currentTime())
        }
    }

    private func stop() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        failure = nil
        target = nil
        player?.pause()
        player = nil
    }

    private func fail(_ error: any Error) {
        close()
        self.error = error.localizedDescription
    }

    private func setPlaying(_ plays: Bool) {
        if isOpening || isGivingFocusBack {
            isPlaying = plays
        } else if plays {
            player?.play()
        } else if let player {
            player.pause()
            // The picture can be a frame ahead of the last count.
            if isPlaying, !isSeeking { show(frames.index(at: player.currentTime())) }
        }
    }

    func pause() { setPlaying(false) }

    /// Plays this video, or the next one when there is none.
    func resume() { if player == nil { isPlaying = true } else { setPlaying(true) } }

    func togglePlaying() {
        if !isPlaying, frame >= frameCount - 1 { show(0) }
        setPlaying(!isPlaying)
    }

    func beginScrubbing() {
        resumesAfterScrubbing = isPlaying
        pause()
    }

    func endScrubbing() {
        if resumesAfterScrubbing { setPlaying(true) }
    }

    func step(by offset: Int) {
        guard frameCount > 0 else { return }
        pause()
        show(frames.step(from: frame, by: offset))
    }

    /// Shows exactly this frame. Fast scrubbing skips frames the player has no time for.
    func show(_ index: Int) {
        guard frameCount > 0 else { return }
        frame = frames.clamp(index)
        wantedFrame = frame
        target = frame
        guard !isSeeking else { return }
        isSeeking = true
        Task {
            while let next = target, let player {
                target = nil
                await player.seek(to: frames.time(of: next), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            isSeeking = false
        }
    }

    private func observeTime(of player: AVPlayer) {
        // Also called whenever playback starts, stops or jumps.
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.update(time) }
        }
    }

    private func update(_ time: CMTime) {
        guard let player, !isOpening, !isGivingFocusBack else { return }
        let status = player.timeControlStatus
        // Only when they change, because every change redraws the screen.
        if isPlaying != (status != .paused) { isPlaying.toggle() }
        if isWaiting != (status == .waitingToPlayAtSpecifiedRate) { isWaiting.toggle() }
        if isPlaying, !isSeeking, frameCount > 0 {
            frame = frames.index(at: time)
            wantedFrame = frame
        }
    }
}

private enum PlaybackError: LocalizedError {
    case unsupported

    var errorDescription: String? { "The format is not supported." }
}

/// Converts between time and frame numbers, which start at 0.
nonisolated struct FrameClock {
    let rate: Double
    let count: Int

    init(rate: Double, count: Int) {
        self.rate = rate > 0 ? rate : 24
        self.count = count
    }

    init(rate: Double, duration: Double) {
        let rate = rate > 0 ? rate : 24
        self.init(rate: rate, count: duration.isFinite ? max(Int((duration * rate).rounded()), 1) : 1)
    }

    func clamp(_ index: Int) -> Int { min(max(index, 0), max(count - 1, 0)) }

    /// Goes on at the other end.
    func step(from index: Int, by offset: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + offset) % count + count) % count
    }

    /// The middle of the frame, so rounding never lands on the one before.
    func time(of index: Int) -> CMTime {
        CMTime(seconds: (Double(index) + 0.5) / rate, preferredTimescale: 600_000)
    }

    func index(at time: CMTime) -> Int {
        guard time.isNumeric else { return 0 }
        return clamp(Int((time.seconds * rate + 0.01).rounded(.down)))
    }
}
