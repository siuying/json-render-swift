import JSONRenderSwiftUI

/// What a workspace generates: a SwiftUI form, a PDF document or a SwiftUI screen. Each kind has
/// its own catalog, prompt rules, examples and copy; the streaming pipeline is shared.
enum GenerationKind: String, CaseIterable, Identifiable, Sendable {
    case form, document, screen

    var id: Self { self }

    var title: String {
        switch self {
        case .form: "Form"
        case .document: "Document"
        case .screen: "Screens"
        }
    }

    var systemImage: String {
        switch self {
        case .form: "list.bullet.rectangle"
        case .document: "doc.richtext"
        case .screen: "iphone"
        }
    }

    /// The bridge catalog for prompts and validation.
    var catalog: JSONRenderBridge.Catalog {
        switch self {
        case .form: .swiftui
        case .document: .pdf
        case .screen: .screen
        }
    }

    /// Custom actions the app handles, announced to the model in the system prompt.
    var hostActions: Set<String> {
        switch self {
        case .form: ["log"]
        case .document: []
        case .screen: ScreenHost.hostActions
        }
    }

    var customRules: [String] {
        switch self {
        case .form:
            [#"The app also handles a custom action "log" with params { "message": string, "data"?: any }; it records an analytics event and shows a confirmation toast. Use it only for secondary buttons such as "Save draft", e.g. { "action": "log", "params": { "message": "Draft saved", "data": { "$state": "/form" } } }."#]
        case .document:
            []
        case .screen:
            ScreenHost.promptRules
        }
    }

    /// Whether the spec renders through a ``FormSession`` (forms and screens) rather than as a
    /// bare spec (documents). Session kinds keep live state, which follow-up prompts send along.
    var usesSession: Bool { self != .document }

    /// The tabs a workspace of this kind offers.
    var viewModes: [ViewMode] {
        switch self {
        case .form, .document: [.ui, .json, .jsonl]
        case .screen: [.ui, .json, .jsonl, .log]
        }
    }

    var examples: [ExampleSpec] {
        switch self {
        case .form: ExampleSpec.forms
        case .document: ExampleSpec.documents
        case .screen: ExampleSpec.screens
        }
    }

    /// Recorded JSONL streams for "Replay stream" (`<id>.jsonl`); the first is the default.
    var replays: [ExampleSpec] {
        switch self {
        case .form:
            [ExampleSpec(id: "registration", title: "Replay registration", systemImage: "play.circle")]
        case .document:
            [
                ExampleSpec(id: "statement", title: "Replay bank statement", systemImage: "play.circle"),
                ExampleSpec(id: "application-form", title: "Replay fillable application", systemImage: "play.circle"),
            ]
        case .screen:
            [
                ExampleSpec(id: "dashboard", title: "Replay dashboard", systemImage: "play.circle"),
                ExampleSpec(id: "tabbed-app", title: "Replay tabbed app", systemImage: "play.circle"),
                ExampleSpec(id: "master-detail", title: "Replay master-detail", systemImage: "play.circle"),
                ExampleSpec(id: "drilldown", title: "Replay drill-down", systemImage: "play.circle"),
                ExampleSpec(id: "settings-flow", title: "Replay settings flow", systemImage: "play.circle"),
                ExampleSpec(id: "feed", title: "Replay feed", systemImage: "play.circle"),
                ExampleSpec(id: "todos", title: "Replay to-dos", systemImage: "play.circle"),
            ]
        }
    }

    var suggestions: [String] {
        switch self {
        case .form:
            [
                "Sign-up form with password confirmation", "Event RSVP", "Customer feedback survey",
                "Shipping address", "Job application", "Restaurant reservation",
            ]
        case .document:
            [
                "Invoice for a web design project", "Fillable rental application form",
                "One-page resume for an iOS engineer",
                "Quarterly sales report", "Cover letter", "Meeting minutes", "Rental agreement summary",
            ]
        case .screen:
            [
                "Fitness dashboard with weekly stats", "Recipe app with tabs", "Photo gallery grid",
                "Team chat inbox", "Podcast player", "Travel itinerary with a detail screen",
            ]
        }
    }

    var emptyTitle: String {
        switch self {
        case .form: "Describe a form"
        case .document: "Describe a document"
        case .screen: "Describe a screen"
        }
    }

    var emptyMessage: String {
        switch self {
        case .form:
            "The model streams a json-render spec and the form builds itself from native SwiftUI controls as it arrives."
        case .document:
            "The model streams a json-render spec and a native PDF renders from it while it arrives. Share it when it's done."
        case .screen:
            "The model streams a json-render spec and a native SwiftUI screen builds from it: lists, grids, cards, and whole apps with tabs, stacks and sheets."
        }
    }

    var emptySymbol: String {
        switch self {
        case .form: "wand.and.sparkles"
        case .document: "doc.text.magnifyingglass"
        case .screen: "rectangle.stack.badge.play"
        }
    }

    var newPrompt: String {
        switch self {
        case .form: "Describe a form…"
        case .document: "Describe a document…"
        case .screen: "Describe a screen or an app…"
        }
    }

    var editPrompt: String { "Ask for a change…" }

    /// Lowercase noun for messages ("form", "document", "screen").
    var noun: String { rawValue }
}
