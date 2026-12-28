import SwiftUI

/// Tells when the screen has finished turning between upright and sideways.
struct TurnWatcher: UIViewControllerRepresentable {
    let turned: () -> Void

    func makeUIViewController(context: Context) -> Watcher {
        let watcher = Watcher()
        watcher.view.isUserInteractionEnabled = false
        watcher.turned = turned
        return watcher
    }

    func updateUIViewController(_ watcher: Watcher, context: Context) { watcher.turned = turned }

    final class Watcher: UIViewController {
        var turned: () -> Void = {}

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.turned() }
        }
    }
}
