import SwiftUI

extension View {
    /// Liquid Glass, or a frosted blur before iOS 26.
    @ViewBuilder
    func glass(_ shape: some Shape = .capsule, tint: Color? = nil, isInteractive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(isInteractive), in: shape)
        } else if let tint {
            background(tint, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }

    /// Lets the media show through. Dimmed, so the controls stay readable on bright pictures.
    @ViewBuilder
    func clearGlass(_ shape: some Shape, isInteractive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            background(.black.opacity(0.55), in: shape).glassEffect(.clear.interactive(isInteractive), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}
