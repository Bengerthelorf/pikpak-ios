import SwiftUI

extension View {
    /// Primary controls only. Navigation bars, segmented controls and tab bars
    /// use the system's own material without an added glass layer.
    @ViewBuilder
    func primaryActionStyle() -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
        #else
        self.buttonStyle(.borderedProminent)
        #endif
    }

    @ViewBuilder
    func secondaryActionStyle() -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
        #else
        self.buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder
    func transportButtonStyle() -> some View {
        #if os(iOS)
        self.secondaryActionStyle().buttonBorderShape(.circle)
        #else
        self.secondaryActionStyle()
        #endif
    }

    @ViewBuilder
    func coordinatedGlass(spacing: CGFloat) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else { self }
        #else
        self
        #endif
    }
}
