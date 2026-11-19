import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The values behind the `swiftui-screen` style tokens: spacing in points, corner radii and
/// semantic colours. Install a custom theme with ``SwiftUI/View/jsonRenderTheme(_:)``:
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
    /// green/orange/red for success/warning/danger, and the system background levels.
    public var colors: TokenValues<ColorToken, Color>

    /// A theme; each token set defaults to the standard values.
    public init(
        spacing: TokenValues<SpacingToken, CGFloat> = Self.defaultSpacing,
        cornerRadius: TokenValues<CornerRadiusToken, CGFloat> = Self.defaultCornerRadius,
        colors: TokenValues<ColorToken, Color> = Self.defaultColors
    ) {
        self.spacing = spacing
        self.cornerRadius = cornerRadius
        self.colors = colors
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
        }
    }

    /// The shape a corner radius token rounds to.
    func shape(_ token: CornerRadiusToken) -> AnyShape {
        token == .full
            ? AnyShape(Capsule())
            : AnyShape(RoundedRectangle(cornerRadius: max(0, cornerRadius[token]), style: .continuous))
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

/// Page, card and inset background colours of the platform.
private enum SystemBackground {
    #if canImport(UIKit)
    static let primary = Color(uiColor: .systemBackground)
    static let secondary = Color(uiColor: .secondarySystemBackground)
    static let tertiary = Color(uiColor: .tertiarySystemBackground)
    #elseif canImport(AppKit)
    static let primary = Color(nsColor: .windowBackgroundColor)
    static let secondary = Color(nsColor: .controlBackgroundColor)
    static let tertiary = Color(nsColor: .underPageBackgroundColor)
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
