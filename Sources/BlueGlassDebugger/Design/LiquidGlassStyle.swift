import SwiftUI

enum LiquidPalette {
    static let sapphire = Color.accentColor, teal = Color.teal, cyan = Color.blue,
        amber = Color.orange, coral = Color.red, violet = Color.purple, mint = Color.green
    static let accentGradient = LinearGradient(colors: [.blue, .teal], startPoint: .leading, endPoint: .trailing)
}

// Content stays legible beneath system navigation and controls, adapting cleanly to
// macOS 26 Liquid Glass, macOS 14/15 fallback, Reduce Transparency, and Increased Contrast.
private struct Panel: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) var opaque
    @Environment(\.colorSchemeContrast) var contrast
    let radius: CGFloat
    let tint: Color
    let interactive: Bool
    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *), interactive, !opaque, contrast == .standard {
            content.glassEffect(.regular.tint(tint.opacity(0.16)).interactive(), in: shape)
        } else {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.62) : Color.primary.opacity(0.12), lineWidth: contrast == .increased ? 1.5 : 1).allowsHitTesting(false))
                .overlay(alignment: .leading) {
                    if tint != .clear {
                        Capsule().fill(tint).frame(width: 3, height: 22).allowsHitTesting(false)
                    }
                }
        }
    }
}

private struct ActionAppearance: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) var opaque
    @Environment(\.colorSchemeContrast) var contrast
    let tint: Color
    let prominent: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *), !opaque, contrast == .standard {
            if prominent {
                content.buttonStyle(.glassProminent).tint(tint)
            } else {
                content.buttonStyle(.glass).tint(tint)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent).tint(tint)
        } else {
            content.buttonStyle(.bordered).tint(tint)
        }
    }
}

extension View {
    func panel(cornerRadius: CGFloat, tint: Color = .clear, interactive: Bool = false) -> some View {
        modifier(Panel(radius: cornerRadius, tint: tint, interactive: interactive))
    }
    func actionStyle(tint: Color = .accentColor, prominent: Bool = false) -> some View {
        modifier(ActionAppearance(tint: tint, prominent: prominent))
    }
    @ViewBuilder func glassGroup() -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 6) { self }
        } else { self }
    }
}

struct GlassBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var text: String
    var color: Color
    var icon: String?
    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).foregroundStyle(color) }
            else { Circle().fill(color).frame(width: 6, height: 6) }
            Text(text).foregroundStyle(.primary)
        }
        .font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
        .background(opaque ? Color(nsColor: .controlBackgroundColor) : color.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(contrast == .increased || opaque ? color.opacity(0.7) : color.opacity(0.22), lineWidth: contrast == .increased ? 1.25 : 0.75))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Unified Xcode / Instruments Inspector Chrome (Tasks 28, 29, 30, 31)

struct StudioInspectorContainer<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: () -> Content
    init(title: String, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .inspectorColumnWidth(min: 220, ideal: 270, max: 360)
    }
}

struct InspectorSectionHeader: View {
    let title: String
    let systemImage: String
    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

struct InspectorMetricRow: View {
    let label: String
    let value: String
    var monospaced: Bool = true
    var body: some View {
        LabeledContent(label) {
            Text(value)
                .font(monospaced ? .caption.monospacedDigit() : .caption)
                .textSelection(.enabled)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}
