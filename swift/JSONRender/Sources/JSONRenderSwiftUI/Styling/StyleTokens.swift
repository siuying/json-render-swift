import SwiftUI

/// Spacing tokens of the `swiftui-screen` catalog (padding, stack spacing, `Spacer` lengths).
/// Points come from ``JSONRenderTheme/spacing``.
public enum SpacingToken: String, CaseIterable, Sendable {
    case none, xs, sm, md, lg, xl
}

/// Corner radius tokens of the `swiftui-screen` catalog. ``full`` is always a capsule; the
/// others come from ``JSONRenderTheme/cornerRadius``.
public enum CornerRadiusToken: String, CaseIterable, Sendable {
    case none, sm, md, lg, xl, full
}

/// Semantic colour tokens of the `swiftui-screen` catalog (`background`, `foreground`, `border`,
/// `Badge.tone`). Colours come from ``JSONRenderTheme/colors``.
public enum ColorToken: String, CaseIterable, Sendable {
    case primary, secondary, accent, success, warning, danger, background, surface, surfaceSecondary, separator
}

/// Border width tokens of the `swiftui-screen` catalog (`border.width`). Points come from
/// ``JSONRenderTheme/borderWidth``.
public enum BorderWidthToken: String, CaseIterable, Sendable {
    case thin, regular, thick
}

/// Shadow tokens of the `swiftui-screen` catalog (`shadow`). Colour, blur radius and offset come
/// from ``JSONRenderTheme/shadows``; ``none`` draws no shadow.
public enum ShadowToken: String, CaseIterable, Sendable {
    case none, sm, md, lg
}

/// Two-dimensional alignment values (`ZStack`, `Grid`, `frame.alignment`).
enum AlignmentToken: String, CaseIterable {
    case topLeading, top, topTrailing, leading, center, trailing, bottomLeading, bottom, bottomTrailing

    var alignment: Alignment {
        switch self {
        case .topLeading: .topLeading
        case .top: .top
        case .topTrailing: .topTrailing
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        case .bottomLeading: .bottomLeading
        case .bottom: .bottom
        case .bottomTrailing: .bottomTrailing
        }
    }
}

/// `leading` / `center` / `trailing` (VStack, Card and Text alignment).
enum HorizontalAlignmentToken: String, CaseIterable {
    case leading, center, trailing

    var alignment: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// `top` / `center` / `bottom` (HStack and GridRow alignment).
enum VerticalAlignmentToken: String, CaseIterable {
    case top, center, bottom

    var alignment: VerticalAlignment {
        switch self {
        case .top: .top
        case .center: .center
        case .bottom: .bottom
        }
    }
}

extension CaseIterable where Self: RawRepresentable, RawValue == String {
    /// Raw values, for component contracts.
    static var names: Set<String> { Set(allCases.map(\.rawValue)) }
}
