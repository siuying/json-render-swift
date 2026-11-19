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
    /// How many elements with a `frame` may nest: a deeper `frame` is ignored. Each nested
    /// flexible frame in alternating stacks multiplies layout work (about 2.5× per level on
    /// iOS), so a spec framing every level could otherwise stall layout within the render limits.
    static let maxNestedFrames = 8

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
///
/// Every modifier is always applied, with a neutral value for an unset prop (zero padding, no
/// fill, an unbounded clip, the inherited foreground, full opacity, disabled accessibility
/// overrides). The content therefore keeps one structural identity whichever values are set,
/// so children keep their state (focus, local input values) when a streamed patch or a `$state`
/// value adds or removes a modifier.
///
/// The exception is `frame`: a flexible frame makes nested stacks re-measure their children
/// at every level (exponential in depth), so it is applied only to elements that declare a
/// `frame` prop (`declaresFrame`, from the raw props), neutral while the value resolves to
/// nothing. Adding or removing the `frame` key itself rebuilds that element once. A `frame` inside
/// ``ElementStyle/maxNestedFrames`` framed ancestors is ignored.
struct ElementStyleModifier: ViewModifier {
    let style: ElementStyle
    let declaresFrame: Bool
    @Environment(\.jsonRenderTheme) private var theme

    func body(content: Content) -> some View {
        let shape = style.cornerRadius.map(theme.shape)
        content
            .padding(padding)
            .modifier(DeclaredFrame(frame: style.frame, declared: declaresFrame))
            .background { BackgroundFill(color: style.background.map { theme.colors[$0] }, shape: shape) }
            .clipShape(OptionalClipShape(shape: shape))
            // Hierarchical `.primary` resolves to the inherited foreground style, levels included.
            .foregroundStyle(style.foreground.map { AnyShapeStyle(theme.colors[$0]) } ?? AnyShapeStyle(.primary))
            .opacity(style.opacity ?? 1)
            .accessibilityHidden(true, isEnabled: style.accessibilityHidden)
            .accessibilityLabel(Text(style.accessibilityLabel ?? ""),
                                isEnabled: !style.accessibilityHidden && style.accessibilityLabel != nil)
    }

    private var padding: EdgeInsets {
        guard let padding = style.padding else { return EdgeInsets() }
        let points = { (token: SpacingToken?) in token.map { max(0, theme.spacing[$0]) } ?? 0 }
        return EdgeInsets(top: points(padding.top), leading: points(padding.leading),
                          bottom: points(padding.bottom), trailing: points(padding.trailing))
    }
}

/// A flexible frame for elements that declare `frame`, up to ``ElementStyle/maxNestedFrames``
/// deep; nothing for the others.
private struct DeclaredFrame: ViewModifier {
    let frame: ElementStyle.Frame?
    let declared: Bool
    @Environment(\.jsonRenderFrameNesting) private var nesting

    func body(content: Content) -> some View {
        if declared && nesting < ElementStyle.maxNestedFrames {
            content
                .environment(\.jsonRenderFrameNesting, nesting + 1)
                .frame(minWidth: frame?.minWidth, maxWidth: frame?.maxWidth,
                       minHeight: frame?.minHeight, maxHeight: frame?.maxHeight,
                       alignment: frame?.alignment ?? .center)
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// How many ancestors apply a declared `frame`.
    @Entry var jsonRenderFrameNesting = 0
}

/// The `background` fill: in the corner radius shape when there is one, else edge to edge
/// (ignoring safe areas, like `background(_:)`).
private struct BackgroundFill: View {
    let color: Color?
    let shape: AnyShape?

    var body: some View {
        if let color {
            if let shape { shape.fill(color) } else { color.ignoresSafeArea() }
        }
    }
}

/// Clips to the corner radius shape; without one, to a rectangle far larger than any view, so
/// nothing is cut.
private struct OptionalClipShape: Shape {
    let shape: AnyShape?

    func path(in rect: CGRect) -> Path {
        if let shape { return shape.path(in: rect) }
        return Path(rect.insetBy(dx: -1_000_000, dy: -1_000_000))
    }
}

extension ComponentContext {
    /// The element's style modifiers, with `defaults` for props it leaves unset.
    func style(defaults: [String: JSONValue] = [:]) -> ElementStyle {
        ElementStyle(props: props, defaults: defaults)
    }

    /// Applies the element's style modifiers (see ``ElementStyleModifier``).
    func styleModifier(defaults: [String: JSONValue] = [:]) -> ElementStyleModifier {
        // A literal null (which models emit for unset props) declares nothing.
        ElementStyleModifier(style: style(defaults: defaults), declaresFrame: (element.props["frame"] ?? .null) != .null)
    }
}

extension Props {
    /// A spacing prop: a token resolved through `theme`, or points.
    func spacing(_ key: String, theme: JSONRenderTheme) -> CGFloat? {
        if let token = string(key).flatMap(SpacingToken.init(rawValue:)) { return theme.spacing[token] }
        return double(key).map { CGFloat($0) }
    }
}
