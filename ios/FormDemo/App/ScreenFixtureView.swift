import JSONRenderSwiftUI
import SwiftUI

/// For UI tests only: a screen spec passed in the `JSONRENDER_SCREEN_FIXTURE` launch environment
/// variable (a JSON document), rendered on its own with the screen components, so a test can drive
/// navigation (sheets, tabs, links, a sidebar) with real input.
struct ScreenFixtureView: View {
    @State private var session: FormSession

    /// The fixture of this launch, if any.
    static var current: Spec? {
        ProcessInfo.processInfo.environment["JSONRENDER_SCREEN_FIXTURE"].flatMap { try? Spec(jsonString: $0) }
    }

    init(spec: Spec) {
        _session = State(initialValue: FormSession(spec: spec))
    }

    var body: some View {
        let view = JSONRenderView(session: session).jsonRenderRegistry(.screen)
        // A spec with its own navigation is not wrapped in another.
        if ["NavigationStack", "TabView", "NavigationSplitView"].contains(session.spec?.rootElement?.type ?? "") {
            view
        } else {
            NavigationStack { view }
        }
    }
}
