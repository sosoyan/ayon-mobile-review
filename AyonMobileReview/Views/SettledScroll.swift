import SwiftUI

extension View {
    /// Goes on the content of a scroll view that refreshes. Switching the page right after pulling stops the list
    /// midway, and its frozen wheel would stay until the next pull.
    func settlesScroll() -> some View { background { ScrollSettler().accessibilityHidden(true) } }
}

private struct ScrollSettler: UIViewRepresentable {
    func makeUIView(context: Context) -> SettlerView {
        let view = SettlerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SettlerView, context: Context) {}
}

private final class SettlerView: UIView {
    /// Kept, because the content may already be on its way out when the page leaves the screen.
    private weak var scrollView: UIScrollView?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            scrollView = view as? UIScrollView
        }
        settle()
        // Once more when the page is laid out.
        if window != nil { Task { [weak self] in self?.settle() } }
    }

    private func settle() {
        guard let scrollView, !scrollView.isTracking else { return }
        if let wheel = scrollView.refreshControl, wheel.isRefreshing { wheel.endRefreshing() }
        let top = -scrollView.adjustedContentInset.top
        if scrollView.contentOffset.y < top {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: top), animated: false)
        }
    }
}
