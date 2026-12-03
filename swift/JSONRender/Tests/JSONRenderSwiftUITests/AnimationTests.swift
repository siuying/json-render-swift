import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

@Suite("Animation props")
struct AnimationParsingTests {
    @Test func curveTokens() {
        for token in AnimationCurveToken.allCases {
            #expect(AnimationSpec(json: .string(token.rawValue)) == AnimationSpec(curve: token))
        }
        #expect(AnimationSpec(json: "smooth")?.animation == .smooth)
        #expect(AnimationSpec(json: "none")?.animation == nil)
        #expect(AnimationSpec(json: "none") != nil)
    }

    @Test func objectForm() {
        #expect(AnimationSpec(json: ["curve": "snappy", "duration": 0.4]) == AnimationSpec(curve: .snappy, duration: 0.4))
        #expect(AnimationSpec(json: ["duration": 0.3]) == AnimationSpec(curve: .default, duration: 0.3))
        #expect(AnimationSpec(json: ["curve": "linear"]) == AnimationSpec(curve: .linear))
        #expect(AnimationSpec(json: ["curve": "easeInOut", "duration": 0.5])?.animation == .easeInOut(duration: 0.5))
        #expect(AnimationSpec(json: [:]) == AnimationSpec(curve: .default))
    }

    @Test func durationIsClamped() {
        #expect(AnimationSpec(json: ["duration": 30])?.duration == AnimationSpec.durationRange.upperBound)
        #expect(AnimationSpec(json: ["duration": 0])?.duration == AnimationSpec.durationRange.lowerBound)
        #expect(AnimationSpec(json: ["duration": -1])?.duration == AnimationSpec.durationRange.lowerBound)
    }

    @Test func malformedValuesReadAsAbsent() {
        #expect(AnimationSpec(json: "wobbly") == nil)
        #expect(AnimationSpec(json: 3) == nil)
        #expect(AnimationSpec(json: ["curve": "wobbly"]) == nil)
        #expect(AnimationSpec(json: ["duration": "fast"]) == nil)
        #expect(AnimationSpec(json: ["curve": "smooth", "delay": 1]) == nil)
        #expect(AnimationSpec(json: nil) == nil)
        #expect(ElementMotion(props: ["transition": "spin"]).transition == nil)
        #expect(ElementMotion(props: ["transition": ["move": "top"]]).transition == nil)
    }

    @Test func transitions() {
        for token in TransitionToken.allCases {
            #expect(ElementMotion(props: ["transition": .string(token.rawValue)]).transition == token)
        }
        #expect(ElementMotion(props: [:]).isEmpty)
    }

    @Test func reduceMotionDropsTheCurveAndFades() {
        let motion = ElementMotion(animation: AnimationSpec(curve: .bouncy), transition: .moveBottom)
        #expect(motion.scopeAnimation(reduceMotion: false) == .some(.bouncy))
        #expect(motion.scopeAnimation(reduceMotion: true) == .none)
        // `none` sets no animation, which is not the same as leaving the transaction alone.
        #expect(ElementMotion(animation: AnimationSpec(curve: .none)).scopeAnimation(reduceMotion: false) == .some(nil))
        #expect(ElementMotion().scopeAnimation(reduceMotion: false) == .none)
    }
}

/// Which SwiftUI transactions animate: the transactions views inside a screen are updated in.
@Suite("Animated state changes", .serialized)
@MainActor
struct AnimatedTransactionTests {
    /// What the probe saw in each transaction it was updated in.
    final class Recorder {
        struct Entry { let animated: Bool; let marked: Bool }
        var entries: [Entry] = []
        var context: ComponentContext?
        var appeared: [Entry] = []

        func reset() { entries = []; appeared = [] }
        /// Whether any transaction since the last ``reset()`` animated.
        var animated: Bool { entries.contains { $0.animated } }
    }

    /// Records the transactions its subtree updates in; reads its `value` prop (so a change of a
    /// bound value re-renders it).
    struct ProbeView: View {
        let context: ComponentContext
        let recorder: Recorder

        var body: some View {
            let _ = (recorder.context = context)
            Text(context.props.string("value") ?? context.binding("text").wrappedValue?.stringValue ?? "")
                .transaction { transaction in
                    recorder.entries.append(.init(animated: transaction.animation != nil, marked: transaction.jsonRenderStateChange))
                }
                .onAppear {
                    recorder.appeared.append(.init(animated: false, marked: false))
                }
        }
    }

    private func registry(_ recorder: Recorder) -> ComponentRegistry {
        ComponentRegistry.screen
            .registering("Probe") { context in
                ProbeView(context: context, recorder: recorder)
            }
            // A container recording the transactions its children are inserted and removed in
            // (a view being inserted gets none of its own).
            // FieldContainer's layout with a probe inside its validation message animation.
            .registering("ProbeField") { context in
                let error = context.errors.first
                let _ = (recorder.context = context)
                VStack {
                    Text(context.binding("value").wrappedValue?.stringValue ?? "")
                    if let error { Text(error) }
                }
                .transaction { transaction in
                    recorder.entries.append(.init(animated: transaction.animation != nil, marked: transaction.jsonRenderStateChange))
                }
                .modifier(ValidationMessageAnimation(value: error))
            }
            .registering("ProbeStack") { context in
                VStack { context.children }
                    .transaction { transaction in
                        recorder.entries.append(.init(animated: transaction.animation != nil, marked: transaction.jsonRenderStateChange))
                    }
            }
    }

    private func host(_ session: FormSession, _ recorder: Recorder, reduceMotion: Bool = false) -> ScreenHosting.Host {
        let registry = registry(recorder)
        return ScreenHosting.Host(NavigationStack {
            JSONRenderView(session: session)
                .jsonRenderRegistry(registry)
                .environment(\._accessibilityReduceMotion, reduceMotion)
        })
    }

    /// A probe showing `/count`, in a VStack with `parentProps`.
    private func spec(parentProps: [String: JSONValue], probeProps: [String: JSONValue] = [:]) -> Spec {
        var probe = probeProps
        probe["value"] = ["$state": "/count"]
        return screenSpec([
            "root": ["type": "VStack", "children": ["parent", "button"]],
            "parent": ["type": "VStack", "props": .object(parentProps), "children": ["probe"]],
            "probe": ["type": "Probe", "props": .object(probe)],
            "button": [
                "type": "Button", "props": ["label": "Add"],
                "on": ["press": ["action": "setState", "params": ["statePath": "/count", "value": 2]]],
            ],
        ], state: ["count": 1, "text": ""])
    }

    @Test func stateChangesAnimateInsideAnAnimatedElement() throws {
        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: ["animation": "smooth"]))
        let host = host(session, recorder)
        defer { host.close() }
        #expect(!recorder.animated, "the initial render does not animate")

        recorder.reset()
        session.store.set(5, at: "/count")
        host.layout()
        #expect(recorder.animated)
        #expect(recorder.entries.contains { $0.animated && $0.marked })
    }

    @Test func actionsAnimateInsideAnAnimatedElement() async throws {
        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: ["animation": ["curve": "snappy", "duration": 0.3]]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        await session.emit("press", from: "button")
        host.layout()
        #expect(session.store.peek(at: "/count") == 2)
        #expect(recorder.animated)
    }

    @Test func stateChangesOutsideAnimatedElementsDoNotAnimate() throws {
        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: ["padding": "md"]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.set(5, at: "/count")
        host.layout()
        #expect(recorder.entries.contains { $0.marked }, "the commit is marked")
        #expect(!recorder.animated)
    }

    @Test func hostWithAnimationAnimatesAnywhere() throws {
        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: [:]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        withAnimation(.easeInOut) { session.store.set(5, at: "/count") }
        host.layout()
        #expect(recorder.animated)
    }

    @Test func noneStopsAnimationInsideAnAnimatedAncestor() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": "bouncy"], "children": ["parent"]],
            "parent": ["type": "VStack", "props": ["animation": "none"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["value": ["$state": "/count"]]],
        ], state: ["count": 1]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.set(5, at: "/count")
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    @Test func typingDoesNotAnimate() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": "smooth"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["text": ["$bindState": "/text"]]],
        ], state: ["text": ""]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        try #require(recorder.context).textBinding("text").wrappedValue = "hello"
        host.layout()
        #expect(session.store.peek(at: "/text") == "hello")
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)

        // A discrete control's write (a Toggle, a Picker) does animate.
        recorder.reset()
        try #require(recorder.context).binding("text", emitsChange: false).wrappedValue = "bye"
        host.layout()
        #expect(recorder.animated)
    }

    @Test func specUpdatesAndSeededStateDoNotAnimate() throws {
        let recorder = Recorder()
        var elements: [String: JSONValue] = [
            "root": ["type": "VStack", "props": ["animation": "smooth"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["value": ["$state": "/count"]]],
        ]
        let session = FormSession(spec: screenSpec(elements, state: ["count": 1]))
        let host = host(session, recorder)
        defer { host.close() }

        // A streamed patch: a new seed value and a new element.
        recorder.reset()
        elements["root"] = ["type": "VStack", "props": ["animation": "smooth"], "children": ["probe", "more"]]
        elements["more"] = ["type": "Probe", "props": ["value": "streamed"]]
        session.spec = screenSpec(elements, state: ["count": 7])
        host.layout()
        #expect(session.store.peek(at: "/count") == 7)
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
        #expect(!recorder.entries.contains { $0.marked })
    }

    @Test func reduceMotionTurnsSpecAnimationOff() throws {
        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: ["animation": "smooth"]))
        let host = host(session, recorder, reduceMotion: true)
        defer { host.close() }

        recorder.reset()
        session.store.set(5, at: "/count")
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    /// A Toggle-driven card: `visible` reads /ui/open.
    private func revealSpec(cardProps: [String: JSONValue], parentProps: [String: JSONValue] = [:]) -> Spec {
        screenSpec([
            "root": ["type": "ProbeStack", "props": .object(parentProps), "children": ["card"]],
            "card": [
                "type": "VStack", "props": .object(cardProps), "visible": ["$state": "/ui/open"], "children": ["probe"],
            ],
            "probe": ["type": "Probe", "props": ["value": "Details"]],
        ], state: ["ui": ["open": false]])
    }

    @Test func aTransitionAnimatesItsOwnAppearance() throws {
        let recorder = Recorder()
        let session = FormSession(spec: revealSpec(cardProps: ["transition": "moveTop"]))
        let host = host(session, recorder)
        defer { host.close() }
        #expect(recorder.appeared.isEmpty)

        session.store.set(true, at: "/ui/open")
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(recorder.animated, "inserted in an animated transaction")
    }

    @Test func withoutTransitionOrAnimationAppearanceDoesNotAnimate() throws {
        let recorder = Recorder()
        let session = FormSession(spec: revealSpec(cardProps: ["padding": "md"]))
        let host = host(session, recorder)
        defer { host.close() }

        session.store.set(true, at: "/ui/open")
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(!recorder.animated)
    }

    @Test func aTransitionUsesTheAncestorsCurveAndRespectsReduceMotion() throws {
        for reduceMotion in [false, true] {
            let recorder = Recorder()
            let session = FormSession(spec: revealSpec(cardProps: ["transition": "scale"], parentProps: ["animation": "linear"]))
            let host = host(session, recorder, reduceMotion: reduceMotion)
            session.store.set(true, at: "/ui/open")
            host.layout()
            #expect(recorder.appeared.count == 1)
            #expect(recorder.animated == !reduceMotion)
            host.close()
        }
    }

    @Test func revealingDuringStreamingDoesNotAnimate() throws {
        let recorder = Recorder()
        var elements: [String: JSONValue] = [
            "root": ["type": "ProbeStack", "props": ["animation": "smooth"], "children": ["card"]],
        ]
        let session = FormSession(spec: screenSpec(elements, state: ["ui": ["open": true]]))
        let host = host(session, recorder)
        defer { host.close() }

        // The card and its probe stream in after the first render.
        elements["card"] = ["type": "VStack", "props": ["transition": "opacity"], "visible": ["$state": "/ui/open"], "children": ["probe"]]
        elements["probe"] = ["type": "Probe", "props": ["value": "Details"]]
        session.spec = screenSpec(elements, state: ["ui": ["open": true]])
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(!recorder.animated)
    }

    @Test func repeatRowsWithATransitionAnimateComingAndGoing() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": [
                "type": "ProbeStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"],
            ],
            "row": ["type": "Probe", "props": ["value": ["$item": "title"], "transition": "moveLeading"]],
        ], state: ["items": [["id": "a", "title": "A"]]]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.set([["id": "a", "title": "A"], ["id": "b", "title": "B"]], at: "/items")
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(recorder.animated)

        recorder.reset()
        session.store.set([["id": "a", "title": "Renamed"], ["id": "b", "title": "B"]], at: "/items")
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated, "editing a row adds or removes nothing")

        recorder.reset()
        session.store.set([["id": "b", "title": "B"]], at: "/items")
        host.layout()
        #expect(recorder.animated)
    }

    @Test func repeatRowsAddedAndRemovedAnimateInAnAnimatedRepeat() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": [
                "type": "ProbeStack", "props": ["animation": "smooth"],
                "repeat": ["statePath": "/items", "key": "id"], "children": ["row"],
            ],
            "row": ["type": "Probe", "props": ["value": ["$item": "title"], "transition": "slide"]],
        ], state: ["items": [["id": "a", "title": "A"]]]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.set([["id": "a", "title": "A"], ["id": "b", "title": "B"]], at: "/items")
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(recorder.animated)

        recorder.reset()
        session.store.set([["id": "b", "title": "B"]], at: "/items")
        host.layout(settle: 0.6)
        #expect(session.store.peek(at: "/items")?.arrayValue?.count == 1)
        #expect(recorder.animated)
    }

    // MARK: Review regressions

    @Test func noneIsHonouredByANestedTransitionFallback() throws {
        // A `none` scope, a plain stack, then a card with a transition: no default curve.
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": "none"], "children": ["stack"]],
            "stack": ["type": "ProbeStack", "children": ["card"]],
            "card": ["type": "VStack", "props": ["transition": "moveTop"], "visible": ["$state": "/ui/open"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["value": "Details"]],
        ], state: ["ui": ["open": false]]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.set(true, at: "/ui/open")
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    @Test func aNearerCurveInsideNoneStillAnimates() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": "none"], "children": ["stack"]],
            "stack": ["type": "ProbeStack", "props": ["animation": "snappy"], "children": ["card"]],
            "card": ["type": "VStack", "props": ["transition": "moveTop"], "visible": ["$state": "/ui/open"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["value": "Details"]],
        ], state: ["ui": ["open": false]]))
        let host = host(session, recorder)
        defer { host.close() }

        session.store.set(true, at: "/ui/open")
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(recorder.animated)
    }

    @Test func aSpecPatchFromAStoreObserverDoesNotAnimate() throws {
        let recorder = Recorder()
        var elements: [String: JSONValue] = [
            "root": ["type": "ProbeStack", "props": ["animation": "smooth"], "children": ["first"]],
            "first": ["type": "Probe", "props": ["value": "First"]],
        ]
        let session = FormSession(spec: screenSpec(elements, state: ["trigger": 0, "seed": 1]))
        let host = host(session, recorder)
        defer { host.close() }

        // The observer patches the spec (same root: a new element and a new seed value) inside
        // the marked transaction of the commit it observes.
        elements["root"] = ["type": "ProbeStack", "props": ["animation": "smooth"], "children": ["first", "second"]]
        elements["second"] = ["type": "Probe", "props": ["value": ["$state": "/seed"]]]
        let patched = screenSpec(elements, state: ["trigger": 0, "seed": 2])
        session.store.addObserver { change in
            if change.pointers == ["/trigger"] { session.spec = patched }
        }
        recorder.reset()
        session.store.set(1, at: "/trigger")
        host.layout()
        #expect(session.spec?.elements["second"] != nil)
        #expect(recorder.appeared.count == 1)
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    @Test func aSpecUpdateInsideWithAnimationDoesNotAnimate() throws {
        let recorder = Recorder()
        var elements: [String: JSONValue] = [
            "root": ["type": "ProbeStack", "children": ["first"]],
            "first": ["type": "Probe", "props": ["value": "First"]],
        ]
        let session = FormSession(spec: screenSpec(elements))
        let host = host(session, recorder)
        defer { host.close() }

        elements["root"] = ["type": "ProbeStack", "children": ["first", "second"]]
        elements["second"] = ["type": "Probe", "props": ["value": "Second"]]
        recorder.reset()
        withAnimation { session.spec = screenSpec(elements) }
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(!recorder.animated)
    }

    @Test func typingDoesNotAnimateThroughWatchersOrChangeActions() async throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": "smooth"], "children": ["field", "watched", "changed"]],
            "field": [
                "type": "Probe", "props": ["text": ["$bindState": "/text"]],
                "on": ["change": ["action": "setState", "params": ["statePath": "/changed", "value": "yes"]]],
                "watch": ["/text": ["action": "setState", "params": ["statePath": "/watched", "value": "yes"]]],
            ],
            "watched": ["type": "Probe", "props": ["value": ["$state": "/watched"]]],
            "changed": ["type": "Probe", "props": ["value": ["$state": "/changed"]]],
        ], state: ["text": "", "watched": "no", "changed": "no"]))
        let host = host(session, recorder)
        defer { host.close() }
        // The field's context (the recorder keeps the last probe's).
        let context = ComponentContext(
            key: "field", element: try #require(session.spec?.elements["field"]), props: Props([:]), session: session,
            bindings: ["text": "/text"], path: InstancePath(keys: ["root", "field"])
        )
        recorder.reset()
        context.textBinding("text").wrappedValue = "h"
        for _ in 0..<20 where session.store.peek(at: "/watched") != "yes" || session.store.peek(at: "/changed") != "yes" {
            try await Task.sleep(for: .milliseconds(20))
        }
        host.layout()
        #expect(session.store.peek(at: "/watched") == "yes")
        #expect(session.store.peek(at: "/changed") == "yes")
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)

        // The same chains after a discrete write do animate.
        session.store.set("no", at: "/watched")
        session.store.set("no", at: "/changed")
        host.layout()
        recorder.reset()
        context.binding("text", finishesEditing: true).wrappedValue = "hi"
        for _ in 0..<20 where session.store.peek(at: "/watched") != "yes" || session.store.peek(at: "/changed") != "yes" {
            try await Task.sleep(for: .milliseconds(20))
        }
        host.layout()
        #expect(recorder.animated)
    }

    @Test func reorderingRowsWithATransitionDoesNotAnimate() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ProbeStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": ["type": "Probe", "props": ["value": ["$item": "title"], "transition": "moveLeading"]],
        ], state: ["items": [["id": "a", "title": "A"], ["id": "b", "title": "B"]]]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.set([["id": "b", "title": "B"], ["id": "a", "title": "A"]], at: "/items")
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    @Test func aNullTransitionGetsNoDefaultCurve() throws {
        for transition: JSONValue in [.null, ["$state": "/unset"], "spin"] {
            let recorder = Recorder()
            let session = FormSession(spec: revealSpec(cardProps: ["transition": transition]))
            let host = host(session, recorder)
            session.store.set(true, at: "/ui/open")
            host.layout()
            #expect(recorder.appeared.count == 1)
            #expect(!recorder.animated, "transition \(transition)")
            host.close()
        }
        // A transition bound to state resolves.
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ProbeStack", "children": ["card"]],
            "card": ["type": "VStack", "props": ["transition": ["$state": "/ui/transition"]], "visible": ["$state": "/ui/open"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["value": "Details"]],
        ], state: ["ui": ["open": false, "transition": "scale"]]))
        let host = host(session, recorder)
        defer { host.close() }
        session.store.set(true, at: "/ui/open")
        host.layout()
        #expect(recorder.animated)
    }

    @Test func disablesAnimationsWinsOverSpecCurves() throws {
        var disabled = Transaction()
        disabled.disablesAnimations = true

        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: ["animation": "smooth"]))
        let host = host(session, recorder)
        defer { host.close() }
        recorder.reset()
        withTransaction(disabled) { session.store.set(5, at: "/count") }
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)

        let revealRecorder = Recorder()
        let reveal = FormSession(spec: revealSpec(cardProps: ["transition": "moveTop"]))
        let revealHost = self.host(reveal, revealRecorder)
        defer { revealHost.close() }
        withTransaction(disabled) { reveal.store.set(true, at: "/ui/open") }
        revealHost.layout()
        #expect(revealRecorder.appeared.count == 1)
        #expect(!revealRecorder.animated)
    }

    final class RootLog: @unchecked Sendable {
        var animated: [Bool] = []
    }

    @Test func aRootWithATransitionAnimatesComingAndGoing() throws {
        for transition: JSONValue in ["moveBottom", .null] {
            let log = RootLog()
            let recorder = Recorder()
            let session = FormSession(spec: screenSpec([
                "root": ["type": "Probe", "props": ["value": "Root", "transition": transition], "visible": ["$state": "/ui/open"]],
            ], state: ["ui": ["open": false]]))
            let registry = registry(recorder)
            let host = ScreenHosting.Host(NavigationStack {
                JSONRenderView(session: session)
                    .jsonRenderRegistry(registry)
                    .environment(\.jsonRenderRootTransactionProbe) { log.animated.append($0) }
            })
            log.animated = []
            session.store.set(true, at: "/ui/open")
            host.layout()
            #expect(recorder.appeared.count == 1)
            #expect(log.animated.contains(true) == (transition != .null), "shown, transition \(transition)")

            log.animated = []
            session.store.set(false, at: "/ui/open")
            host.layout()
            #expect(log.animated.contains(true) == (transition != .null), "hidden, transition \(transition)")
            host.close()
        }
    }

    @Test func theOldBindingSignatureStillExists() throws {
        let session = FormSession(spec: screenSpec(["root": ["type": "Probe"]]))
        let context = ComponentContext(key: "root", element: try #require(session.spec?.elements["root"]), props: Props([:]),
                                       session: session, bindings: [:])
        let old: (String, Bool, Bool) -> Binding<JSONValue?> = context.binding(_:emitsChange:finishesEditing:)
        let new: (String, Bool, Bool, Bool) -> Binding<JSONValue?> = context.binding(_:emitsChange:finishesEditing:animates:)
        _ = old("value", false, false)
        _ = new("value", false, false, false)
    }

    @Test func numericTextDirectionComesOnlyFromNumbers() {
        #expect(TextComponent.numericTransition(Props(["content": "9,95"])) == NumericTextTransition(isEnabled: false, value: nil))
        #expect(TextComponent.numericTransition(Props(["content": "9,95", "contentTransition": "numericText"]))
                == NumericTextTransition(isEnabled: true, value: nil))
        #expect(TextComponent.numericTransition(Props(["content": 9.95, "contentTransition": "numericText"]))
                == NumericTextTransition(isEnabled: true, value: 9.95))
        #expect(TextComponent.numericTransition(Props(["content": "10", "contentTransition": "interpolate"])).isEnabled == false)
    }

    @Test func pickerLikeWritesAnimate() throws {
        // A control that commits each change (Picker, DatePicker, Toggle): the default binding.
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "props": ["animation": "smooth"], "children": ["probe"]],
            "probe": ["type": "Probe", "props": ["text": ["$bindState": "/choice"]]],
        ], state: ["choice": "a"]))
        let host = host(session, recorder)
        defer { host.close() }
        recorder.reset()
        try #require(recorder.context).binding("text", finishesEditing: true).wrappedValue = "b"
        host.layout()
        #expect(recorder.animated)
    }

    @Test func transitionMembershipIsBoundedByThePlan() throws {
        let items: [JSONValue] = (0..<5_000).map { ["id": .string("i\($0)"), "title": .string("Row \($0)")] }
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["list", "plain"]],
            "list": ["type": "LazyVStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": ["type": "Probe", "props": ["value": ["$item": "title"], "transition": "opacity"]],
            "plain": ["type": "VStack", "children": ["other"]],
            "other": ["type": "Probe", "props": ["value": ["$state": "/other"]]],
        ], state: ["items": .array(items), "other": "x"]), renderLimits: RenderLimits(maxElements: 500))
        let host = host(session, recorder)
        defer { host.close() }
        let planned = session.planNode(at: InstancePath(keys: ["root", "list"]))?.children.count ?? 0
        #expect(planned > 0 && planned < 5_000, "the limits cut the list")
        #expect(session.transitionMembershipChecks <= planned * 3)

        // Editing a row's data or unrelated state checks no membership again.
        let checks = session.transitionMembershipChecks
        session.store.set("Renamed", at: "/items/0/title")
        session.store.set("y", at: "/other")
        host.layout()
        #expect(session.transitionMembershipChecks == checks)
    }

    // MARK: Second review

    @Test func aTransitionChangingOnAMountedChildDoesNotAnimate() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ProbeStack", "children": ["card"]],
            "card": ["type": "Probe", "props": ["value": ["$state": "/label"], "transition": ["$state": "/motion"]], "visible": ["$state": "/open"]],
        ], state: ["open": true, "label": "A", "motion": .null]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.update([("/motion", "scale"), ("/label", "B")])
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated, "the card stays shown")

        // Leaving with the transition it now renders with animates.
        recorder.reset()
        session.store.set(false, at: "/open")
        host.layout()
        #expect(recorder.animated)
    }

    @Test func aRootsTransitionChangingWhileShownDoesNotAnimate() throws {
        let log = RootLog()
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Probe", "props": ["value": ["$state": "/label"], "transition": ["$state": "/motion"]], "visible": ["$state": "/open"]],
        ], state: ["open": true, "label": "A", "motion": .null]))
        let registry = registry(recorder)
        let host = ScreenHosting.Host(NavigationStack {
            JSONRenderView(session: session)
                .jsonRenderRegistry(registry)
                .environment(\.jsonRenderRootTransactionProbe) { log.animated.append($0) }
        })
        defer { host.close() }
        log.animated = []
        session.store.update([("/motion", "scale"), ("/label", "B")])
        host.layout()
        #expect(!log.animated.contains(true))

        log.animated = []
        session.store.set(false, at: "/open")
        host.layout()
        #expect(log.animated.contains(true))
    }

    @Test func itemDrivenTransitionsAnimateInsertedRows() throws {
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec([
            "root": ["type": "ProbeStack", "repeat": ["statePath": "/items", "key": "id"], "children": ["row"]],
            "row": ["type": "Probe", "props": ["value": ["$item": "title"], "transition": ["$item": "motion"]]],
        ], state: ["items": [["id": "a", "title": "A", "motion": "scale"]]]))
        let host = host(session, recorder)
        defer { host.close() }

        recorder.reset()
        session.store.update([("/items/-", ["id": "b", "title": "B", "motion": "scale"])])
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(recorder.animated, "the new row's item has a transition")

        recorder.reset()
        session.store.update([("/items/-", ["id": "c", "title": "C", "motion": .null])])
        host.layout()
        #expect(recorder.appeared.count == 1)
        #expect(!recorder.animated, "the new row's item has none")
    }

    @Test func noneBeatsAHostAnimationUnderReduceMotion() throws {
        let recorder = Recorder()
        let session = FormSession(spec: spec(parentProps: ["animation": "none"]))
        let host = host(session, recorder, reduceMotion: true)
        defer { host.close() }
        recorder.reset()
        withAnimation(.linear) { session.store.set(5, at: "/count") }
        host.layout()
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    private func fieldSpec(parentProps: [String: JSONValue] = [:], validateOn: String) -> Spec {
        screenSpec([
            "root": ["type": "VStack", "props": .object(parentProps), "children": ["field"]],
            "field": ["type": "ProbeField", "props": [
                "value": ["$bindState": "/email"], "validateOn": .string(validateOn),
                "checks": [["type": "required", "message": "Required"]],
            ]],
        ], state: ["email": "a"])
    }

    @Test func validationMessagesDontAnimateWhileTyping() throws {
        let recorder = Recorder()
        let session = FormSession(spec: fieldSpec(validateOn: "change"))
        let host = host(session, recorder)
        defer { host.close() }
        recorder.reset()
        try #require(recorder.context).textBinding("value").wrappedValue = ""
        host.layout()
        #expect(try #require(recorder.context).errors == ["Required"])
        #expect(!recorder.entries.isEmpty)
        #expect(!recorder.animated)
    }

    @Test func validationMessagesFadeInOnBlurUnlessTurnedOff() throws {
        for (props, reduceMotion, animates) in [
            ([String: JSONValue](), false, true), (["animation": "none"], false, false), ([:], true, false),
        ] {
            let recorder = Recorder()
            let session = FormSession(spec: fieldSpec(parentProps: props, validateOn: "blur"))
            let host = host(session, recorder, reduceMotion: reduceMotion)
            try #require(recorder.context).textBinding("value").wrappedValue = ""
            host.layout()
            recorder.reset()
            try #require(recorder.context).didFinishEditing()
            host.layout()
            #expect(try #require(recorder.context).errors == ["Required"])
            #expect(recorder.animated == animates, "props \(props), reduce motion \(reduceMotion)")
            host.close()
        }
    }

    @Test func theTransitionIndexOnlyLooksAtPlannedChildren() throws {
        // 5,000 unreachable elements with transitions, streamed over several patches.
        var elements: [String: JSONValue] = [
            "root": ["type": "VStack", "children": ["a", "b"]],
            "a": ["type": "Probe", "props": ["value": "A"]],
            "b": ["type": "Probe", "props": ["value": "B", "transition": "opacity"]],
        ]
        for index in 0..<5_000 {
            elements["orphan-\(index)"] = ["type": "VStack", "props": ["transition": "scale"], "children": ["a"]]
        }
        let recorder = Recorder()
        let session = FormSession(spec: screenSpec(elements, state: ["n": 0]))
        let host = host(session, recorder)
        defer { host.close() }
        let builds = session.planBuilds
        let afterMount = session.transitionIndexChecks
        #expect(afterMount <= 2 * max(builds, 1), "only the root's two planned children")
        #expect(session.transitionParents == [InstancePath(keys: ["root"])])

        for patch in 1...5 {
            session.spec = screenSpec(elements, state: ["n": .number(Double(patch))])
        }
        host.layout()
        let rebuilds = session.planBuilds - builds
        #expect(session.transitionIndexChecks - afterMount <= 2 * rebuilds)
    }
}
