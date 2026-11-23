import Foundation

/// Launch arguments for deterministic demos and screenshots:
///
/// - `-mode form|document|screen`: initial mode (default `form`)
/// - `-example <id>`: load an offline form (`registration`, `event-rsvp`, …)
/// - `-pdf-example <id>`: load an offline document (`invoice`, `report`, `resume`, `letter`, `statement`)
/// - `-screen-example <id>`: load an offline screen (`dashboard`, `feed`, `tabbed-app`, … — the
///   `fixtures/screens` file names). A screen with its own navigation opens full screen.
/// - `-replay [id]`: play a recorded stream of the initial mode (default: its first;
///   documents also have `application-form`; screens have `dashboard`, `tabbed-app`,
///   `master-detail`, `drilldown`, `settings-flow`, `feed` and `todos`)
/// - `-tab ui|json|jsonl|log`: initial tab of the initial mode (`log`: screens only)
/// - `-inline`: screens only: don't open a screen with its own navigation full screen; the
///   workspace shows its "Run" card instead (screenshots)
/// - `-validate`: run form validation right after loading (shows the inline errors)
/// - `-submit`: open the submission sheet with the current form state (skips the submit
///   action and its validation; the sheet says so)
/// - `-submit-pdf`: like `-submit`, showing the "Export as PDF" summary
/// - `-submit-fillable`: like `-submit`, showing the fillable PDF export
/// - `-settings`: open Settings
/// - `-read-values`: open "Read filled values" once the document has rendered
/// - `-demo-fill`: type sample values into the document's text fields first (screenshots)
/// - `-demo <id>`: run the scripted walkthrough `<id>.demo.json` (Debug builds; screen recordings)
///
/// UI tests also use two environment variables: `JSONRENDER_REPLAY_JSONL`, a stream replayed in
/// the initial mode at launch (instead of `-replay`'s recorded one), and `JSONRENDER_REPLAY_FAILURE`,
/// an error message that replay then ends with, as a cut-off model response does.
struct LaunchOptions: Equatable {
    var mode: GenerationKind = .form
    var example: String?
    var pdfExample: String?
    var screenExample: String?
    /// Screens: keep a self-navigating screen in the workspace instead of running it full screen.
    var inline = false
    /// `nil`: no replay; `""`: the mode's default stream.
    var replay: String?
    var tab: ViewMode?
    var validate = false
    var submit = false
    var submitPDF = false
    var submitFillable = false
    var settings = false
    var readValues = false
    var demoFill = false
    var demo: String?
    /// UI tests: a stream to replay at launch (`JSONRENDER_REPLAY_JSONL`) and the error it ends
    /// with (`JSONRENDER_REPLAY_FAILURE`).
    var replayJSONL: String?
    var replayFailure: String?

    static var current: LaunchOptions {
        LaunchOptions(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)
    }

    init(arguments: [String], environment: [String: String] = [:]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        mode = value(after: "-mode").flatMap(GenerationKind.init(rawValue:)) ?? .form
        example = value(after: "-example")
        pdfExample = value(after: "-pdf-example")
        screenExample = value(after: "-screen-example")
        inline = arguments.contains("-inline")
        tab = value(after: "-tab").flatMap(ViewMode.init(rawValue:))
        if arguments.contains("-replay") {
            replay = value(after: "-replay").flatMap { $0.hasPrefix("-") ? nil : $0 } ?? ""
        }
        validate = arguments.contains("-validate")
        submitPDF = arguments.contains("-submit-pdf")
        submitFillable = arguments.contains("-submit-fillable")
        submit = arguments.contains("-submit") || submitPDF || submitFillable
        settings = arguments.contains("-settings")
        readValues = arguments.contains("-read-values")
        demoFill = arguments.contains("-demo-fill")
        demo = value(after: "-demo")
        replayJSONL = environment["JSONRENDER_REPLAY_JSONL"]
        replayFailure = environment["JSONRENDER_REPLAY_FAILURE"]
    }
}
