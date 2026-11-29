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
}
