import SwiftUI

/// Wraps sibling Liquid Glass controls in `GlassEffectContainer` on iOS 26+ (Swift 6.2+ SDK),
/// gracefully falling back to the plain view hierarchy on earlier SDKs/OS versions.
public struct LiquidGlassContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

public extension View {
    @ViewBuilder
    func icamGlassCapsule(interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: .capsule
            )
        } else {
            self.icamFallbackGlass(in: Capsule())
        }
        #else
        self.icamFallbackGlass(in: Capsule())
        #endif
    }

    @ViewBuilder
    func icamGlassTintedCapsule(tint: Color, interactive: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(
                interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                in: .capsule
            )
        } else {
            self.icamFallbackGlass(in: Capsule(), tint: tint)
        }
        #else
        self.icamFallbackGlass(in: Capsule(), tint: tint)
        #endif
    }

    @ViewBuilder
    func icamGlassRect(cornerRadius: CGFloat = 24, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: .rect(cornerRadius: cornerRadius)
            )
        } else {
            self.icamFallbackGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        #else
        self.icamFallbackGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        #endif
    }

    @ViewBuilder
    func icamGlassButtonStyle(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            self.buttonStyle(FallbackGlassButtonStyle(prominent: prominent))
        }
        #else
        self.buttonStyle(FallbackGlassButtonStyle(prominent: prominent))
        #endif
    }

    @ViewBuilder
    private func icamFallbackGlass<S: InsettableShape>(in shape: S, tint: Color? = nil) -> some View {
        self
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(0.24))
                    } else {
                        shape.fill(Color.white.opacity(0.06))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.55),
                            Color.white.opacity(0.16),
                            Color.white.opacity(0.04),
                            Color.white.opacity(0.28),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            }
            .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
    }
}

private struct FallbackGlassButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                if prominent {
                    Capsule()
                        .fill(Color.accentColor.opacity(configuration.isPressed ? 0.72 : 0.92))
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.06))
                        }
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(prominent ? 0.45 : 0.52),
                                Color.white.opacity(0.12),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
    }
}
