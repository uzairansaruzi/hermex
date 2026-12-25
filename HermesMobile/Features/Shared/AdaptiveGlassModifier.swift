import SwiftUI

enum AdaptiveReadableContentWidth {
    static let secondaryDestination: CGFloat = 800
    static let workspace: CGFloat = 1_000
}

private struct AdaptiveReadableScrollContentModifier: ViewModifier {
    let maxWidth: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentMargins(
                .horizontal,
                max((width - maxWidth) / 2, 0),
                for: .scrollContent
            )
    }
}

extension View {
    func adaptiveReadableScrollContent(maxWidth: CGFloat) -> some View {
        modifier(AdaptiveReadableScrollContentModifier(maxWidth: maxWidth))
    }

    func adaptiveFormPresentation() -> some View {
        themedPageBackground().presentationSizing(.form).preserveNavigationOnResize()
    }

    @ViewBuilder
    func editorNavigationBar() -> some View {
        let content = navigationBarTitleDisplayMode(.inline)
        if #available(iOS 27, *) {
            content.toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            content
        }
    }

    func adaptivePagePresentation() -> some View {
        themedPageBackground().presentationSizing(.page).preserveNavigationOnResize()
    }

    func adaptiveSecondaryNavigationTitle() -> some View {
        modifier(AdaptiveSecondaryNavigationTitleModifier())
    }
}

private struct AdaptiveSecondaryNavigationTitleModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .inline : .automatic)
    }
}

private struct AdaptiveGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let isInteractive: Bool
    let tint: Color?
    let fallbackMaterial: Material
    let shape: S

    func body(content: Content) -> some View {
        surface(content).overlay {
            if reduceTransparency || colorSchemeContrast == .increased {
                shape
                    .stroke(Color(.appText).opacity(colorSchemeContrast == .increased ? 0.22 : 0.14), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func surface(_ content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(.appSurface), in: shape)
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular.tint(tint).interactive(isInteractive), in: shape)
        } else {
            content.background(fallbackMaterial, in: shape)
        }
    }
}

private struct AdaptiveSoftScrollEdgeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let edges: Edge.Set

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduceTransparency {
            content.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            content
        }
    }
}

struct AdaptiveGlassContainer<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26, *), !reduceTransparency {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

extension View {
    func adaptiveGlass(
        isInteractive: Bool = false,
        tint: Color? = nil,
        fallbackMaterial: Material = .regularMaterial,
        in shape: some Shape
    ) -> some View {
        modifier(AdaptiveGlassModifier(
            isInteractive: isInteractive,
            tint: tint,
            fallbackMaterial: fallbackMaterial,
            shape: shape
        ))
    }

    func adaptiveSoftScrollEdges(_ edges: Edge.Set = [.top, .bottom]) -> some View {
        modifier(AdaptiveSoftScrollEdgeModifier(edges: edges))
    }

    @ViewBuilder
    func hidesScrollEdgeEffect(_ edges: Edge.Set) -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectHidden(true, for: edges)
        } else {
            self
        }
    }
}
