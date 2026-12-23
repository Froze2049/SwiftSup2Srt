import SwiftUI
import AppKit

// MARK: - Native AppKit Visual Effect Material (macOS 11.0+)

/// 原生 `NSVisualEffectView` 封装，用于 macOS 11–15 降级及侧边栏窗口 vibrancy。
public struct VisualEffectMaterialView: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .followsWindowActiveState
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

// MARK: - Liquid Glass Effect Container

/// macOS 26+ 使用原生 `GlassEffectContainer` 融合相邻玻璃材质，老系统直接透明透传内容。
public struct LiquidGlassContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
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

// MARK: - View Modifiers

public extension View {
    /// 控制/导航层 Liquid Glass 表面材质（遵循 Reduce Transparency 无障碍降级与 macOS 11.5–27 全版本兼容）。
    func liquidGlassSurface<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                shape: shape,
                tint: tint,
                interactive: interactive,
                clear: clear
            )
        )
    }

    /// 统一 Liquid Glass 按钮样式：macOS 26+ 原生 `.glass` / `.glassProminent`，老系统平滑降级。
    func liquidGlassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        modifier(LiquidGlassButtonModifier(prominent: prominent, tint: tint))
    }

    /// macOS 26+ 启用柔和滚动边缘玻璃过渡效果，老系统原样返回。
    @ViewBuilder
    func liquidScrollEdgeSoft(_ edges: Edge.Set = .top) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// 内容层（Content Layer）同心圆角高对比卡片容器（遵循 Apple HIG：内容层保持纯净高可读，不滥用 Liquid Glass）。
    func liquidConcentricCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(LiquidConcentricCardModifier(cornerRadius: cornerRadius))
    }
}

private struct LiquidGlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    let shape: S
    let tint: Color?
    let interactive: Bool
    let clear: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if reduceTransparency {
                reducedTransparencySurface(content: content)
            } else {
                content.glassEffect(makeNativeGlass(), in: shape)
            }
        } else {
            legacyGlassSurface(content: content)
        }
        #else
        legacyGlassSurface(content: content)
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private func makeNativeGlass() -> Glass {
        var glass: Glass = clear ? .clear : .regular
        if let tint = tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
    #endif

    @ViewBuilder
    private func legacyGlassSurface(content: Content) -> some View {
        if reduceTransparency {
            reducedTransparencySurface(content: content)
        } else if #available(macOS 12.0, *) {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(fallbackTintLayer)
                .overlay(specularRimStroke)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.10),
                    radius: 12,
                    x: 0,
                    y: 4
                )
        } else {
            content
                .background(
                    VisualEffectMaterialView(
                        material: .hudWindow,
                        blendingMode: .withinWindow,
                        state: .followsWindowActiveState
                    )
                    .clipShape(shape)
                )
                .overlay(fallbackTintLayer)
                .overlay(specularRimStroke)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.10),
                    radius: 10,
                    x: 0,
                    y: 3
                )
        }
    }

    private func reducedTransparencySurface(content: Content) -> some View {
        content
            .background(
                shape.fill(
                    colorScheme == .dark
                        ? Color(NSColor.controlBackgroundColor)
                        : Color(NSColor.windowBackgroundColor)
                )
            )
            .overlay(fallbackTintLayer)
            .overlay(
                shape.stroke(
                    Color(NSColor.separatorColor).opacity(colorScheme == .dark ? 0.65 : 0.50),
                    lineWidth: 0.75
                )
            )
    }

    @ViewBuilder
    private var fallbackTintLayer: some View {
        if let tint = tint {
            shape.fill(softenedFallbackTint(tint)).allowsHitTesting(false)
        }
    }

    private var specularRimStroke: some View {
        shape
            .stroke(
                LinearGradient(
                    gradient: Gradient(colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.34 : 0.65),
                        Color.white.opacity(colorScheme == .dark ? 0.08 : 0.22),
                        Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06)
                    ]),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
    }

    private func softenedFallbackTint(_ tint: Color) -> Color {
        guard let srgb = NSColor(tint).usingColorSpace(.sRGB) else {
            return tint.opacity(0.16)
        }
        let maxAlpha: CGFloat = colorScheme == .dark ? 0.24 : 0.18
        let clampedAlpha = min(srgb.alphaComponent, maxAlpha)
        return Color(srgb.withAlphaComponent(clampedAlpha))
    }
}

private struct LiquidGlassButtonModifier: ViewModifier {
    let prominent: Bool
    let tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if let tint = tint {
                if prominent {
                    content.buttonStyle(.glassProminent).tint(tint)
                } else {
                    content.buttonStyle(.glass).tint(tint)
                }
            } else {
                if prominent {
                    content.buttonStyle(.glassProminent)
                } else {
                    content.buttonStyle(.glass)
                }
            }
        } else {
            legacyButton(content: content)
        }
        #else
        legacyButton(content: content)
        #endif
    }

    @ViewBuilder
    private func legacyButton(content: Content) -> some View {
        if #available(macOS 12.0, *) {
            if let tint = tint {
                if prominent {
                    content.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    content.buttonStyle(.bordered).tint(tint)
                }
            } else {
                if prominent {
                    content.buttonStyle(.borderedProminent)
                } else {
                    content.buttonStyle(.bordered)
                }
            }
        } else {
            if prominent {
                content.compatProminentButton()
            } else {
                content.compatBorderedButton()
            }
        }
    }
}

private struct LiquidConcentricCardModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseFill: Color = {
            if reduceTransparency {
                return colorScheme == .dark
                    ? Color(NSColor.controlBackgroundColor)
                    : Color(NSColor.textBackgroundColor)
            }
            return colorScheme == .dark
                ? Color(NSColor.controlBackgroundColor).opacity(0.92)
                : Color(NSColor.textBackgroundColor).opacity(0.96)
        }()

        let borderColor = Color(NSColor.separatorColor).opacity(colorScheme == .dark ? 0.55 : 0.42)

        content
            .background(shape.fill(baseFill))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
    }
}

// MARK: - Ambient Window Backdrop

/// 柔和的蓝光宝石蓝氛围底幕：为浮动 Liquid Glass 提供克制的光学折射层次，自适应深浅色与 Reduce Transparency。
public struct LiquidGlassWindowBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init() {}

    public var body: some View {
        ZStack {
            Color(NSColor.windowBackgroundColor)

            if !reduceTransparency {
                GeometryReader { proxy in
                    let maxDim = max(proxy.size.width, proxy.size.height, 600)
                    ZStack {
                        RadialGradient(
                            gradient: Gradient(colors: [
                                Color(red: 0.14, green: 0.40, blue: 0.88)
                                    .opacity(colorScheme == .dark ? 0.14 : 0.085),
                                Color.clear
                            ]),
                            center: .topLeading,
                            startRadius: 20,
                            endRadius: maxDim * 0.68
                        )

                        RadialGradient(
                            gradient: Gradient(colors: [
                                Color(red: 0.10, green: 0.56, blue: 0.84)
                                    .opacity(colorScheme == .dark ? 0.10 : 0.065),
                                Color.clear
                            ]),
                            center: .bottomTrailing,
                            startRadius: 20,
                            endRadius: maxDim * 0.62
                        )

                        RadialGradient(
                            gradient: Gradient(colors: [
                                Color(red: 0.28, green: 0.34, blue: 0.82)
                                    .opacity(colorScheme == .dark ? 0.08 : 0.045),
                                Color.clear
                            ]),
                            center: UnitPoint(x: 0.78, y: 0.16),
                            startRadius: 10,
                            endRadius: maxDim * 0.45
                        )
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - Reusable Liquid Glass Pills

/// 浮动胶囊提示条（完成/成功通知）。
public struct LiquidGlassToastPill: View {
    private let message: String
    private let onDismiss: () -> Void

    public init(message: String, onDismiss: @escaping () -> Void) {
        self.message = message
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.green)

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
            }
            .buttonStyle(PlainButtonStyle())
            .help("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .liquidGlassSurface(
            in: Capsule(),
            tint: Color.green.opacity(0.14),
            interactive: true
        )
    }
}

/// 浮动进行中状态胶囊（用于二次识别等异步任务进度提示）。
public struct LiquidGlassStatusPill: View {
    private let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle())
                .controlSize(.small)

            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary)
                .compatMonospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .liquidGlassSurface(
            in: Capsule(),
            tint: Color.accentColor.opacity(0.16)
        )
    }
}

/// 紧凑语义胶囊徽章（用于双语标记、置信度、特性标签等）。
public struct LiquidGlassBadgePill: View {
    private let title: String
    private let systemImage: String?
    private let tint: Color

    public init(_ title: String, systemImage: String? = nil, tint: Color = .accentColor) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let systemImage = systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(tint)
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .liquidGlassSurface(
            in: Capsule(),
            tint: tint.opacity(0.14),
            clear: true
        )
    }
}
