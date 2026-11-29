import SwiftUI

// Animation for `swiftui-screen` specs: the `animation` and `transition` style props.
//
// State commits are marked on their SwiftUI transaction (``Transaction/jsonRenderStateChange``,
// set by ``StateStore``). An element with `animation` adds its curve to marked transactions that
// pass through it, so only state changes animate: a spec that streams in, a new spec, the initial
// render and the state seeded from the spec are not marked, nor are writes from continuous inputs
// (text fields, sliders), which ``ComponentContext/binding(_:emitsChange:finishesEditing:animates:)``
// leaves unmarked.

/// An `animation` curve token.
enum AnimationCurveToken: String, CaseIterable, Sendable {
    case `default`, smooth, snappy, bouncy, easeInOut, linear, none
}

/// A `transition` token.
enum TransitionToken: String, CaseIterable, Sendable {
    case opacity, scale, slide, moveTop, moveBottom, moveLeading, moveTrailing

    /// The SwiftUI transition. `scale` and the moves also fade, so nothing pops at the end.
    var transition: AnyTransition {
        switch self {
        case .opacity: .opacity
        case .scale: .scale.combined(with: .opacity)
        case .slide: .slide
        case .moveTop: .move(edge: .top).combined(with: .opacity)
        case .moveBottom: .move(edge: .bottom).combined(with: .opacity)
        case .moveLeading: .move(edge: .leading).combined(with: .opacity)
        case .moveTrailing: .move(edge: .trailing).combined(with: .opacity)
        }
    }
}

/// An element's `animation` prop: a curve token, or `{ curve?, duration? }`.
struct AnimationSpec: Equatable, Sendable {
    /// Bounds of `duration`, in seconds.
    static let durationRange: ClosedRange<Double> = 0.05...2

    var curve: AnimationCurveToken
    /// Seconds, within ``durationRange``; `nil` uses the curve's own.
    var duration: Double?

    init(curve: AnimationCurveToken, duration: Double? = nil) {
        self.curve = curve
        self.duration = duration.map { min(max($0, Self.durationRange.lowerBound), Self.durationRange.upperBound) }
    }

    /// Reads a token or the object form; anything else (an unknown token, a non-number duration,
    /// an unknown member) reads as absent.
    init?(json: JSONValue?) {
        if let token = json?.stringValue {
            guard let curve = AnimationCurveToken(rawValue: token) else { return nil }
            self.init(curve: curve)
            return
        }
        guard let members = json?.objectValue,
              members.keys.allSatisfy({ $0 == "curve" || $0 == "duration" }) else { return nil }
        var curve = AnimationCurveToken.default
        if let value = members["curve"], value != .null {
            guard let token = value.stringValue.flatMap(AnimationCurveToken.init(rawValue:)) else { return nil }
            curve = token
        }
        var duration: Double?
        if let value = members["duration"], value != .null {
            guard let seconds = value.doubleValue, seconds.isFinite else { return nil }
            duration = seconds
        }
        self.init(curve: curve, duration: duration)
    }

    /// The SwiftUI animation; `nil` for `none`.
    var animation: Animation? {
        switch (curve, duration) {
        case (.none, _): nil
        case (.default, nil): .default
        case (.default, let seconds?): .spring(duration: seconds)
        case (.smooth, nil): .smooth
        case (.smooth, let seconds?): .smooth(duration: seconds)
        case (.snappy, nil): .snappy
        case (.snappy, let seconds?): .snappy(duration: seconds)
        case (.bouncy, nil): .bouncy
        case (.bouncy, let seconds?): .bouncy(duration: seconds)
        case (.easeInOut, nil): .easeInOut
        case (.easeInOut, let seconds?): .easeInOut(duration: seconds)
        case (.linear, nil): .linear
        case (.linear, let seconds?): .linear(duration: seconds)
        }
    }
}

/// The `animation` and `transition` props of one element.
struct ElementMotion: Equatable {
    var animation: AnimationSpec?
    var transition: TransitionToken?

    static let none = ElementMotion()

    /// `true` when the element sets neither prop.
    var isEmpty: Bool { self == .none }

    init(animation: AnimationSpec? = nil, transition: TransitionToken? = nil) {
        self.animation = animation
        self.transition = transition
    }

    /// Reads the props from resolved values.
    init(props: [String: JSONValue]) {
        animation = AnimationSpec(json: props["animation"])
        transition = props["transition"]?.stringValue.flatMap(TransitionToken.init(rawValue:))
    }

    /// The transition an element shows with: its own, as an opacity fade under Reduce Motion;
    /// SwiftUI's default fade when it sets none.
    func transition(reduceMotion: Bool) -> AnyTransition {
        guard let transition, !reduceMotion else { return .opacity }
        return transition.transition
    }

    /// What a marked state change gets inside the element: the element's curve (`nil` for
    /// `none`), when it sets `animation` and Reduce Motion is off; otherwise the transaction is
    /// left as it is.
    func scopeAnimation(reduceMotion: Bool) -> Animation?? {
        guard let animation, !reduceMotion else { return .none }
        return .some(animation.animation)
    }
}

extension Transaction {
    /// Set on the transaction of a ``StateStore`` commit that may animate (see ``ElementMotion``).
    @Entry var jsonRenderStateChange = false
    /// Set by an element with `"animation": "none"`: nothing inside it adds an animation unless a
    /// nearer element sets a curve (which clears it).
    @Entry var jsonRenderAnimationOff = false
}

/// Animates state changes in an element's subtree with its `animation`.
///
/// Leaves the transaction alone when it isn't a marked state change, when the host disabled
/// animations (`disablesAnimations`), and under Reduce Motion.
struct ElementMotionModifier: ViewModifier {
    let motion: ElementMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let scope = motion.scopeAnimation(reduceMotion: reduceMotion)
        content.transaction { transaction in
            guard transaction.jsonRenderStateChange, !transaction.disablesAnimations,
                  case .some(let animation) = scope else { return }
            transaction.animation = animation
            transaction.jsonRenderAnimationOff = animation == nil
        }
    }
}

/// Gives the default curve to a marked state change that adds or removes a member of
/// `members` (the children rendering now with a `transition`) when nothing above animates it:
/// no ancestor set a curve, `none`, or `disablesAnimations`, and Reduce Motion is off.
///
/// It is the parent's job (applied around the container the children render in) because
/// SwiftUI gives a view being inserted no transaction of its own to change.
struct TransitionFallback: ViewModifier {
    /// The children shown now that have a `transition`, by instance. A set, so reordering them
    /// is no change.
    let members: Set<InstancePath.Step>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let reduceMotion = reduceMotion
        content.transaction(value: members) { transaction in
            guard !reduceMotion, transaction.jsonRenderStateChange, !transaction.disablesAnimations,
                  !transaction.jsonRenderAnimationOff, transaction.animation == nil else { return }
            transaction.animation = .default
        }
    }
}

/// The element's `transition` (an opacity fade under Reduce Motion, SwiftUI's default fade when
/// unset), on the view inserted and removed when it is shown and hidden.
struct ElementTransition: ViewModifier {
    let motion: ElementMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(motion.transition(reduceMotion: reduceMotion))
    }
}

/// `Text` `contentTransition: "numericText"`: digits roll when the change animates. `value`
/// (the content when it is a number) gives the roll its direction; text content has none, since
/// guessing a number from formatted text (`9,95`) can read it wrongly.
struct NumericTextTransition: ViewModifier, Equatable {
    let isEnabled: Bool
    let value: Double?

    func body(content: Content) -> some View {
        // Applied only when set (on a leaf Text, so switching it rebuilds nothing below).
        if isEnabled {
            if let value {
                content.contentTransition(.numericText(value: value))
            } else {
                content.contentTransition(.numericText())
            }
        } else {
            content
        }
    }
}
