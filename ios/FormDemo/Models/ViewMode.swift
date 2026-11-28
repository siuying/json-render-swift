/// The main screen's tabs. ``GenerationKind/viewModes`` lists the ones a workspace offers
/// (`log` is the Screens mode's action log).
enum ViewMode: String, CaseIterable, Identifiable {
    case ui, json, jsonl, log

    var id: Self { self }

    var title: String {
        switch self {
        case .ui: "UI"
        case .json: "JSON"
        case .jsonl: "JSONL"
        case .log: "Log"
        }
    }
}
