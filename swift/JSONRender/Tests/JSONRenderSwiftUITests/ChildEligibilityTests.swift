import Foundation
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI

/// Children are planned (counted, validated, watched) only under components that render them,
/// by the same rule the renderer uses.
@Suite("Child eligibility")
@MainActor
struct ChildEligibilityTests {
    /// A `Text` (which never renders children) listing a required, watching field.
    private let textWithField = screenSpec([
        "root": ["type": "Text", "props": ["content": "Hello"], "children": ["field"]],
        "field": HostileSpecs.requiredField(watching: "field"),
    ])

    @Test(arguments: ["none", "swiftui", "swiftui-screen"])
    func childrenOfAChildlessComponentAreNotPlanned(_ rendered: String) async {
        let session = FormSession(spec: textWithField)
        switch rendered {
        case "swiftui": ScreenHosting.mount(session, registry: .standard)
        case "swiftui-screen": ScreenHosting.mount(session, registry: .screen)
        default: break
        }
        var pings: [String] = []
        session.actions.register("ping") { params, _ in pings.append(params["from"]?.stringValue ?? "") }
        #expect(session.renderPlan.elementCount == 1)
        #expect(session.visibleFields.isEmpty)
        #expect(session.validateAll(), "a field the renderer never shows does not block submit")
        session.store.set(true, at: "/trigger")
        for _ in 0..<50 { await Task.yield() }
        #expect(pings.isEmpty, "a field the renderer never shows does not watch")
    }

    /// A host component listing a required field.
    private let panelWithField = screenSpec([
        "root": ["type": "Panel", "children": ["field"]],
        "field": HostileSpecs.requiredField(),
    ])

    @Test func hostComponentsRenderChildrenUnlessRegisteredOtherwise() {
        let container = ComponentRegistry.screen.registering("Panel") { context in
            VStack { context.children }
        }
        #expect(container.rendersChildren(of: "Panel"))
        let session = FormSession(spec: panelWithField)
        ScreenHosting.mount(session, registry: container)
        #expect(session.visibleFields.map(\.key) == ["field"])
        #expect(!session.validateAll())

        var childrenSeen: [Bool] = []
        let leaf = ComponentRegistry.screen.registering("Panel", acceptsChildren: false) { context in
            let _ = childrenSeen.append(context.children.isEmpty)
            Text("Panel")
        }
        #expect(!leaf.rendersChildren(of: "Panel"))
        let leafSession = FormSession(spec: panelWithField)
        ScreenHosting.mount(leafSession, registry: leaf)
        #expect(leafSession.renderPlan.elementCount == 1)
        #expect(leafSession.visibleFields.isEmpty)
        #expect(leafSession.validateAll())
        #expect(childrenSeen.allSatisfy { $0 } && !childrenSeen.isEmpty, "its context has no children")
    }

    /// The session follows the registry the view renders with: a type the registry doesn't know
    /// renders a placeholder, so its children are not planned; registering it plans them.
    @Test func thePlanFollowsTheRenderedRegistry() async {
        let session = FormSession(spec: panelWithField)
        #expect(session.visibleFields.map(\.key) == ["field"], "before rendering, unknown types may have children")
        ScreenHosting.mount(session, registry: .screen)
        #expect(session.visibleFields.isEmpty, "Panel is not registered: it renders a placeholder")
        #expect(session.validateAll())

        session.validation.field("/name").record(ValidationResult(valid: false, errors: ["Required"]))
        ScreenHosting.mount(session, registry: .screen.registering("Panel") { context in VStack { context.children } })
        #expect(session.visibleFields.map(\.key) == ["field"])
        for _ in 0..<20 { await Task.yield() }
        #expect(session.validation.field("/name").errors == ["Required"], "a planned, validated field keeps its result")

        ScreenHosting.mount(session, registry: .standard)
        for _ in 0..<20 { await Task.yield() }
        #expect(session.validation.field("/name").errors.isEmpty, "the policy change reconciled validation")
    }

    @Test func registriesDeclareChildrenFromTheirContracts() {
        for registry in [ComponentRegistry.standard, .screen] {
            for type in registry.types {
                #expect(registry.rendersChildren(of: type) == registry.contracts[type]?.acceptsChildren, "\(type)")
            }
            #expect(!registry.rendersChildren(of: "Unregistered"))
        }
    }

    private var container: ComponentRegistry {
        .screen.registering("Panel") { context in VStack { context.children } }
    }

    private var leaf: ComponentRegistry {
        .screen.registering("Panel", acceptsChildren: false) { _ in Text("Panel") }
    }

    /// Each registry a view commits is reconciled with its own plan, synchronously: a value the
    /// intermediate plan excluded is gone even when the policy changes back before any task runs.
    @Test func everyCommittedPolicyIsReconciledWithItsPlan() async {
        let session = FormSession(spec: panelWithField)
        ScreenHosting.mount(session, registry: container)
        session.localValues.set("typed", for: "value", at: ["root", "field"])
        #expect(!session.validateAll())
        #expect(session.validation.field("/name").errors == ["Required"])

        ScreenHosting.mount(session, registry: leaf)
        #expect(session.validation.field("/name").errors.isEmpty, "reconciled when committed, not later")
        ScreenHosting.mount(session, registry: container)
        for _ in 0..<20 { await Task.yield() }
        #expect(session.localValues.value("value", at: ["root", "field"]) == nil,
                "the leaf registry's plan excluded the field, so its value was evicted")
        #expect(session.visibleFields.map(\.key) == ["field"])
    }

    /// Two views on one session: what either renders is planned (validated, watched, kept);
    /// once a view is gone, only what the remaining views render is.
    @Test func everyLiveViewContributesItsRegistry() async {
        let session = FormSession(spec: panelWithField)
        let leafHost = ScreenHosting.host(session, registry: leaf)
        defer { leafHost.close() }
        var containerHost: ScreenHosting.Host? = ScreenHosting.host(session, registry: container)
        leafHost.layout()
        #expect(session.visibleFields.map(\.key) == ["field"], "the container view renders the field")
        #expect(!session.validateAll())

        leafHost.layout()
        #expect(session.visibleFields.map(\.key) == ["field"], "rendering the leaf view again changes nothing")

        containerHost?.close()
        containerHost = nil
        leafHost.layout()
        #expect(await eventually { session.visibleFields.isEmpty }, "only the leaf view is left")
        #expect(session.validation.field("/name").errors.isEmpty)
    }

    /// A view commits its registry even while it renders nothing (no spec yet), so a spec that
    /// streams in later is planned with that registry from its first patch.
    @Test func aViewWithNothingToRenderStillCommitsItsRegistry() {
        let session = FormSession()
        let host = ScreenHosting.host(session, registry: leaf)
        defer { host.close() }
        session.spec = panelWithField
        #expect(session.visibleFields.isEmpty, "the leaf registry's Panel renders no children")
        #expect(session.validateAll())
    }

    // MARK: Membership

    /// `root → X → Y → field`. Registry `a` renders Y's children but not X's; `b` renders X's but
    /// not Y's. Neither view can show the field, so neither does the session.
    @Test func aFieldIsPlannedOnlyWhereOneViewsRegistryReachesItsWholePath() async {
        let spec = screenSpec([
            "root": ["type": "VStack", "children": ["x"]],
            "x": ["type": "X", "children": ["y"]],
            "y": ["type": "Y", "children": ["field"]],
            "field": HostileSpecs.requiredField(watching: "field"),
        ])
        let a = ComponentRegistry.screen.registering("X", acceptsChildren: false) { _ in Text("X") }
            .registering("Y") { context in VStack { context.children } }
        let b = ComponentRegistry.screen.registering("X") { context in VStack { context.children } }
            .registering("Y", acceptsChildren: false) { _ in Text("Y") }
        let session = FormSession(spec: spec)
        var pings: [String] = []
        session.actions.register("ping") { params, _ in pings.append(params["from"]?.stringValue ?? "") }
        let viewA = PolicyRegistrationID.next(), viewB = PolicyRegistrationID.next()
        session.commit(a.childPolicy, for: viewA)
        session.commit(b.childPolicy, for: viewB)
        #expect(session.renderPlan.instancesByKey["y"]?.count == 1, "b reaches y")
        #expect(session.renderPlan.instancesByKey["field"] == nil, "no single registry reaches the field")
        #expect(session.visibleFields.isEmpty)
        #expect(session.validateAll(), "a field no view can show does not block submit")
        session.store.set(true, at: "/trigger")
        for _ in 0..<50 { await Task.yield() }
        #expect(pings.isEmpty, "nor does it watch")

        // Rendered with both registries, no view draws it either.
        let hostA = ScreenHosting.host(session, registry: a)
        defer { hostA.close() }
        let hostB = ScreenHosting.host(session, registry: b)
        defer { hostB.close() }
        #expect(session.visibleFields.isEmpty)
        #expect(session.validateAll())
    }

    /// Commit and withdrawal change membership before they return: what only a withdrawn view
    /// reached stops being validated and its values are evicted, synchronously; the last view
    /// leaving keeps the membership.
    @Test func membershipChangesWhenAViewCommitsOrWithdraws() {
        let session = FormSession(spec: panelWithField)
        let containerView = PolicyRegistrationID.next(), leafView = PolicyRegistrationID.next()
        session.commit(leaf.childPolicy, for: leafView)
        #expect(session.visibleFields.isEmpty)
        session.commit(container.childPolicy, for: containerView)
        #expect(session.visibleFields.map(\.key) == ["field"], "a commit adds what the view reaches at once")
        session.localValues.set("typed", for: "value", at: ["root", "field"])
        #expect(!session.validateAll())

        session.withdrawPolicy(for: containerView)
        #expect(session.visibleFields.isEmpty, "a withdrawal removes what only that view reached at once")
        #expect(session.validateAll())
        #expect(session.validation.field("/name").errors.isEmpty)
        #expect(session.localValues.value("value", at: ["root", "field"]) == nil, "and evicts its values")

        session.commit(container.childPolicy, for: containerView)
        session.localValues.set("kept", for: "value", at: ["root", "field"])
        session.withdrawPolicy(for: leafView)
        session.withdrawPolicy(for: containerView)
        #expect(session.visibleFields.map(\.key) == ["field"], "the last view leaving keeps the membership")
        #expect(session.localValues.value("value", at: ["root", "field"]) == "kept")
    }

    /// A registration released before a newer one commits: its queued withdrawal never withdraws
    /// the newer one's policy, whatever address it got.
    @Test func aLateWithdrawalNeverWithdrawsANewerRegistration() async {
        let session = FormSession(spec: screenSpec(["root": ["type": "VStack"]]))
        let policy = ComponentRegistry.screen.childPolicy
        for _ in 0..<50 {
            var released: ChildPolicyRegistration? = ChildPolicyRegistration()
            released?.commit(policy, to: session)
            released = nil
            let newer = ChildPolicyRegistration()
            newer.commit(policy, to: session)
            for _ in 0..<30 { await Task.yield() }
            #expect(session.committedPolicies.count == 1, "the newer registration's policy is still committed")
            newer.withdraw()
        }
    }
}
