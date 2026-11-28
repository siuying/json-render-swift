import JSONRenderSwiftUI
import SwiftUI

/// A generated screen: the spec rendered with the screen components, the app's host actions
/// (registered on the session by ``ScreenHost``) and its URL policy.
struct ScreenContent: View {
    let session: FormSession
    let host: ScreenHost

    var body: some View {
        JSONRenderView(session: session)
            .jsonRenderRegistry(.screen)
            .jsonRenderURLPolicy(host.urlPolicy)
            .scrollDismissesKeyboard(.interactively)
    }
}

/// Shown in the workspace's UI tab for a screen that brings its own navigation (a stack, tabs or
/// a split view) while it isn't running full screen, and for any screen while the runner shows it.
struct ScreenLauncher: View {
    let title: String
    let rootType: String
    let onRun: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if ScreenHost.selfNavigatingRoots.contains(rootType) {
                Text("This screen brings its own \(rootType), so it runs full screen, outside the demo's tab bar and navigation bar. Close it to get back here.")
            } else {
                Text("This screen is running full screen. Close it to see it here.")
            }
        } actions: {
            Button("Run full screen", systemImage: "play.fill", action: onRun)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("screen-run")
        }
    }

    private var symbol: String {
        switch rootType {
        case "TabView": "square.split.bottomrightquarter"
        case "NavigationSplitView": "sidebar.left"
        default: "square.stack.3d.up"
        }
    }
}

/// A self-navigating screen running full screen, like an app of its own. A slim bar above it
/// keeps the demo's controls reachable: close, the stream's progress (and Stop), the action log,
/// and the run's error or validation issues. While the root isn't app structure (mid-stream, or
/// after an edit) the runner stays open and shows it in a navigation stack, as the canvas would.
struct ScreenRunner: View {
    let title: String
    @Environment(GenerationController.self) private var controller
    @State private var isShowingLog = false

    var body: some View {
        if let host = controller.screen {
            // Stacked, not a safe-area inset: a navigation bar inside the screen ignores insets
            // added outside it and would sit under the bar.
            VStack(spacing: 0) {
                bar(host)
                content(host)
            }
                .sheet(isPresented: $isShowingLog) {
                    NavigationStack {
                        ActionLogView(host: host)
                            .navigationTitle("Action log")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { isShowingLog = false }
                                }
                            }
                    }
                    .presentationDetents([.medium, .large])
                }
        }
    }

    @ViewBuilder
    private func content(_ host: ScreenHost) -> some View {
        if !controller.hasSpec {
            ProgressView(controller.isStreaming ? "Waiting for the first patch…" : "No screen")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if ScreenHost.bringsNavigation(controller.spec) {
            ScreenContent(session: controller.session, host: host)
        } else {
            NavigationStack {
                ScreenContent(session: controller.session, host: host)
            }
        }
    }

    private func bar(_ host: ScreenHost) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button("Close screen", systemImage: "xmark") { host.isRunning = false }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityIdentifier("screen-runner-close")
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(controller.session.isRenderTruncated ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if controller.isStreaming {
                    Button("Stop", systemImage: "stop.fill", action: controller.stop)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .tint(.red)
                }
                Button {
                    isShowingLog = true
                } label: {
                    Label("\(host.log.count)", systemImage: "list.bullet.rectangle")
                        .monospacedDigit()
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Action log")
                .accessibilityValue("\(host.log.count) actions")
                .accessibilityIdentifier("screen-runner-log")
            }
            if let toast = controller.toast {
                Label(toast.message, systemImage: toast.systemImage)
                    .font(.footnote.weight(.medium))
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            // The run's error and validation issues, here rather than behind the cover.
            if let message = controller.errorMessage {
                MessageBanner(
                    style: .error,
                    title: "Something went wrong",
                    message: message,
                    onDismiss: { controller.errorMessage = nil }
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("screen-runner-error")
            } else if !controller.issues.isEmpty || controller.didAutoFix {
                IssuesBanner(
                    issues: controller.issues,
                    didAutoFix: controller.didAutoFix,
                    onDismiss: controller.dismissValidation
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("screen-runner-issues")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar, ignoresSafeAreaEdges: .top)
        .overlay(alignment: .bottom) { Divider() }
        .animation(.snappy, value: controller.toast)
        .animation(.snappy, value: controller.errorMessage)
        .animation(.snappy, value: controller.issues)
    }

    private var status: String {
        switch controller.activity {
        case .replaying: return "Replaying · \(controller.patchCount) patches"
        case .generating: return "Generating · \(controller.patchCount) patches"
        case .idle:
            if controller.session.isRenderTruncated { return "Partly rendered: the spec exceeds the render limits" }
            let root = controller.spec?.rootElement?.type ?? "Screen"
            if controller.hasSpec, !ScreenHost.bringsNavigation(controller.spec) {
                return "\(root) · not app structure, shown in a stack"
            }
            return "\(root) · running full screen"
        }
    }
}

/// The host actions the current screen ran, newest first.
struct ActionLogView: View {
    let host: ScreenHost

    var body: some View {
        if host.log.isEmpty {
            ContentUnavailableView(
                "No actions yet",
                systemImage: "list.bullet.rectangle",
                description: Text("Host actions the screen runs (submit, loadMore, refresh, openURL, log, signOut…) appear here. Navigation and state actions run inside the screen.")
            )
        } else {
            List {
                Section {
                    ForEach(host.log.reversed()) { entry in
                        row(entry)
                    }
                } header: {
                    HStack {
                        Text(host.log.count == 1 ? "1 action" : "\(host.log.count) actions")
                        Spacer()
                        Button("Clear", action: host.clearLog)
                            .font(.footnote.weight(.semibold))
                            .textCase(nil)
                    }
                }
            }
        }
    }

    private func row(_ entry: ActionLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: entry.systemImage)
                .foregroundStyle(.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.action)
                        .font(.body.monospaced().weight(.semibold))
                    Spacer()
                    Text(entry.date, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let note = entry.note {
                    Text(note)
                        .font(.footnote)
                }
                if !entry.params.isEmpty {
                    Text(entry.params)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
