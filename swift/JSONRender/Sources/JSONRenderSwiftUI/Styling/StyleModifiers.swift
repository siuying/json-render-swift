import OSLog
import SwiftUI

/// The `swiftui-screen` style modifier props of one element, parsed. Unknown tokens and
/// malformed values read as absent; sizes are clamped to finite, non-negative points.
struct ElementStyle: Equatable {
    /// Modifier prop names, in application order. `animation` and `transition` are read by
    /// ``ElementMotion`` and applied around the whole element (``ElementMotionModifier``).
    static let keys = ["padding", "aspectRatio", "frame", "background", "border", "cornerRadius", "shadow",
                       "offset", "foreground", "opacity", "accessibilityLabel", "accessibilityHidden",
                       "animation", "transition"]
    /// Members of the `padding` object form.
    static let paddingEdges = ["horizontal", "vertical", "top", "bottom", "leading", "trailing"]
    /// Members of the `frame` object.
    static let frameKeys = ["width", "height", "minWidth", "maxWidth", "minHeight", "maxHeight", "alignment"]
    /// Members of the `border` object.
    static let borderKeys = ["color", "width"]
    /// Members of the `aspectRatio` object.
    static let aspectRatioKeys = ["ratio", "contentMode"]
    /// Members of the `offset` object.
    static let offsetKeys = ["x", "y"]
    /// The largest size a frame accepts, in points.
    static let maxDimension: CGFloat = 10_000
    /// The widest border, in points.
    static let maxBorderWidth: CGFloat = 20
    /// The accepted aspect ratios (width / height).
    static let aspectRatioRange: ClosedRange<Double> = 0.1...10
    /// The largest offset along each axis, in points (either direction).
    static let maxOffset: CGFloat = 1_000
    /// The border colour when the object form leaves it unset.
    static let defaultBorderColor = ColorToken.separator

    struct Padding: Equatable {
        var top, leading, bottom, trailing: SpacingToken?
    }

    struct Frame: Equatable {
        var minWidth, maxWidth, minHeight, maxHeight: CGFloat?
        var alignment: Alignment
    }

    /// A border width: a token resolved through the theme, or points.
    enum BorderWidth: Equatable {
        case token(BorderWidthToken)
        case points(CGFloat)
    }

    struct Border: Equatable {
        var color: ColorToken
        var width: BorderWidth
    }

    struct AspectRatio: Equatable {
        /// Width / height, within ``aspectRatioRange``.
        var ratio: CGFloat
        var contentMode: ContentMode
    }

    /// One offset axis: a spacing token resolved through the theme, or points.
    enum OffsetLength: Equatable {
        case token(SpacingToken)
        case points(CGFloat)
    }

    struct Offset: Equatable {
        var x, y: OffsetLength?
    }

    var padding: Padding?
    var aspectRatio: AspectRatio?
    var frame: Frame?
    var background: ColorToken?
    var border: Border?
    var cornerRadius: CornerRadiusToken?
    var shadow: ShadowToken?
    var offset: Offset?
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
        aspectRatio = Self.aspectRatio(props["aspectRatio"])
        frame = Self.frame(props["frame"])
        background = props.enum("background")
        border = Self.border(props["border"])
        cornerRadius = props.enum("cornerRadius")
        shadow = props.enum("shadow")
        offset = Self.offset(props["offset"])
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
        func points(_ key: String) -> CGFloat? {
            size.double(key).map { CGFloat(min(max($0, 0), maxDimension)) }
        }
        func dimension(_ key: String) -> CGFloat? {
            if size.string(key) == "fill" { return .infinity }
            return points(key)
        }
        var frame = Frame(
            minWidth: dimension("minWidth").flatMap { $0.isFinite ? $0 : nil },
            maxWidth: dimension("maxWidth"),
            minHeight: dimension("minHeight").flatMap { $0.isFinite ? $0 : nil },
            maxHeight: dimension("maxHeight"),
            alignment: size.enum("alignment", as: AlignmentToken.self)?.alignment ?? .center
        )
        // A fixed width or height is that axis's minimum and maximum, replacing both.
        if let width = points("width") { (frame.minWidth, frame.maxWidth) = (width, width) }
        if let height = points("height") { (frame.minHeight, frame.maxHeight) = (height, height) }
        // SwiftUI requires min <= max.
        if let min = frame.minWidth, let max = frame.maxWidth, max < min { frame.maxWidth = min }
        if let min = frame.minHeight, let max = frame.maxHeight, max < min { frame.maxHeight = min }
        let unsized = frame.minWidth == nil && frame.maxWidth == nil && frame.minHeight == nil && frame.maxHeight == nil
        return unsized ? nil : frame
    }

    /// A colour token (``BorderWidthToken/thin``), or `{ color?, width? }`. In the object form an
    /// unset (or `null`) member takes its default; an unknown member, an unknown token or a width
    /// outside 0...``maxBorderWidth`` leaves the element unbordered, as the validator rejects it.
    private static func border(_ value: JSONValue?) -> Border? {
        if let color = value?.stringValue.flatMap(ColorToken.init(rawValue:)) {
            return Border(color: color, width: .token(.thin))
        }
        guard let members = value?.objectValue, hasOnlyKnownMembers(members, borderKeys) else { return nil }
        let border = Props(members)
        var color = defaultBorderColor
        if border["color"] != nil && border["color"] != .null {
            guard let token = border.enum("color", as: ColorToken.self) else { return nil }
            color = token
        }
        var width = BorderWidth.token(.thin)
        if border["width"] != nil && border["width"] != .null {
            if let token = border.enum("width", as: BorderWidthToken.self) {
                width = .token(token)
            } else if let points = border.double("width"), (0...Double(maxBorderWidth)).contains(points) {
                width = .points(CGFloat(points))
            } else {
                return nil
            }
        }
        return Border(color: color, width: width)
    }

    /// A ratio, or `{ ratio, contentMode? }`; ratios outside ``aspectRatioRange`` are clamped,
    /// zero, negative and non-numeric ones read as absent.
    private static func aspectRatio(_ value: JSONValue?) -> AspectRatio? {
        if let members = value?.objectValue, !hasOnlyKnownMembers(members, aspectRatioKeys) { return nil }
        let members = value?.objectValue.map(Props.init)
        guard let ratio = members?.double("ratio") ?? value?.doubleValue, ratio.isFinite, ratio > 0 else { return nil }
        let clamped = min(max(ratio, aspectRatioRange.lowerBound), aspectRatioRange.upperBound)
        let fill = members?.string("contentMode") == "fill"
        return AspectRatio(ratio: CGFloat(clamped), contentMode: fill ? .fill : .fit)
    }

    /// Whether every non-null member of an object form is one of `keys` (the validator's strict
    /// objects): a misspelled or unsupported member (`"style": "dashed"`) drops the prop.
    private static func hasOnlyKnownMembers(_ members: [String: JSONValue], _ keys: [String]) -> Bool {
        members.allSatisfy { $0.value == .null || keys.contains($0.key) }
    }

    /// `{ x?, y? }`, each a spacing token or points clamped to ±``maxOffset``.
    private static func offset(_ value: JSONValue?) -> Offset? {
        guard let members = value?.objectValue, hasOnlyKnownMembers(members, offsetKeys) else { return nil }
        let axes = Props(members)
        func length(_ key: String) -> OffsetLength? {
            if let token = axes.enum(key, as: SpacingToken.self) { return .token(token) }
            return axes.double(key).map { .points(CGFloat(min(max($0, -maxOffset), maxOffset))) }
        }
        let offset = Offset(x: length("x"), y: length("y"))
        return offset == Offset() ? nil : offset
    }
}

/// Applies an ``ElementStyle`` in the catalog's order: padding, aspect ratio, frame, background,
/// border, corner radius (clipping), shadow, offset, foreground, opacity, accessibility. Tokens
/// resolve through the environment's ``JSONRenderTheme``.
///
/// The order places each layer: the aspect ratio box holds the padded content and the frame
/// sizes that box; background and border are drawn in the corner radius shape and inside the
/// clip (the border is stroked inside the element's edge, over its content); the shadow comes
/// after the clip so it shows outside the clipped shape; the offset moves the drawn element,
/// shadow included, after layout, so it never changes the space the element takes.
///
/// Padding, background, border, clip, shadow, offset, opacity and accessibility are always
/// applied, with a neutral value for an unset prop (zero padding, no fill, no stroke, an
/// unbounded clip, a clear zero-radius shadow, a zero offset, full opacity, disabled
/// accessibility overrides), so they never change the content's structural identity.
///
/// `aspectRatio`, `frame` and `foreground` have no neutral form: an always-on flexible frame or
/// ratio box makes nested stacks re-measure their children at every level (exponential in
/// depth), and any foreground style replaces the inherited one, hierarchical level
/// (`.secondary`, `.tertiary`, …) included. So each is applied only while its value resolves to
/// a valid ratio, frame or colour token. Gaining or losing one rebuilds the element's subtree
/// once: values bound to state and unbound input values (kept by the session per element
/// instance) are unaffected, while view-local state such as focus or a scroll position starts
/// over.
struct ElementStyleModifier: ViewModifier {
    let key: String
    let style: ElementStyle
    /// ``RenderLimits/maxNestedFrames`` of the session.
    let maxNestedFrames: Int
    /// The content's ideal size changes by itself (a remote `Image`), so an aspect ratio box
    /// with nothing offered takes a fixed size instead of the content's.
    var contentChangesIdealSize = false
    @Environment(\.jsonRenderTheme) private var theme

    func body(content: Content) -> some View {
        let shape = style.cornerRadius.map(theme.shape)
        let shadow = style.shadow.map { theme.shadows[$0] } ?? .none
        content
            .padding(padding)
            .modifier(AppliedSizing(key: key, aspectRatio: style.aspectRatio, stableIdeal: contentChangesIdealSize,
                                    frame: style.frame, limit: maxNestedFrames))
            .background { BackgroundFill(color: style.background.map { theme.colors[$0] }, shape: shape) }
            .overlay { BorderStroke(color: style.border.map { theme.colors[$0.color] }, width: borderWidth, shape: shape ?? .rectangle) }
            .clipShape(OptionalClipShape(shape: shape))
            .shadow(color: shadow.color, radius: max(0, shadow.radius), x: shadow.x, y: shadow.y)
            .offset(offset)
            .modifier(AppliedForeground(color: style.foreground.map { theme.colors[$0] }))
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

    private var borderWidth: CGFloat {
        switch style.border?.width {
        case .token(let token): min(max(0, theme.borderWidth[token]), ElementStyle.maxBorderWidth)
        case .points(let points): points
        case nil: 0
        }
    }

    private var offset: CGSize {
        func points(_ length: ElementStyle.OffsetLength?) -> CGFloat {
            switch length {
            case .token(let token): theme.spacing[token]
            case .points(let points): points
            case nil: 0
            }
        }
        return CGSize(width: points(style.offset?.x), height: points(style.offset?.y))
    }
}

/// The aspect ratio box and the flexible frame, when the element has a valid ratio or frame
/// and fewer than `limit` (``RenderLimits/maxNestedFrames``) sized elements around it;
/// otherwise the content as is. An element with both counts once.
private struct AppliedSizing: ViewModifier {
    let key: String
    let aspectRatio: ElementStyle.AspectRatio?
    let stableIdeal: Bool
    let frame: ElementStyle.Frame?
    let limit: Int
    @Environment(\.jsonRenderFrameNesting) private var nesting

    func body(content: Content) -> some View {
        if aspectRatio != nil || frame != nil, nesting < limit {
            content
                .environment(\.jsonRenderFrameNesting, nesting + 1)
                .modifier(AspectRatioBox(aspectRatio: aspectRatio, stableIdeal: stableIdeal))
                .modifier(FlexibleFrame(frame: frame))
        } else {
            #if DEBUG
            if aspectRatio != nil || frame != nil {
                let _ = Logger.jsonRender.debug(
                    "Ignoring the frame and aspect ratio of \(key, privacy: .public): it is nested in \(limit) sized elements (RenderLimits.maxNestedFrames)"
                )
            }
            #endif
            content
        }
    }
}

/// A box of the ratio (the largest that fits the offered size for `fit`, the smallest that
/// covers it for `fill`), with the content proposed the box's size and cut at its edges. The
/// box, not the content, sets the size, so an `Image` keeps the same size while its `url`
/// loads, after it loads and when it fails, and a `fill` image is cropped to the box.
private struct AspectRatioBox: ViewModifier {
    let aspectRatio: ElementStyle.AspectRatio?
    let stableIdeal: Bool

    func body(content: Content) -> some View {
        if let aspectRatio {
            AspectRatioLayout(ratio: aspectRatio.ratio, fill: aspectRatio.contentMode == .fill, stableIdeal: stableIdeal) { content }
                .clipped()
        } else {
            content
        }
    }
}

/// Sizes itself to a `ratio` box (width / height) and centres its one subview in it, proposing
/// the box. When neither side is offered, the box takes the content's ideal width (or height),
/// except when `stableIdeal` is set for content whose ideal size changes on its own (a remote
/// image while it loads, once loaded and when it fails): then it is ``unconstrainedWidth``
/// wide, so it never resizes between phases.
struct AspectRatioLayout: Layout {
    /// The box's width when nothing is offered and the content's ideal size isn't stable.
    static let unconstrainedWidth: CGFloat = 100

    let ratio: CGFloat
    let fill: Bool
    var stableIdeal = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let finite = { (value: CGFloat?) in value.flatMap { $0.isFinite ? max(0, $0) : nil } }
        switch (finite(proposal.width), finite(proposal.height)) {
        case let (width?, height?):
            let boxWidth = fill ? max(width, height * ratio) : min(width, height * ratio)
            return CGSize(width: boxWidth, height: boxWidth / ratio)
        case let (width?, nil):
            return CGSize(width: width, height: width / ratio)
        case let (nil, height?):
            return CGSize(width: height * ratio, height: height)
        case (nil, nil):
            if stableIdeal {
                return CGSize(width: Self.unconstrainedWidth, height: Self.unconstrainedWidth / ratio)
            }
            let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
            if ideal.width > 0 { return CGSize(width: ideal.width, height: ideal.width / ratio) }
            return CGSize(width: ideal.height * ratio, height: ideal.height)
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
        }
    }
}

private struct FlexibleFrame: ViewModifier {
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

/// The foreground colour when the element sets one; otherwise the content as is, so it keeps
/// the inherited style exactly.
private struct AppliedForeground: ViewModifier {
    let color: Color?

    func body(content: Content) -> some View {
        if let color {
            content.foregroundStyle(color)
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// How many ancestors apply a `frame`.
    @Entry var jsonRenderFrameNesting = 0
}

/// The `background` fill: in the corner radius shape when there is one, else edge to edge
/// (ignoring safe areas, like `background(_:)`).
private struct BackgroundFill: View {
    let color: Color?
    let shape: ElementShape?

    var body: some View {
        if let color {
            if let shape { shape.fill(color) } else { color.ignoresSafeArea() }
        }
    }
}

/// The `border`, drawn inside the element's edge in its corner radius shape (a capsule for
/// `full`), so the clip never cuts it. Draws nothing without a border; never takes touches.
private struct BorderStroke: View {
    let color: Color?
    let width: CGFloat
    let shape: ElementShape

    var body: some View {
        if let color, width > 0 {
            BorderRing(shape: shape, width: width)
                .fill(color, style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
        }
    }
}

/// The ring between `shape` and `shape` inset by `width`, filled even-odd. A width of half the
/// short side or more fills the whole shape (a stroke of that width would inset its path to
/// nothing and draw nothing).
struct BorderRing: Shape {
    let shape: ElementShape
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        let width = min(max(0, width), min(rect.width, rect.height) / 2)
        var path = shape.path(in: rect)
        guard width > 0 else { return Path() }
        path.addPath(shape.inset(by: width).path(in: rect))
        return path
    }
}

/// Clips to the corner radius shape; without one, to a rectangle far larger than any view, so
/// nothing is cut.
private struct OptionalClipShape: Shape {
    let shape: ElementShape?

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
        ElementStyleModifier(key: key, style: style(defaults: defaults), maxNestedFrames: session.renderLimits.maxNestedFrames,
                             contentChangesIdealSize: ImageComponent.loadsRemotely(type: element.type, props: props))
    }
}

extension Props {
    /// A spacing prop: a token resolved through `theme`, or points.
    func spacing(_ key: String, theme: JSONRenderTheme) -> CGFloat? {
        if let token = string(key).flatMap(SpacingToken.init(rawValue:)) { return theme.spacing[token] }
        return double(key).map { CGFloat($0) }
    }
}
