import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The values behind the `swiftui-screen` style tokens: spacing in points, corner radii, border
/// widths, shadows and semantic colours. Install a custom theme with ``SwiftUI/View/jsonRenderTheme(_:)``:
///
/// ```swift
/// var theme = JSONRenderTheme()
/// theme.spacing[.lg] = 20
/// theme.colors[.surface] = Color("CardBackground")
/// JSONRenderView(session: session)
///     .jsonRenderRegistry(.screen)
///     .jsonRenderTheme(theme)
/// ```
public struct JSONRenderTheme: Sendable, Hashable {
    /// Points per spacing token. Defaults: none 0, xs 4, sm 8, md 12, lg 16, xl 24.
    public var spacing: TokenValues<SpacingToken, CGFloat>
    /// Corner radius per token. Defaults: none 0, sm 4, md 8, lg 12, xl 20; `full` is always a
    /// capsule, so its value is unused.
    public var cornerRadius: TokenValues<CornerRadiusToken, CGFloat>
    /// Colour per token. Defaults: the primary/secondary label colours, the accent colour,
    /// green/orange/red for success/warning/danger, the system background levels and the system
    /// separator colour.
    public var colors: TokenValues<ColorToken, Color>
    /// Border width per token, in points. Defaults: thin 1, regular 2, thick 4.
    public var borderWidth: TokenValues<BorderWidthToken, CGFloat>
    /// Shadow per token. Defaults: none draws nothing; sm, md and lg are black at 10%, 14% and
    /// 18% opacity with blur radii 2, 6 and 12 and downward offsets 1, 3 and 6.
    public var shadows: TokenValues<ShadowToken, Shadow>

    /// A theme; each token set defaults to the standard values.
    public init(
        spacing: TokenValues<SpacingToken, CGFloat> = Self.defaultSpacing,
        cornerRadius: TokenValues<CornerRadiusToken, CGFloat> = Self.defaultCornerRadius,
        colors: TokenValues<ColorToken, Color> = Self.defaultColors,
        borderWidth: TokenValues<BorderWidthToken, CGFloat> = Self.defaultBorderWidth,
        shadows: TokenValues<ShadowToken, Shadow> = Self.defaultShadows
    ) {
        self.spacing = spacing
        self.cornerRadius = cornerRadius
        self.colors = colors
        self.borderWidth = borderWidth
        self.shadows = shadows
    }

    /// A theme with the standard border widths and shadows. Kept for references to the
    /// three-parameter initializer (`JSONRenderTheme.init(spacing:cornerRadius:colors:)`).
    public init(
        spacing: TokenValues<SpacingToken, CGFloat>,
        cornerRadius: TokenValues<CornerRadiusToken, CGFloat>,
        colors: TokenValues<ColorToken, Color>
    ) {
        self.init(spacing: spacing, cornerRadius: cornerRadius, colors: colors,
                  borderWidth: Self.defaultBorderWidth, shadows: Self.defaultShadows)
    }

    /// A drop shadow: colour, blur radius and offset in points (positive `y` is downward).
    public struct Shadow: Sendable, Hashable {
        public var color: Color
        public var radius: CGFloat
        public var x: CGFloat
        public var y: CGFloat

        public init(color: Color, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) {
            self.color = color
            self.radius = radius
            self.x = x
            self.y = y
        }

        /// No shadow.
        public static let none = Shadow(color: .clear, radius: 0)
    }

    /// The default theme.
    public static let standard = JSONRenderTheme()

    /// The default spacing scale.
    public static let defaultSpacing = TokenValues<SpacingToken, CGFloat> { token in
        switch token {
        case .none: 0
        case .xs: 4
        case .sm: 8
        case .md: 12
        case .lg: 16
        case .xl: 24
        }
    }

    /// The default corner radii.
    public static let defaultCornerRadius = TokenValues<CornerRadiusToken, CGFloat> { token in
        switch token {
        case .none: 0
        case .sm: 4
        case .md: 8
        case .lg: 12
        case .xl: 20
        case .full: .infinity
        }
    }

    /// The default colours (platform label, accent and background colours).
    public static let defaultColors = TokenValues<ColorToken, Color> { token in
        switch token {
        case .primary: .primary
        case .secondary: .secondary
        case .accent: .accentColor
        case .success: .green
        case .warning: .orange
        case .danger: .red
        case .background: SystemBackground.primary
        case .surface: SystemBackground.secondary
        case .surfaceSecondary: SystemBackground.tertiary
        case .separator: SystemBackground.separator
        }
    }

    /// The default border widths.
    public static let defaultBorderWidth = TokenValues<BorderWidthToken, CGFloat> { token in
        switch token {
        case .thin: 1
        case .regular: 2
        case .thick: 4
        }
    }

    /// The default shadows.
    public static let defaultShadows = TokenValues<ShadowToken, Shadow> { token in
        switch token {
        case .none: .none
        case .sm: Shadow(color: .black.opacity(0.10), radius: 2, y: 1)
        case .md: Shadow(color: .black.opacity(0.14), radius: 6, y: 3)
        case .lg: Shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        }
    }

    /// The shape a corner radius token rounds to.
    func shape(_ token: CornerRadiusToken) -> ElementShape {
        token == .full ? .capsule : .rounded(cornerRadius[token])
    }
}

/// The shape an element's corner radius gives its background, border and clip: a rounded
/// rectangle (radius 0 is a plain rectangle) or a capsule. Insettable, so a border stroke stays
/// inside the element's bounds.
struct ElementShape: InsettableShape {
    /// The corner radius in points; `nil` for a capsule.
    var radius: CGFloat?
    var inset: CGFloat = 0

    static let capsule = ElementShape(radius: nil)
    static let rectangle = ElementShape(radius: 0)
    static func rounded(_ radius: CGFloat) -> ElementShape {
        ElementShape(radius: radius.isFinite ? max(0, radius) : nil)
    }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        guard let radius else { return Capsule().path(in: rect) }
        if radius <= inset { return Path(rect) }
        return RoundedRectangle(cornerRadius: radius - inset, style: .continuous).path(in: rect)
    }

    func inset(by amount: CGFloat) -> ElementShape {
        var shape = self
        shape.inset += amount
        return shape
    }
}

/// One value per case of a token enum. Subscript to read or replace a token's value.
public struct TokenValues<Token: Hashable & CaseIterable & Sendable, Value: Hashable & Sendable>: Sendable, Hashable {
    private var values: [Token: Value]

    /// Calls `value` once per token.
    public init(_ value: (Token) -> Value) {
        values = Dictionary(uniqueKeysWithValues: Token.allCases.map { ($0, value($0)) })
    }

    /// The value of `token`.
    public subscript(token: Token) -> Value {
        get { values[token]! }
        set { values[token] = newValue }
    }
}

/// Page, card and inset background colours and the separator colour of the platform.
private enum SystemBackground {
    #if canImport(UIKit)
    static let primary = Color(uiColor: .systemBackground)
    static let secondary = Color(uiColor: .secondarySystemBackground)
    static let tertiary = Color(uiColor: .tertiarySystemBackground)
    static let separator = Color(uiColor: .separator)
    #elseif canImport(AppKit)
    static let primary = Color(nsColor: .windowBackgroundColor)
    static let secondary = Color(nsColor: .controlBackgroundColor)
    static let tertiary = Color(nsColor: .underPageBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    #endif
}

extension EnvironmentValues {
    /// Token values for `swiftui-screen` components and style modifiers.
    @Entry public var jsonRenderTheme: JSONRenderTheme = .standard
}

extension View {
    /// Sets the values behind the `swiftui-screen` style tokens for this view hierarchy.
    public func jsonRenderTheme(_ theme: JSONRenderTheme) -> some View {
        environment(\.jsonRenderTheme, theme)
    }
}
