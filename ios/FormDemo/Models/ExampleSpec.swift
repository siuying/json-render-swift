import Foundation
import JSONRenderSwiftUI

/// An offline example: a spec bundled from `fixtures/specs` (forms), `fixtures/pdf` (documents) or
/// `fixtures/screens` (screens).
struct ExampleSpec: Identifiable, Hashable, Sendable {
    /// Resource name without extension (`<id>.json`).
    let id: String
    let title: String
    let systemImage: String

    static let forms: [ExampleSpec] = [
        ExampleSpec(id: "chart-data-options", title: "Chart data options", systemImage: "chart.bar"),
        ExampleSpec(id: "chart-interactions", title: "Tap a chart", systemImage: "hand.tap"),
        ExampleSpec(id: "chart-composition", title: "Composition and trends", systemImage: "chart.pie"),
        ExampleSpec(id: "chart-live", title: "Live chart updates", systemImage: "chart.bar"),
        ExampleSpec(id: "registration", title: "Registration", systemImage: "person.crop.circle.badge.plus"),
        ExampleSpec(id: "event-rsvp", title: "Event RSVP", systemImage: "party.popper"),
        ExampleSpec(id: "feedback-survey", title: "Feedback Survey", systemImage: "star.bubble"),
        ExampleSpec(id: "shipping-address", title: "Shipping Address", systemImage: "shippingbox"),
        ExampleSpec(id: "sales-review", title: "Sales Review (charts)", systemImage: "chart.bar.xaxis"),
    ]

    static let documents: [ExampleSpec] = [
        ExampleSpec(id: "invoice", title: "Invoice", systemImage: "doc.text"),
        ExampleSpec(id: "report", title: "Quarterly Report", systemImage: "chart.bar.doc.horizontal"),
        ExampleSpec(id: "resume", title: "Resume", systemImage: "person.text.rectangle"),
        ExampleSpec(id: "letter", title: "Business Letter", systemImage: "envelope"),
        ExampleSpec(id: "statement", title: "Bank Statement", systemImage: "banknote"),
        ExampleSpec(id: "sales-report", title: "Sales Report (charts)", systemImage: "chart.line.uptrend.xyaxis"),
        ExampleSpec(id: "application-form", title: "Rental Application (fillable)", systemImage: "pencil.and.list.clipboard"),
    ]

    /// The screen fixtures. The last six bring their own navigation (tabs, a split view, stacks)
    /// and run full screen.
    static let screens: [ExampleSpec] = [
        ExampleSpec(id: "dashboard", title: "Dashboard", systemImage: "gauge.with.dots.needle.33percent"),
        ExampleSpec(id: "profile", title: "Profile", systemImage: "person.crop.circle"),
        ExampleSpec(id: "onboarding", title: "Onboarding", systemImage: "hand.wave"),
        ExampleSpec(id: "settings", title: "Settings", systemImage: "gearshape"),
        ExampleSpec(id: "feed", title: "Feed (load more)", systemImage: "text.bubble"),
        ExampleSpec(id: "gallery", title: "Gallery", systemImage: "square.grid.2x2"),
        ExampleSpec(id: "todos", title: "To-dos", systemImage: "checklist"),
        ExampleSpec(id: "inbox", title: "Inbox (refresh, load more)", systemImage: "tray"),
        ExampleSpec(id: "contacts", title: "Contacts", systemImage: "person.2"),
        ExampleSpec(id: "delivery", title: "Delivery (animation)", systemImage: "shippingbox"),
        ExampleSpec(id: "help", title: "Help centre (appear, links)", systemImage: "questionmark.circle"),
        ExampleSpec(id: "tabbed-app", title: "Tabbed app", systemImage: "square.split.bottomrightquarter"),
        ExampleSpec(id: "master-detail", title: "Master-detail", systemImage: "sidebar.left"),
        ExampleSpec(id: "drilldown", title: "Drill-down", systemImage: "list.bullet.indent"),
        ExampleSpec(id: "settings-flow", title: "Settings flow", systemImage: "chevron.forward.square"),
        ExampleSpec(id: "mailbox", title: "Mailbox (swipe, context menu)", systemImage: "envelope"),
        ExampleSpec(id: "store", title: "Stores (filter, share, web view, map)", systemImage: "storefront"),
    ]

    static func named(_ id: String, kind: GenerationKind) -> ExampleSpec? {
        kind.examples.first { $0.id == id }
    }

    func load(from bundle: Bundle = .main) throws -> Spec {
        try Spec(jsonData: Self.data(named: id, extension: "json", in: bundle))
    }

    /// The kind's default recorded stream.
    static func replayStream(for kind: GenerationKind, from bundle: Bundle = .main) throws -> String {
        try replayStream(named: kind.replays[0].id, from: bundle)
    }

    /// A recorded stream (`<id>.jsonl`).
    static func replayStream(named id: String, from bundle: Bundle = .main) throws -> String {
        String(decoding: try data(named: id, extension: "jsonl", in: bundle), as: UTF8.self)
    }

    private static func data(named name: String, extension ext: String, in bundle: Bundle) throws -> Data {
        guard let url = bundle.url(forResource: name, withExtension: ext) else {
            throw ExampleError.missingResource("\(name).\(ext)")
        }
        return try Data(contentsOf: url)
    }
}

enum ExampleError: Error, LocalizedError {
    case missingResource(String)

    var errorDescription: String? {
        switch self {
        case .missingResource(let name): "\(name) is missing from the app bundle."
        }
    }
}
