import SwiftUI

/// A button that a row shows when it is swiped to the left.
struct SwipeButton {
    let name: String
    let symbol: String
    let color: Color
    let action: () -> Void
}

extension View {
    /// Like `swipeActions`, whose buttons are always wide and round since iOS 26. These fill the end of the row, so it
    /// must not have insets. Without buttons, the row cannot be swiped.
    func swipeButtons(_ buttons: [SwipeButton]) -> some View { modifier(SwipeButtons(buttons: buttons)) }
}

private struct SwipeButtons: ViewModifier {
    let buttons: [SwipeButton]

    @State private var isOpen = false
    /// How far a finger has moved the row since it touched it.
    @State private var pull: CGFloat?

    private var width: CGFloat { CGFloat(buttons.count) * 52 }
    /// How much of the buttons is on screen.
    private var shown: CGFloat {
        let shown = (isOpen ? width : 0) - (pull ?? 0)
        return shown > width ? width + (shown - width) / 5 : max(shown, 0)
    }

    func body(content: Content) -> some View {
        content
            .offset(x: -shown)
            .overlay {
                // A tap on the rest of the row only closes it.
                if isOpen { Color.clear.contentShape(.rect).onTapGesture(perform: close).accessibilityHidden(true) }
            }
            .overlay(alignment: .trailing) {
                if shown > 0 {
                    HStack(spacing: 0) {
                        ForEach(buttons, id: \.name) { button in
                            Button {
                                close()
                                button.action()
                            } label: {
                                Image(systemName: button.symbol)
                                    .font(.body)
                                    .foregroundStyle(.white)
                                    .fixedSize()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(button.color)
                                    .clipped()
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(button.name)
                        }
                    }
                    .frame(width: shown)
                }
            }
            .background {
                if !buttons.isEmpty {
                    SwipeWatcher(isOpen: isOpen, moved: { pull = $0 }) { end in
                        withAnimation(.snappy(duration: 0.25)) {
                            isOpen = (isOpen ? width : 0) - end > width / 2
                            pull = nil
                        }
                    }
                }
                // So does touching anything else.
                if isOpen { TouchWatcher(isOutside: true) { _ in close() } }
            }
    }

    private func close() { withAnimation(.snappy(duration: 0.25)) { isOpen = false } }
}

/// Follows sideways swipes on a row of a list, and leaves all others to the list and the page.
private struct SwipeWatcher: UIViewRepresentable {
    let isOpen: Bool
    let moved: (CGFloat) -> Void
    /// Gets where the swipe would come to rest.
    let ended: (CGFloat) -> Void

    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ view: Watcher, context: Context) { view.swipe = self }

    final class Watcher: UIView, UIGestureRecognizerDelegate {
        var swipe: SwipeWatcher?
        private let pan = UIPanGestureRecognizer()

        init() {
            super.init(frame: .zero)
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.addTarget(self, action: #selector(panned))
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pan.view?.removeGestureRecognizer(pan)
            guard window != nil else { return }
            // The views on top of this one get the touches, so it has to look at those of the whole row.
            var row = superview
            while let view = row, !(view is UICollectionViewCell) { row = view.superview }
            row?.addGestureRecognizer(pan)
        }

        @objc private func panned() {
            let x = pan.translation(in: window).x
            switch pan.state {
            case .began, .changed: swipe?.moved(x)
            case .ended: swipe?.ended(x + pan.velocity(in: window).x * 0.1)
            case .cancelled, .failed: swipe?.ended(0)
            default: break
            }
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: window)
            // To the right only closes the row. Otherwise it goes back to the page before.
            return abs(velocity.x) > abs(velocity.y) * 1.5 && (velocity.x < 0 || swipe?.isOpen == true)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool { swipe?.isOpen == true && other is UIPanGestureRecognizer }
    }
}

/// Tells about every touch in its area, or outside of it, without taking it away from the views there.
struct TouchWatcher: UIViewRepresentable {
    var isOutside = false
    /// Gets the place in the window.
    let touched: (CGPoint) -> Void

    func makeUIView(context: Context) -> Watcher { Watcher() }

    func updateUIView(_ view: Watcher, context: Context) {
        view.recognizer.isOutside = isOutside
        view.recognizer.touched = touched
    }

    final class Watcher: UIView {
        let recognizer = Recognizer()

        override func willMove(toWindow window: UIWindow?) {
            recognizer.area = self
            recognizer.cancelsTouchesInView = false
            recognizer.view?.removeGestureRecognizer(recognizer)
            // The views on top of this one get the touches, so it has to look at those of the window.
            window?.addGestureRecognizer(recognizer)
        }
    }

    final class Recognizer: UIGestureRecognizer {
        weak var area: UIView?
        var isOutside = false
        var touched: (CGPoint) -> Void = { _ in }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let area, let touch = touches.first(where: { area.bounds.contains($0.location(in: area)) != isOutside }) {
                touched(touch.location(in: nil))
            }
            state = .failed
        }
    }
}
