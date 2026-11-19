import SwiftUI

/// The `swiftui-screen` style modifier props of one element, parsed. Unknown tokens and
/// malformed values read as absent; sizes are clamped to finite, non-negative points.
struct ElementStyle: Equatable {
    /// Modifier prop names, in application order.
    static let keys = ["padding", "frame", "background", "cornerRadius", "foreground", "opacity",
                       "accessibilityLabel", "accessibilityHidden"]
    /// Members of the `padding` object form.
    static let paddingEdges = ["horizontal", "vertical", "top", "bottom", "leading", "trailing"]
    /// Members of the `frame` object.
    static let frameKeys = ["minWidth", "maxWidth", "minHeight", "maxHeight", "alignment"]
    /// The largest size a frame accepts, in points.
    static let maxDimension: CGFloat = 10_000

    struct Padding: Equatable {
        var top, leading, bottom, trailing: SpacingToken?
    }

    struct Frame: Equatable {
        var minWidth, maxWidth, minHeight, maxHeight: CGFloat?
        var alignment: Alignment
    }

    var padding: Padding?
    var frame: Frame?
    var background: ColorToken?
    var cornerRadius: CornerRadiusToken?
    var foreground: ColorToken?
    var opacity: Double?
    var accessibilityLabel: String?
    var accessibilityHidden = false

    /// `true` when the element sets no modifier, so nothing needs to be applied.
    var isEmpty: Bool { self == ElementStyle() }

    init() {}

    /// Reads the modifiers from resolved props; `defaults` fill props the element leaves unset.
    init(props: Props, defaults: [String: JSONValue] = [:]) {
        let props = defaults.isEmpty ? props : Props(defaults.merging(props.values.filter { $0.value != .null }) { $1 })
        padding = Self.padding(props["padding"])
        frame = Self.frame(props["frame"])
        background = props.enum("background")
        cornerRadius = props.enum("cornerRadius")
        foreground = props.enum("foreground")
        opacity = props.double("opacity").map { min(1, max(0, $0)) }
        accessibilityLabel = props.string("accessibilityLabel")
        accessibilityHidden = props.bool("accessibilityHidden") == true
    }

    private static func padding(_ value: JSONValue?) -> Padding? {
        if let token = value?.stringValue.flatMap(SpacingToken.init(rawValue:)) {
            return Padding(top: token, leading: token, bottom: token, trailing: token)
        }
        guard let edges = value?.objectValue else { return nil }
        let token = { (key: String) in edges[key]?.stringValue.flatMap(SpacingToken.init(rawValue:)) }
        let horizontal = token("horizontal"), vertical = token("vertical")
        let padding = Padding(
            top: token("top") ?? vertical,
            leading: token("leading") ?? horizontal,
            bottom: token("bottom") ?? vertical,
            trailing: token("trailing") ?? horizontal
        )
        return padding == Padding() ? nil : padding
    }

    private static func frame(_ value: JSONValue?) -> Frame? {
        guard let members = value?.objectValue else { return nil }
        let size = Props(members)
        func dimension(_ key: String) -> CGFloat? {
            if size.string(key) == "fill" { return .infinity }
            return size.double(key).map { CGFloat(min(max($0, 0), maxDimension)) }
        }
        var frame = Frame(
            minWidth: dimension("minWidth").flatMap { $0.isFinite ? $0 : nil },
            maxWidth: dimension("maxWidth"),
            minHeight: dimension("minHeight").flatMap { $0.isFinite ? $0 : nil },
            maxHeight: dimension("maxHeight"),
            alignment: size.enum("alignment", as: AlignmentToken.self)?.alignment ?? .center
        )
        // SwiftUI requires min <= max.
        if let min = frame.minWidth, let max = frame.maxWidth, max < min { frame.maxWidth = min }
        if let min = frame.minHeight, let max = frame.maxHeight, max < min { frame.maxHeight = min }
        let unsized = frame.minWidth == nil && frame.maxWidth == nil && frame.minHeight == nil && frame.maxHeight == nil
        return unsized ? nil : frame
    }
}

/// Applies an ``ElementStyle`` in the catalog's order: padding, frame, background, corner
/// radius (clipping), foreground, opacity, accessibility. Tokens resolve through the
/// environment's ``JSONRenderTheme``.
struct ElementStyleModifier: ViewModifier {
    let style: ElementStyle
    @Environment(\.jsonRenderTheme) private var theme

    func body(content: Content) -> some View {
        content
            .modifier(PaddingModifier(padding: style.padding, theme: theme))
            .modifier(FrameModifier(frame: style.frame))
            .modifier(BackgroundModifier(color: style.background.map { theme.colors[$0] },
                                         shape: style.cornerRadius.map(theme.shape)))
            .modifier(ForegroundModifier(color: style.foreground.map { theme.colors[$0] }))
            .opacity(style.opacity ?? 1)
            .modifier(AccessibilityModifier(label: style.accessibilityLabel, hidden: style.accessibilityHidden))
    }
}

private struct PaddingModifier: ViewModifier {
    let padding: ElementStyle.Padding?
    let theme: JSONRenderTheme

    func body(content: Content) -> some View {
        if let padding {
            let points = { (token: SpacingToken?) in token.map { max(0, theme.spacing[$0]) } ?? 0 }
            content.padding(EdgeInsets(
                top: points(padding.top), leading: points(padding.leading),
                bottom: points(padding.bottom), trailing: points(padding.trailing)
            ))
        } else {
            content
        }
    }
}

private struct FrameModifier: ViewModifier {
    let frame: ElementStyle.Frame?

    func body(content: Content) -> some View {
        if let frame {
            content.frame(minWidth: frame.minWidth, maxWidth: frame.maxWidth,
                          minHeight: frame.minHeight, maxHeight: frame.maxHeight,
                          alignment: frame.alignment)
        } else {
            content
        }
    }
}

private struct BackgroundModifier: ViewModifier {
    let color: Color?
    let shape: AnyShape?

    func body(content: Content) -> some View {
        switch (color, shape) {
        case let (color?, shape?): content.background(color, in: shape).clipShape(shape)
        case let (color?, nil): content.background(color)
        case let (nil, shape?): content.clipShape(shape)
        case (nil, nil): content
        }
    }
}

private struct ForegroundModifier: ViewModifier {
    let color: Color?

    func body(content: Content) -> some View {
        if let color { content.foregroundStyle(color) } else { content }
    }
}

private struct AccessibilityModifier: ViewModifier {
    let label: String?
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden {
            content.accessibilityHidden(true)
        } else if let label {
            content.accessibilityLabel(Text(label))
        } else {
            content
        }
    }
}

extension ComponentContext {
    /// The element's style modifiers, with `defaults` for props it leaves unset.
    func style(defaults: [String: JSONValue] = [:]) -> ElementStyle {
        ElementStyle(props: props, defaults: defaults)
    }
}

extension Props {
    /// A spacing prop: a token resolved through `theme`, or points.
    func spacing(_ key: String, theme: JSONRenderTheme) -> CGFloat? {
        if let token = string(key).flatMap(SpacingToken.init(rawValue:)) { return theme.spacing[token] }
        return double(key).map { CGFloat($0) }
    }
}
