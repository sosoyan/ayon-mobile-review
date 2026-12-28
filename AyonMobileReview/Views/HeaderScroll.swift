import SwiftUI

/// Moves what is above a list out of the way together with its rows, and back when it is needed.
@Observable
final class HeaderScroll {
    /// How far the header has moved up.
    private(set) var offset: CGFloat = 0
    /// How far it has to go until nothing is left of it on the screen.
    @ObservationIgnored var limit: CGFloat = 0 { didSet { if limit != oldValue { update() } } }
    /// Where a finger last came down, in the window.
    @ObservationIgnored var lastTouch: CGPoint?

    /// How far the header was brought back over rows that are still scrolled up.
    @ObservationIgnored private var lift: CGFloat = 0
    @ObservationIgnored private var scrolled: CGFloat = 0
    @ObservationIgnored private weak var scrollView: UIScrollView?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// A drag that started on the header. It has no `offset` when it is not for scrolling.
    @ObservationIgnored private var drag: (start: CGPoint, offset: CGFloat?)?

    /// Whether so little is left of the header that nobody is looking at it.
    var isAway: Bool { offset > limit / 2 }

    func follow(_ scrollView: UIScrollView) {
        guard self.scrollView !== scrollView else { return }
        self.scrollView = scrollView
        (lift, scrolled) = (0, 0)
        observations = [
            scrollView.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } },
        ]
        update()
    }

    private func update() {
        guard let scrollView else { return }
        let new = max(scrollView.contentOffset.y + scrollView.adjustedContentInset.top, 0)
        let full = min(new, limit)
        if scrollView.isTracking || scrollView.isDecelerating {
            // Going on to read takes the header away again.
            if new > scrolled { lift -= new - scrolled }
        } else if drag?.offset != nil {
            // The header stays under the finger.
            lift = full - (offset + new - scrolled)
        }
        scrolled = new
        lift = min(max(lift, 0), full)
        if offset != full - lift { offset = full - lift }
    }

    func scrollToTop() {
        guard let scrollView, scrolled > 0 else { return }
        lift = 0
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: true)
    }

    /// Brings the header back, with the row that was just touched right below it.
    func reveal(height: CGFloat) {
        guard let scrollView, offset > 0 else { return }
        drag = nil
        withAnimation(.snappy) {
            lift = min(scrolled, limit)
            offset = 0
        }
        guard let lastTouch, let list = scrollView as? UICollectionView else { return }
        let point = list.convert(lastTouch, from: nil)
        let row = list.indexPathForItem(at: point).flatMap { list.layoutAttributesForItem(at: $0)?.frame.minY } ?? point.y - 40
        let hidden = list.contentOffset.y + list.safeAreaInsets.top + height + 8 - row
        guard hidden > 0 else { return }
        list.setContentOffset(
            CGPoint(x: 0, y: max(list.contentOffset.y - hidden, -list.adjustedContentInset.top)), animated: true)
    }

    // MARK: Dragging the header

    /// Scrolls the list, unless the drag goes sideways, or down where there is nothing to scroll back.
    func drag(_ value: DragGesture.Value) {
        guard let scrollView else { return }
        let (x, y) = (value.translation.width, value.translation.height)
        if drag?.start != value.startLocation {
            let scrolls = abs(y) > abs(x) * 1.5 && (y < 0 || offset > 0)
            drag = (value.startLocation, scrolls ? scrollView.contentOffset.y + y : nil)
        }
        guard let start = drag?.offset else { return }
        scrollView.setContentOffset(CGPoint(x: 0, y: clamp(start - y)), animated: false)
    }

    func endDrag(_ value: DragGesture.Value) {
        if let scrollView, let start = drag?.offset {
            scrollView.setContentOffset(CGPoint(x: 0, y: clamp(start - value.predictedEndTranslation.height)), animated: true)
        }
        // The rest of the way still belongs to it.
        drag?.start = CGPoint(x: -1, y: -1)
    }

    private func clamp(_ y: CGFloat) -> CGFloat {
        guard let scrollView else { return y }
        let top = -scrollView.adjustedContentInset.top
        let bottom = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
        return min(max(y, top), max(bottom, top))
    }
}

extension View {
    /// Moves up with the list. On its own, because it changes all the time while scrolling.
    func scrollsAway(with header: HeaderScroll, isEnabled: Bool) -> some View {
        modifier(ScrollsAway(header: header, isEnabled: isEnabled))
    }
}

private struct ScrollsAway: ViewModifier {
    let header: HeaderScroll
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: isEnabled ? -header.offset : 0)
            .accessibilityHidden(isEnabled && header.offset > 0 && header.offset >= header.limit)
    }
}

/// Goes into a row of the list, to find the list.
struct ScrollFinder: UIViewRepresentable {
    let found: (UIScrollView) -> Void

    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.isUserInteractionEnabled = false
        view.found = found
        return view
    }

    func updateUIView(_ view: Finder, context: Context) { view.found = found }

    final class Finder: UIView {
        var found: (UIScrollView) -> Void = { _ in }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            // Not now, because SwiftUI is in the middle of an update.
            if window != nil, let scrollView = view as? UIScrollView { Task { found(scrollView) } }
        }
    }
}
