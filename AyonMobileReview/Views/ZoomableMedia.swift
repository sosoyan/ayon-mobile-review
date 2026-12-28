import AVFoundation
import SwiftUI

/// A video or image that zooms like in Photos.
///
/// It fits into the top part of its view, and uses all of the view when zoomed in.
struct ZoomableMedia: UIViewRepresentable {
    let picture: Playback.Picture?
    /// Loads behind the picture.
    let next: UIView?
    /// Lie on top of the picture.
    var drawings: [UIImage] = []
    let fittedHeight: CGFloat
    @Binding var isZoomed: Bool
    var onTap: () -> Void = {}
    /// How far a finger has moved sideways when not zoomed in, or nil when it is lifted.
    var onDrag: ((CGFloat?) -> Void)?
    /// When set, dragging sideways slides to another picture instead.
    var pages: MediaPages?

    func makeUIView(context: Context) -> MediaPager { MediaPager() }

    func updateUIView(_ pager: MediaPager, context: Context) {
        let view = pager.zoom
        view.onZoom = { zoomed in
            if isZoomed != zoomed { withAnimation(.snappy) { isZoomed = zoomed } }
        }
        view.onTap = onTap
        pager.onDrag = onDrag
        pager.pages = pages
        view.fittedHeight = fittedHeight
        view.show(picture?.view, next: next)
        view.drawings = drawings
        if let picture { view.mediaSize = picture.size }
    }
}

/// The pictures on the left (-1) and right (1).
struct MediaPages {
    let exists: (Int) -> Bool
    /// Puts a picture into the view, now or a moment later.
    let fill: (Int, UIImageView) -> Void
    /// The view has taken the place of the picture and stays until the real one is ready.
    let flip: (Int, Playback.Picture) -> Void
}

/// Slides from one picture to the next like Photos.
final class MediaPager: UIView {
    let zoom = ZoomView()
    var onDrag: ((CGFloat?) -> Void)?
    var pages: MediaPages?

    /// What is next to the picture while it moves.
    private var neighbors: [Int: UIView] = [:]
    private var animator: UIViewPropertyAnimator?
    private static let gap: CGFloat = 20

    init() {
        super.init(frame: .zero)
        addSubview(zoom)
        zoom.canPan = { [weak self] in self?.pages != nil || self?.onDrag != nil }
        zoom.onPan = { [weak self] in self?.panned($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoom.bounds.size != bounds.size else { return }
        finish()
        zoom.frame = bounds
    }

    /// Also while the picture is still on its way, so the next swipe can start anywhere.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Below the picture is something else, until it is zoomed in.
        bounds.contains(point) && (point.y <= zoom.fittedHeight || zoom.zoomScale > 1) ? zoom : nil
    }

    /// From one picture to the next, so that only one of them is on the screen at rest.
    private var distance: CGFloat { (window?.bounds.width ?? bounds.width) + Self.gap }

    private func panned(_ pan: UIPanGestureRecognizer) {
        let isMoving = pan.state == .began || pan.state == .changed
        let x = pan.translation(in: self).x
        guard let pages else {
            onDrag?(isMoving ? x : nil)
            return
        }
        // Another swipe can start before the last one has come to rest.
        if pan.state == .began { finish() }
        let step = x < 0 ? 1 : -1
        let exists = pages.exists(step)
        if isMoving {
            if exists, neighbors[step] == nil { addNeighbor(step, pages) }
            move(to: exists ? x : x * 0.3)
            return
        }
        let speed = pan.velocity(in: self).x
        let isFlick = abs(speed) > 300
        let flips = isFlick ? speed * x > 0 : abs(x) > bounds.width / 3
        if pan.state == .ended, exists, flips, let next = neighbors[step] as? UIImageView {
            // The next picture takes the place in the middle at once, so it can load during the rest of the way.
            neighbors[step] = nil
            next.transform = .identity
            let size = next.image?.size ?? zoom.mediaSize
            let last = UIView(frame: zoom.mediaFrame(in: self))
            zoom.moveMedia(to: last)
            last.center.x = bounds.midX - CGFloat(step) * distance
            insertSubview(last, belowSubview: zoom)
            neighbors.values.forEach { $0.removeFromSuperview() }
            neighbors = [-step: last]
            zoom.drawings = []
            zoom.show(next, next: nil)
            zoom.mediaSize = size
            zoom.layoutIfNeeded()
            move(to: x + CGFloat(step) * distance)
            pages.flip(step, Playback.Picture(view: next, size: size))
        }
        settle(speed: speed)
    }

    private func addNeighbor(_ step: Int, _ pages: MediaPages) {
        let view = UIImageView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: zoom.fittedHeight))
        view.contentMode = .scaleAspectFit
        view.center.x += CGFloat(step) * distance
        insertSubview(view, belowSubview: zoom)
        neighbors[step] = view
        pages.fill(step, view)
    }

    private func move(to x: CGFloat) {
        for view in [zoom] + neighbors.values { view.transform = CGAffineTransform(translationX: x, y: 0) }
    }

    private func settle(speed: CGFloat) {
        let x = zoom.transform.tx
        guard x != 0 else {
            finish()
            return
        }
        let timing = UISpringTimingParameters(dampingRatio: 1, initialVelocity: CGVector(dx: -speed / x, dy: 0))
        let animator = UIViewPropertyAnimator(duration: 0.4, timingParameters: timing)
        animator.addAnimations { self.move(to: 0) }
        animator.addCompletion { [weak self] _ in self?.finish() }
        self.animator = animator
        animator.startAnimation()
    }

    private func finish() {
        if let animator, animator.state == .active { animator.stopAnimation(true) }
        animator = nil
        move(to: 0)
        neighbors.values.forEach { $0.removeFromSuperview() }
        neighbors = [:]
    }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    var onZoom: (Bool) -> Void = { _ in }
    /// Tells how far it is zoomed in, once that stays.
    var onScale: (CGFloat) -> Void = { _ in }
    var onTap: () -> Void = {}
    var canPan: () -> Bool = { false }
    var onPan: (UIPanGestureRecognizer) -> Void = { _ in }
    var fittedHeight: CGFloat = 0 { didSet { if fittedHeight != oldValue { setNeedsLayout() } } }
    var mediaSize = CGSize.zero { didSet { if mediaSize != oldValue { setNeedsLayout() } } }

    var drawings: [UIImage] = [] {
        didSet {
            guard drawings != oldValue else { return }
            overlay.subviews.forEach { $0.removeFromSuperview() }
            for drawing in drawings {
                let view = UIImageView(image: drawing)
                view.frame = overlay.bounds
                view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                overlay.addSubview(view)
            }
        }
    }

    /// Holds the picture and the next one, and the drawings above them.
    private let media = UIView()
    private let overlay = UIView()
    private var pictures: [UIView] { media.subviews.filter { $0 !== overlay } }
    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let drag = UIPanGestureRecognizer()
    private let tapRules = TapRules()
    private var lastSize = CGSize.zero
    private var fittedSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        addSubview(media)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        media.addSubview(overlay)
        delegate = self
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        // Zoomed in, the media reaches the edges of the screen, also behind the title and around the camera.
        clipsToBounds = false

        doubleTap.addTarget(self, action: #selector(toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        tap.addTarget(self, action: #selector(tapped))
        tap.require(toFail: doubleTap)
        tap.delegate = tapRules
        addGestureRecognizer(tap)
        drag.addTarget(self, action: #selector(dragged))
        drag.maximumNumberOfTouches = 1
        addGestureRecognizer(drag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Leaves single fingers and taps to the picture.
    func drawsWithOneFinger() {
        for recognizer in [tap, doubleTap, drag] { removeGestureRecognizer(recognizer) }
        panGestureRecognizer.minimumNumberOfTouches = 2
        delaysContentTouches = false
    }

    /// From back to front.
    func show(_ picture: UIView?, next: UIView?) {
        let views = [next, picture].compactMap { $0 }
        guard views != pictures else { return }
        UIView.performWithoutAnimation {
            for view in pictures where !views.contains(view) { view.removeFromSuperview() }
            for view in views {
                view.frame = media.bounds
                view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                media.insertSubview(view, belowSubview: overlay)
            }
        }
    }

    func mediaFrame(in view: UIView) -> CGRect { media.convert(media.bounds, to: view) }

    /// Takes the picture out of here and puts it into another view of the same size.
    func moveMedia(to view: UIView) {
        guard let picture = pictures.last else { return }
        picture.frame = view.bounds
        view.addSubview(picture)
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let fitted = Self.fit(mediaSize, into: CGSize(width: bounds.width, height: fittedHeight))
        guard bounds.size != lastSize || fitted != fittedSize else { return }
        lastSize = bounds.size
        fittedSize = fitted
        zoomScale = 1
        drag.isEnabled = true
        UIView.performWithoutAnimation { media.frame = CGRect(origin: .zero, size: fitted) }
        contentSize = fitted
        // Far enough to see single pixels of large images.
        maximumZoomScale = max(8, 2 * mediaSize.width / max(fitted.width * traitCollection.displayScale, 1))
        place()
        // Not now, because SwiftUI may be in the middle of an update.
        Task {
            onZoom(zoomScale > 1)
            onScale(zoomScale)
        }
    }

    private static func fit(_ size: CGSize, into space: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return space }
        let scale = min(space.width / size.width, space.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Centers the media in the top part, and moves it to the center of the whole view while zooming in.
    private func place() {
        let size = media.frame.size
        let progress = min(max((zoomScale - 1) / 0.5, 0), 1)
        let height = fittedHeight + (bounds.height - fittedHeight) * progress
        let top = max((height - size.height) / 2, 0)
        let side = max((bounds.width - size.width) / 2, 0)
        contentInset = UIEdgeInsets(top: top, left: side, bottom: max(bounds.height - size.height - top, 0), right: side)
        if zoomScale == 1 { contentOffset = CGPoint(x: -side, y: -top) }
    }

    // MARK: Zooming

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { media }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        // A second finger turns a sideways drag into a pinch. Left on, it would also stop the media from being moved.
        drag.isEnabled = false
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        place()
        if zoomScale > 1.01 { onZoom(true) }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        onScale(scale)
        guard scale <= 1.01 else { return }
        if scale != 1 { zoomScale = 1 }
        drag.isEnabled = true
        onZoom(false)
    }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1 {
            setZoomScale(1, animated: true)
        } else {
            // Fills the view, within reason.
            let fill = max(bounds.height / max(fittedSize.height, 1), bounds.width / max(fittedSize.width, 1))
            let scale = min(max(fill, 2), 4)
            let point = tap.location(in: media)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }

    // MARK: Other gestures

    @objc private func tapped() { onTap() }

    @objc private func dragged() { onPan(drag) }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === panGestureRecognizer, zoomScale == 1 { return false }
        guard recognizer === drag else { return super.gestureRecognizerShouldBegin(recognizer) }
        // Swiping down leaves the screen instead.
        let speed = drag.velocity(in: self)
        return canPan() && zoomScale == 1 && abs(speed.x) > abs(speed.y)
    }
}

/// Keeps a tap from cancelling a drag that follows at once. The tap counts only then, when it cannot be a double tap.
private final class TapRules: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { other is UIPanGestureRecognizer }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init(_ player: AVPlayer) {
        super.init(frame: .zero)
        playerLayer.player = player
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
