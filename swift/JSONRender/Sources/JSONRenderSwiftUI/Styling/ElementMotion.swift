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

    /// What a marked state change gets inside the element: `nil` (no animation) for `none`,
    /// always; the element's curve when Reduce Motion is off; otherwise the transaction is left as
    /// it is.
    func scopeAnimation(reduceMotion: Bool) -> Animation?? {
        guard let animation else { return .none }
        if animation.curve == .none { return .some(nil) }
        return reduceMotion ? .none : .some(animation.animation)
    }
}

extension Transaction {
    /// Set on the transaction of a ``StateStore`` commit that may animate (see ``ElementMotion``).
    @Entry var jsonRenderStateChange = false
    /// Set by an element with `"animation": "none"`: nothing inside it adds an animation unless a
    /// nearer element sets a curve (which clears it).
    @Entry var jsonRenderAnimationOff = false
    /// Set on commits made under ``StateStore/withoutAnimation(_:)`` (typing, dragging, seeding).
    @Entry var jsonRenderContinuousInput = false
}

/// Animates state changes in an element's subtree with its `animation`.
///
/// Leaves the transaction alone when it isn't a marked state change and when the host disabled
/// animations (`disablesAnimations`); under Reduce Motion only `none` applies. `none` also
/// turns off the animations views inside add themselves (validation messages), through
/// ``EnvironmentValues/jsonRenderAnimationOff``; a nearer curve turns them back on.
struct ElementMotionModifier: ViewModifier {
    let motion: ElementMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let scope = motion.scopeAnimation(reduceMotion: reduceMotion)
        let curve = motion.animation?.curve
        content
            .transaction { transaction in
                guard transaction.jsonRenderStateChange || transaction.animation != nil, !transaction.disablesAnimations,
                      case .some(let animation) = scope else { return }
                // A host animation on an unmarked change is only ever taken away (`none`).
                if !transaction.jsonRenderStateChange && animation != nil { return }
                transaction.animation = animation
                transaction.jsonRenderAnimationOff = animation == nil
            }
            .transformEnvironment(\.jsonRenderAnimationOff) { off in
                if let curve { off = curve == .none }
            }
    }
}

extension EnvironmentValues {
    /// Inside an element with `"animation": "none"` (and no nearer curve).
    @Entry var jsonRenderAnimationOff = false
}

/// What ``TransitionFallback`` watches in one container: the children with a `transition` prop
/// that render now, and whether one entering or leaving has a transition.
@MainActor
struct TransitionWatch {
    /// The children with a `transition` prop that render now.
    var shown: Set<InstancePath.Step> = []
    /// For a child entering: whether its `transition` resolves to a token now.
    var entersWithTransition: @MainActor (InstancePath.Step) -> Bool = { _ in false }
    /// For a child leaving: whether it last rendered with a transition.
    var leavesWithTransition: @MainActor (InstancePath.Step) -> Bool = { _ in false }

    static var none: TransitionWatch { TransitionWatch() }
}

/// Gives the default curve to a marked state change in which a child with a `transition` enters
/// or leaves, when nothing above animates it: no ancestor set a curve, `none`, or
/// `disablesAnimations`, and Reduce Motion is off. Children that stay shown don't count, whatever
/// else changes about them (their order, their `transition`).
///
/// It is the parent's job (applied around the container the children render in) because
/// SwiftUI gives a view being inserted no transaction of its own to change.
struct TransitionFallback: ViewModifier {
    let watch: TransitionWatch
    @State private var memory = Memory()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The children shown at the last update and a count of the updates where one with a
    /// transition entered or left (what the transaction is keyed on).
    @MainActor
    final class Memory {
        var shown: Set<InstancePath.Step>?
        var changes = 0

        func advance(to watch: TransitionWatch) -> Int {
            defer { shown = watch.shown }
            guard let previous = shown, previous != watch.shown else { return changes }
            let entering = watch.shown.subtracting(previous)
            let leaving = previous.subtracting(watch.shown)
            if entering.contains(where: watch.entersWithTransition) || leaving.contains(where: watch.leavesWithTransition) {
                changes += 1
            }
            return changes
        }
    }

    func body(content: Content) -> some View {
        let reduceMotion = reduceMotion
        content.transaction(value: memory.advance(to: watch)) { transaction in
            guard !reduceMotion, transaction.jsonRenderStateChange, !transaction.disablesAnimations,
                  !transaction.jsonRenderAnimationOff, transaction.animation == nil else { return }
            transaction.animation = .default
        }
    }
}

/// The default fade of a validation message, kept out of changes that shouldn't animate:
/// continuous input (a `validateOn: "change"` error while typing), an element with
/// `"animation": "none"` around it, Reduce Motion, and `disablesAnimations`. A curve already on
/// the transaction (an element's `animation`) is kept.
struct ValidationMessageAnimation<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.jsonRenderAnimationOff) private var animationOff

    func body(content: Content) -> some View {
        let blocked = reduceMotion || animationOff
        content.transaction(value: value) { transaction in
            guard !blocked, !transaction.disablesAnimations, !transaction.jsonRenderAnimationOff,
                  !transaction.jsonRenderContinuousInput, transaction.animation == nil else { return }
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
