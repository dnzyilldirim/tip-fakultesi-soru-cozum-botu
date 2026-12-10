import SwiftUI

/// Liquid Glass tasarım katmanı. Cam yalnızca gezinme, yüzen araç kapsülleri, aksiyon düğmeleri ve rozetlerde;
/// okuma yüzeyleri (not, kart, soru metni) düz ve yüksek kontrastlı kalır.
/// macOS 26 öncesi ya da "Saydamlığı azalt" açıksa: malzeme + ince kenarlık.
enum Theme {
    static let radius: CGFloat = 14
    static let smallRadius: CGFloat = 10
    static let hairline: CGFloat = 0.5
    /// Okuma kolonunun rahat genişliği
    static let readWidth: CGFloat = 740
    static let snappy = Animation.snappy(duration: 0.22)
}

private struct GlassShapeModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    let shape: S
    var tint: Color? = nil
    var interactive = false

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !reduce {
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background(tint.map { AnyShapeStyle($0.opacity(0.85)) } ?? AnyShapeStyle(.regularMaterial), in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: Theme.hairline))
        }
    }

    @available(macOS 26, *)
    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

extension View {
    /// Yüzen cam kapsül (araç çubukları, rozetler)
    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassShapeModifier(shape: Capsule(), tint: tint, interactive: interactive))
    }
    /// Cam yüzey (yuvarlatılmış dikdörtgen)
    func glassSurface(_ radius: CGFloat = Theme.radius, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassShapeModifier(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint, interactive: interactive))
    }
    /// Düz okuma/içerik kartı: semantik dolgu + ince kenarlık (cam değil)
    func cardSurface(_ radius: CGFloat = Theme.smallRadius, fill: Color = Color.primary.opacity(0.04)) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: Theme.hairline))
    }
    /// Aksiyon düğmesi: macOS 26'da cam, öncesinde bordered
    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

/// Birbirine yakın cam öğeleri birlikte işler (kaynaşma/morph). Eski sürümde düz HStack.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { HStack(spacing: spacing) { content } }
        } else {
            HStack(spacing: spacing) { content }
        }
    }
}

/// Yüzen cam sekme kapsülü: aktif sekme kayarak geçer (segmentli Picker yerine).
struct GlassTabBar<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var compact = false
    @Namespace private var ns
    @State private var hover: T?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { v, title in
                let on = v == selection
                Button { withAnimation(Theme.snappy) { selection = v } } label: {
                    Text(title)
                        .font((compact ? Font.caption : .callout).weight(on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.white : .primary)
                        .padding(.horizontal, compact ? 9 : 12).padding(.vertical, compact ? 4 : 5)
                        .background {
                            if on {
                                Capsule().fill(Color.accentColor.gradient).matchedGeometryEffect(id: "tab", in: ns)
                                    .shadow(color: .accentColor.opacity(0.3), radius: 4, y: 1)
                            } else if hover == v {
                                Capsule().fill(Color.primary.opacity(0.07))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hover = $0 ? v : (hover == v ? nil : hover) }
            }
        }
        .padding(3)
        .glassCapsule()
    }
}
