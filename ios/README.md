# FormDemo

An iOS 26 SwiftUI app with three modes, switched with the tab bar:

- **Form** asks an AI model (OpenAI or Claude, chosen in Settings) for a form. It streams the model's JSONL patches through the
  `JSONRenderSwiftUI` stream compiler and renders the form live with native controls.
- **Document** does the same with the PDF catalog and shows a live PDF preview (`JSONRenderPDF`),
  which you can share as a file.
- **Screens** does the same with the `swiftui-screen` catalog: lists, grids, cards and charts, and
  whole apps with tabs, navigation stacks, a sidebar and sheets. A screen that brings its own
  navigation runs full screen. Its host actions (`submit`, `loadMore`, `refresh`, `openURL`, …) are
  recorded in an action log.

In every mode, follow-up prompts edit the current spec. Offline examples and recorded streams work
without an API key.

<p>
  <img src="../docs/screenshots/02-registration.png" width="190" alt="Form mode: the registration form">
  <img src="../docs/screenshots/document-invoice.png" width="190" alt="Document mode: the invoice as a PDF page">
  <img src="../docs/screenshots/screens-mode-dashboard.png" width="190" alt="Screens mode: the dashboard screen in the workspace">
  <img src="../docs/screenshots/screens-mode-app.png" width="190" alt="Screens mode: the tabbed app running full screen">
</p>

## Run

Requirements: Xcode 27, XcodeGen (`brew install xcodegen`), an iOS 26+ simulator.

```sh
cd ios
xcodegen generate                      # project.yml -> FormDemo.xcodeproj
open FormDemo.xcodeproj                # run the FormDemo scheme
# or from the command line:
xcodebuild -project FormDemo.xcodeproj -scheme FormDemo \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' build test
```

The project uses the SDK through a local Swift package (`../swift/JSONRender`, products
`JSONRenderSwiftUI` and `JSONRenderPDF`). The offline examples are app resources referenced in place,
not copied:

- `../fixtures/specs`: the nine form specs (five forms, including the `sales-review` charts form, and the
  four `chart-*` chart examples) and `registration.jsonl`.
- `../fixtures/pdf`: seven document specs (including the fillable `application-form` and the `sales-report` charts), plus
  `statement.jsonl` and `application-form.jsonl`. `reference/` is excluded.
- `../fixtures/screens`: the fifteen screen specs and their seven recorded streams (`dashboard`,
  `tabbed-app`, `master-detail`, `drilldown`, `settings-flow`, `feed`, `todos`).

All three folders are copied flat into the app bundle, so their file names must stay unique across
them (a duplicate fails the build).

## Providers, API keys and models

Settings → **Provider** chooses **OpenAI** or **Claude** for every mode. Until you pick one, the app
uses OpenAI, unless only a Claude key is configured. The choice is read when a generation starts,
so switching mid-stream doesn't affect the running request.

| | OpenAI | Claude |
|---|---|---|
| Endpoint | `POST https://api.openai.com/v1/responses` | `POST https://api.anthropic.com/v1/messages` |
| Client | `OpenAIClient` | `AnthropicClient` (raw URLSession + SSE; there is no official Swift SDK) |
| Models | `gpt-6-astra`, `gpt-6.1-sol`, `gpt-6-luna` (default), Custom… | Claude Fable 5 (`claude-fable-5`), Opus 5.5 (`claude-opus-5-5`), Sonnet 5.5 (`claude-sonnet-5-5`, default), Haiku 5.5 (`claude-haiku-5-5`), Custom… |
| Effort | Model default, low/medium/high (unverified for these IDs) → `reasoning.effort` | Model default, low/medium/high/xhigh/max → `output_config.effort` (low or medium recommended) |
| Key | Keychain item `openai-api-key`, else `OPENAI_API_KEY` | Keychain item `anthropic-api-key`, else `ANTHROPIC_API_KEY` |

Model, effort and Custom… model IDs are saved per provider (UserDefaults). *Model default* sends no
effort parameter. A saved effort the provider doesn't offer resets to Model default.

The Claude request is `model`, `max_tokens: 64000` and `stream: true`, plus:

- `system`: one text block holding the bridge's system prompt, with `cache_control: {type: "ephemeral"}`.
- `messages`: a single user message holding the `buildUserPrompt` output.
- Optionally `output_config.effort`.

It never sends `thinking`, `temperature`, `top_p`, `top_k` or an assistant prefill, because the
current models reject them. `claude-opus-5-5` and `claude-sonnet-5-5` also send `fallbacks: "default"`
with `anthropic-beta: server-side-fallback-2026-07-01` (server-side refusal fallback); other models
send neither.

Keys are looked up when each request starts:

1. **Settings → <provider> API key → Save to Keychain**. One Keychain item per provider, on this
   device.
2. Otherwise the provider's environment variable. When you run from Xcode, the shared scheme sets
   `OPENAI_API_KEY` / `ANTHROPIC_API_KEY` to `$(OPENAI_API_KEY)` / `$(ANTHROPIC_API_KEY)`. These are
   build settings read from an untracked file:

   ```sh
   cat > ios/Secrets.xcconfig <<'KEYS'    # git-ignored (ios/.gitignore)
   OPENAI_API_KEY = sk-...
   ANTHROPIC_API_KEY = sk-ant-...
   KEYS
   ```

   `FormDemo.xcconfig` (tracked) defines empty defaults and uses `#include?` to read
   `Secrets.xcconfig`. Keys reach the app only through the scheme's run environment; they aren't
   compiled into the app. Don't paste keys into the scheme itself, because that file is committed.
   For `simctl` launches, use `SIMCTL_CHILD_ANTHROPIC_API_KEY=… xcrun simctl launch …`.

A missing key names the provider and where to set it.

Without a key, the **Examples** menu loads the fixture specs. Its recorded streams
(`registration.jsonl`; `statement.jsonl` and `application-form.jsonl`; the seven screen streams) play
through the real compiler pipeline in small chunks with short delays.

## Using the app

- **Form / Document / Screens tabs**: each mode is a separate workspace with its own controller.
  Switching keeps the other modes' spec, stream, banners and input.
- **Prompt bar** (bottom, Liquid Glass): describe a form or document and send. While a stream runs,
  the button becomes **Stop**, which cancels the request and keeps the partial spec. When a spec is
  already showing, the prompt edits it. The empty state offers suggestion chips for each mode.
- **UI / JSON / JSONL** (and **Log** for screens):
  - **UI** shows the rendered form, the PDF preview or the screen. While a document streams, the preview
    re-renders at most every 0.5 s, so partial documents appear.
  - The PDF preview is **fillable**: tap a field of a fillable document (e.g. "Rental Application
    (fillable)") to type, check or choose.
  - It re-renders only when the spec or the document revision changes, so edits survive the end
    of a stream and switching tabs.
  - Clear, loading an example and starting a new document drop the cached PDF and its edits. A
    render that was superseded never replaces a newer document.
  - **JSON** shows the spec. For forms and screens it also shows the live state, which updates as
    you type, navigate and load pages.
  - **JSONL** shows the raw model output of the latest stream.
  - **Log** (screens) lists the host actions the screen ran, newest first (see below).
- **Toolbar**:
  - Examples menu (offline specs, recorded streams).
  - **Read filled values** (fillable documents, when not streaming) reads the document as it is
    now, including your edits, with `PDFFormReader`. A sheet shows the values as JSON (fully
    qualified field names) and offers **Apply to state**. That writes every value whose field is
    bound to state (`$state`) into the spec's `state` through the render's pointer mapping, then
    re-renders. Filled fields without a binding are listed as not applied.
  - **Share PDF** (documents, when not streaming) shares a PDF file named after the resolved
    `Document.title`. For a fillable document it shares what you see: a snapshot of the previewed
    PDF, including fields you filled in, even ones not bound to state. Other documents are
    rendered from the spec.
  - The ⋯ menu holds Copy JSON, Clear and Settings.
- **Banners** above the prompt bar show errors and spec validation results; dismiss them with ×.
  Errors include a missing key, an HTTP status with the API's message, stream or decode failures, a
  model refusal, a reply with no patches, and a cut-off response. A cut-off response is OpenAI's
  `response.incomplete`, or Claude's `max_tokens` / `model_context_window_exceeded`; the patches
  that arrived are kept, and the run isn't treated as complete. Validation results include warnings and an
  "auto-fixed" notice. For forms and screens, a warning banner also says when the spec exceeds the
  session's render limits (`FormSession.isRenderTruncated`; 16 levels, 10,000 elements by default),
  so part of it isn't rendered.
- **Submit** (forms): the `submit` action runs only when every visible field passes its checks. The
  sheet then shows the submitted data and a **PDF** tab with a summary document, and **Export as PDF**
  shares it. A **Fillable PDF** tab previews the form as a fillable PDF, and the **Export** menu shares
  either file. The fillable export shares the previewed document, with your edits. The summary has
  the form title, the submission date, a table and page numbers.

  The submitted `data` is resolved exactly against the state pointer it came from. That pointer
  is the `$state` path of the spec's `submit` binding, e.g. `/form` for `{"data": {"$state": "/form"}}`;
  with several bindings, it is the one whose value equals the data. Fields outside that subtree
  weren't submitted: the summary leaves them out, and the fillable export uses their live values.
  The table has one row per visible submitted field (label → value;
  pickers show option labels, toggles Yes/No, dates formatted, passwords masked). A `$template` label
  that ends with the field's own value, such as "Guests: ${/form/guests}", drops that value.

  The fillable export (`FillablePDFMapper`) maps the SwiftUI spec to PDF form components, seeded
  with the submitted values:

  | SwiftUI | PDF |
  |---|---|
  | `TextField` / multiline | `TextInput` / `TextInput` with `multiline` and `lines` |
  | `SecureField` | `TextInput` with `password`, never seeded |
  | `Toggle` | `Checkbox` |
  | `Picker` segmented / inline / wheel | `RadioGroup` (vertical) |
  | `Picker` menu / navigationLink / default | `Select` |
  | `DatePicker` | `TextInput` with a format hint in the label (`YYYY-MM-DD`, `HH:MM`, `YYYY-MM-DD HH:MM`) |
  | `Stepper`, `Slider` | `TextInput` with a range hint |
  | `Section` | `FieldSet` (named after the section) + `Heading`, footer `Text` |
  | `Text`, `LabeledContent` | `Text` |

  Hidden elements and buttons are omitted. `required` / `maxLength` checks carry over, and field
  names come from the bound pointer's last segment.

### Screens mode

Screens use the `swiftui-screen` catalog: the bridge's system prompt for `.screen` (with the app's
host actions in its custom rules), `validateSpec(…, catalog: .screen)` and `ComponentRegistry.screen`.
Each new screen gets a fresh `FormSession`; follow-up prompts send the current spec and the live
state (input, navigation, loaded pages). Screens are rendered with the library's
`JSONRenderURLPolicy` (`http`, `https`, `mailto`).

**Screens that bring their own navigation run full screen.** A spec whose root is a
`NavigationStack`, `TabView` or `NavigationSplitView` is app structure: it can't be put inside the
workspace's own navigation stack (a stack in a stack, a tab bar above the app's tab bar, a split
view in a stack) and still work. So the workspace keeps such a screen out of its canvas and presents
it in a `fullScreenCover`, where it owns the whole screen like an app. A slim bar on top of it keeps
the demo reachable: **Close** (back to the workspace, where a "Run full screen" card reopens it), the
stream's progress with **Stop**, the **action log** with its count, and the run's error or validation
issues (the same banners as the workspace's, which the cover would hide). The bar is stacked above
the screen rather than added as a safe-area inset, because a navigation bar inside the screen would
ignore the inset and slide under it. The runner opens by itself when an example, a replay or a
generation produces such a root (once per run; closing it keeps it closed until the next run; an edit
also reopens it so you see the change). `-inline` turns that off. Every other screen (a `List`,
`ScrollView`, `Form` or stack root) renders in the canvas inside the workspace's stack, like a form.

Only the user closes the runner: its **Close** (or **Clear** in the workspace, which leaves nothing to
run). A root that stops being app structure while it runs (a stream that goes `TabView` → `VStack` →
`TabView`, or an edit that replaces the root) doesn't close it: the runner keeps showing the screen,
rendered in a navigation stack as the canvas would, and its bar says "`VStack` · not app structure,
shown in a stack"; when an app root comes back it runs as an app again. Meanwhile the workspace canvas
shows the "Run full screen" card, so the screen is never rendered twice.

**Host actions** are registered on each screen's session (`session.actions.register`) by
`ScreenHost`, so they work in the canvas and in the full-screen runner alike, and every call is
recorded in the action log (action, resolved params, what the app did):

| Action | What the demo does |
|---|---|
| `submit` | Records the data and shows "Submitted"; the spec's `onSuccess` (e.g. `dismiss`, `pop`) then runs |
| `loadMore` | Appends a page of 3 items to the list after 0.7 s: the array named by `statePath`, else the one repeated by (or inside) the element whose `endReached` runs `loadMore`. The new items copy the first ones with keys no other item has (`p1-p2`, …; `p1-p2-2` when a short list copies an item twice). A boolean `loading` next to the array is `true` meanwhile, and `false` again when the load ends or is cancelled (its list left the screen); a `cursor` next to it gets the last new key, `nextPage` counts up, `hasMore` turns `false`. One load per list at a time, and a load from before a new screen never writes to it. Four pages per list, then the data ends. Used by `feed` and `inbox` |
| `refresh`, `refreshInbox` | Waits 0.8 s (the pull-to-refresh spinner shows), keeps the data |
| `openURL` | Opens `http`, `https` and `mailto` URLs; logs others as rejected. Markdown links the policy rejects are logged too |
| `log`, `signOut`, `openAlbum` | Recorded, with a toast |

Navigation actions (`push`, `pop`, `selectTab`, `present`, `dismiss`, …) are not intercepted: the
library's built-ins perform them, so a screen behaves as in any host, and they don't appear in the
log. State actions (`setState`, `pushState`, `removeState`) run inside the screen too; the JSON tab
shows their effect.

Examples (Examples menu or `-screen-example <id>`): `dashboard`, `profile`, `onboarding`,
`settings`, `feed`, `gallery`, `todos`, `inbox`, `contacts`, `delivery` (animation), `help` (loads its articles
on `appear`, `Link`s to terms and support), and the six apps `tabbed-app`,
`master-detail`, `drilldown`, `settings-flow`, `mailbox` (swipe actions, context menu, long press) and `store` (a
segmented filter above the store cards, a toolbar `ShareLink` and one in each card's context menu, visiting notes in a `WebView`, and a `Map` of the stores whose marker taps run `on.press`), which run full screen.

![Screens mode](../docs/screenshots/screens-mode-empty.png)
![Replaying the dashboard stream](../docs/screenshots/screens-mode-streaming.png)
![A navigation stack running full screen, dark](../docs/screenshots/screens-mode-app-dark.png)
![Action log](../docs/screenshots/screens-mode-log.png)

### Launch arguments (screenshots and demos)

| Argument | Effect |
|---|---|
| `-mode form\|document\|screen` | Initial mode (default `form`) |
| `-example <id>` | Load form `registration`, `event-rsvp`, `feedback-survey`, `shipping-address`, `sales-review`, `chart-data-options`, `chart-interactions`, `chart-composition` or `chart-live` |
| `-pdf-example <id>` | Load document `invoice`, `report`, `resume`, `letter`, `statement`, `sales-report` or `application-form` |
| `-screen-example <id>` | Load screen `dashboard`, `profile`, `onboarding`, `settings`, `feed`, `gallery`, `todos`, `inbox`, `contacts`, `delivery`, `help`, `tabbed-app`, `master-detail`, `drilldown`, `settings-flow`, `mailbox` or `store` (the last six run full screen) |
| `-replay [id]` | Play a recorded stream of the initial mode (default: the first; documents also have `application-form`; screens: `dashboard` (default), `tabbed-app`, `master-detail`, `drilldown`, `settings-flow`, `feed`, `todos`) |
| `-tab ui\|json\|jsonl\|log` | Initial tab of the initial mode (`log`: screens) |
| `-inline` | Screens: don't run a screen with its own navigation full screen; the workspace shows its "Run full screen" card |
| `-validate` | Run form validation after loading (shows the inline errors) |
| `-submit` | Open the submission sheet with the current `/form` state. The submit action and its validation don't run, and the sheet says so |
| `-submit-pdf` / `-submit-fillable` | Like `-submit`, opened on the PDF summary / fillable PDF |
| `-demo-fill` | Type sample values into the document's text fields, as a user would (screenshots) |
| `-read-values` | Open "Read filled values" once the document has rendered |
| `-settings` | Open Settings |
| `-provider openai\|anthropic` | Override the provider for this launch (UserDefaults argument domain; not saved) |
| `-demo <id>` | Debug builds only: run the scripted walkthrough `FormDemo/DemoStreams/<id>.demo.json` (see below) |

UI tests also set two environment variables: `JSONRENDER_REPLAY_JSONL` replays that stream in the
initial mode at launch (instead of `-replay`'s recorded one), and `JSONRENDER_REPLAY_FAILURE` makes it
end with that error, as a cut-off model response does.

```sh
xcrun simctl launch booted dev.jsonrender.FormDemo -mode document -pdf-example invoice
xcrun simctl launch booted dev.jsonrender.FormDemo -mode screen -replay tabbed-app
```

Screenshots are in [`docs/screenshots`](../docs/screenshots).

`scripts/screen-screenshots.sh <simulator-udid> [fixtures|mode|all]` builds the app into its own
derived data folder, installs it, overrides the status bar (9:41) and takes:

- `fixtures`: every `fixtures/screens/*.json` rendered on its own through `JSONRENDER_SCREEN_FIXTURE`
  (see Tests), light, plus dark for `dashboard`, `tabbed-app`, `settings` and `profile`
  (`DARK_FIXTURES`), at half the device resolution, into `docs/screenshots/screens/`.
- `mode`: the Screens mode itself, from launch arguments, at full resolution, into
  `docs/screenshots/screens-mode-*.png`.

`WAIT` (seconds, default 3) is how long each launch renders before the screenshot.

`scripts/mode-screenshots.sh <simulator-udid> [form|document|all]` does the same for the Form and Document
modes and Settings: `docs/screenshots/01-empty.png` to `12-sales-review.png`, `form-export-*.png` and
`document-*.png`, at full resolution, each from the launch arguments listed in the script. The two
mid-stream shots are timed with `FORM_STREAM_WAIT` and `DOCUMENT_STREAM_WAIT` (seconds after launch).

The repository README's header, `assets/header.png`, is composed from these screenshots by
`assets/header.html`; the command that renders it is at the top of that file.

### Scripted demo (screen recordings)

`-demo intake` (Debug builds) plays a scripted walkthrough for screen recordings, such as the explainer video
(its sources live in `video/`, which is not checked in). It types a prompt into the prompt bar and answers it with a recorded stream through the real
pipeline, shown as a normal generation. A second prompt then replays an edit stream on top of the current
spec, as an edit would. After that it scrolls the form and types values into the form state, blurs the email
field to show its validation error, fixes it, and picks "Approved" so the conditional Permit Number field
appears. Finally it submits `/form`, which opens the submission sheet on the **Fillable PDF** tab and writes
that PDF to `tmp/demo-fillable.pdf` in the app's data container.

The files are in `FormDemo/DemoStreams/` and were generated by `video/scripts/make_demo_streams.py` (not checked in):

- `demo-intake.jsonl` is a residential project intake form for a fictional firm, Northline Architects.
- `demo-intake-edit.jsonl` adds planning-permit status and a permit number shown once approved, and makes
  phone required.
- `intake.demo.json` holds the steps.

`DemoScriptTests` checks that both streams compile and pass `validateSpec`, and that the mapped fillable PDF
passes PDF validation. Release builds leave these files out (`EXCLUDED_SOURCE_FILE_NAMES` in `project.yml`).

```sh
xcrun simctl io <udid> recordVideo --codec h264 /tmp/demo.mp4 &
xcrun simctl launch <udid> dev.jsonrender.FormDemo -demo intake
```

## Architecture

```
FormDemo.xcconfig              OPENAI_/ANTHROPIC_API_KEY defaults + #include? "Secrets.xcconfig" (untracked)
FormDemo/
  App/
    FormDemoApp.swift          wires AppSettings + both clients (picked per provider) into AppModel
    LaunchOptions.swift        -mode / -example / -pdf-example / -screen-example / -replay / -tab / ...
    ScreenFixtureView.swift    UI tests and screenshots: renders the screen spec in JSONRENDER_SCREEN_FIXTURE
  Models/
    AppModel.swift             selected mode + one GenerationController per mode
    GenerationKind.swift       form | document | screen: catalog, prompt rules, host actions, examples, tabs, copy
    GenerationController.swift @Observable pipeline: prompt -> stream -> compiler -> spec -> validate
    ScreenHost.swift           screens: host actions (loadMore, refresh, openURL, ...), action log, URL policy,
                               self-navigating detection and the full-screen runner state
    SubmissionSummary.swift    form spec + state -> summary PDF spec
    FillablePDFMapper.swift    form spec + submitted data -> fillable PDF form spec
    PDFPreviewModel.swift      owns the previewed PDFDocument (edits), renders on spec change, reads values
    ExampleSpec.swift          bundled fixtures (specs + replay streams)
    ViewMode.swift
  Services/
    TextGenerating.swift       protocol TextGenerating, GenerationRequest, TextStreamEvent (.text / .servingModelChanged)
    Provider.swift             openai | anthropic: models, defaults, efforts, key names
    OpenAIClient.swift         Responses API request, URLSession.bytes, SSE -> text deltas
    AnthropicClient.swift      Messages API request (+ AnthropicRequestBody), SSE -> text / serving-model notes
    AnthropicStreamEvent.swift text_delta, fallback block, stop reasons, message_stop, error, ping
    AnthropicError.swift       HTTP mapping (401/429/529/5xx), refusal, cut off / context window, stream errors
    SSEParser.swift            incremental text/event-stream parser (byte-level, chunk-safe)
    ResponsesStreamEvent.swift output_text.delta, refusal.delta/done, completed, failed, incomplete, error
    OpenAIError.swift          user-facing errors
    PDFExport.swift            Transferable: renders a spec to "<Document.title>.pdf" on demand
    KeychainStore.swift, AppSettings.swift   provider; per-provider key (Keychain), model + effort (UserDefaults)
    ReplayStream.swift         deterministic token-sized chunks for the offline replay
  Views/
    RootView.swift             TabView: Form | Document | Screens
    WorkspaceView.swift        one mode's screen: toolbar, tabs, canvas, prompt bar, sheets, full-screen runner
    ScreenViews.swift          ScreenContent (screen registry + URL policy), ScreenLauncher ("Run full screen"),
                               ScreenRunner (full-screen app + demo bar), ActionLogView
    DocumentPreview.swift      fillable PDFView of PDFPreviewModel's document (0.5 s throttle while streaming)
    FilledValuesSheet.swift    values read from the filled PDF + "Apply to state"
    PromptBar.swift, Banners.swift, EmptyStateView.swift, CodeView.swift,
    SettingsView.swift, SubmissionSheet.swift
    ProminentFormButton.swift  custom component override
FormDemoTests/                 Swift Testing: SSE, OpenAI + Anthropic clients, settings,
                               form + document + screen pipelines, mode isolation, summary PDF, export
FormDemoUITests/               XCUITest: charts, JSON-rendered navigation, the Screens mode
scripts/screen-screenshots.sh  screen fixture and Screens mode screenshots
scripts/mode-screenshots.sh    Form mode, Document mode and Settings screenshots
```

### Generation pipeline (`GenerationController`)

One controller class serves every mode. `GenerationKind` supplies the bridge catalog: `.swiftui`
for forms, `.pdf` for documents and `.screen` for screens. Forms and screens render through a
`FormSession`; a document is held as a bare `Spec`. A screen controller also owns a `ScreenHost`,
which registers the host actions on every new session.

1. Build the request. The provider, model and effort are read once, synchronously, and the client
   for that provider is chosen through `TextGenerating`.
   - `instructions` = `bridge.systemPrompt(customRules:catalog:)`, cached per controller. The form
     rules tell the model about the app's `log` action; the screen rules about `loadMore`, `refresh`,
     `log`, `signOut`, what `submit` does and which URLs open.
   - `input` = `bridge.buildUserPrompt(prompt, currentSpec:, state:)`. When a spec is already
     showing, it is passed in, which puts core's prompt into edit mode. Forms and screens also pass
     the live state, which holds user input (and a screen's navigation and loaded pages); a
     document's state lives in its spec.
2. Stream into the compiler:
   - The run checks that it is still current (not stopped, cleared or superseded) when it starts
     and again right before `streamText`, so a run cancelled early never opens an HTTP request.
   - The compiler starts from the current spec for edits, or from an empty spec for a new one.
   - Each text delta is appended to the raw JSONL and pushed into `SpecStreamCompiler`, and every
     push that applies patches updates the spec. Form values the user has typed survive, because
     the SDK merges streamed state; a list whose streamed state changes takes the streamed version
     and resets the edits in it.
   - A Claude `fallback` content block (`.servingModelChanged`) only notifies. While streaming, the
     fallback model continues the existing output, so the controller keeps the compiler,
     including a partially received JSONL line, the raw text, the patch count and the spec. A
     toast reads "Continued on <model>".
3. On Stop, cancellation or an error, `compiler.dispose()` frees the JS compiler without flushing,
   and the partial spec stays. On success, `compiler.finish()` flushes a trailing line without a
   newline, which can apply one more patch.
4. When the stream completes, the run must have applied at least one patch, counting one flushed
   by `finish()`. Otherwise the user is told the model returned no form or document, or didn't
   change the current one. A refusal is reported as "The model declined: …": OpenAI's
   `response.refusal.*`, or Claude's `stop_reason: "refusal"`, which uses `stop_details.explanation`.
   A cut-off response is an error that keeps the published patches and skips validation:
   Claude's `max_tokens` or `model_context_window_exceeded`, or OpenAI's `response.incomplete`.
5. After a successful run, `bridge.validateSpec(_:hostActions:hostValidators:catalog:)` runs. The form host
   actions are passed in, so `log` doesn't produce `unknown_action` warnings. If the spec is
   invalid, `autoFixSpec(_:catalog:)` runs, and the fix is kept when it reduces the error count.
   Issues and the auto-fix notice show in a dismissable banner.

Each run gets an ID, so a stopped or superseded run can't write to newer state. Replay goes through
the same code path with `ReplayStream` as the text source.

### SDK hooks used

- `.onJSONRenderAction("submit")` opens the submission sheet. `.onJSONRenderAction("log")` is a
  custom action that shows a toast and prints the params.
- Screens: `.jsonRenderRegistry(.screen)`, `.jsonRenderURLPolicy(_:)`, host handlers registered
  with `session.actions.register(_:handler:)`, `FormSession.isRenderTruncated` and `renderLimits`.
- `.jsonRenderComponent("Button")`: `borderedProminent` buttons render as a full-width
  `.glassProminent` call to action. Other styles fall back to `ComponentRegistry.standard`.
- `JSONRenderPDFView(spec:)` previews documents and form summaries. `PDFRenderer().render(_:)`
  produces the shared files.

## Tests

`FormDemoTests` is hosted by the app, so the bundled fixtures are available.

- **SSE parser**: typed events, any chunk size (1–12 bytes, including multi-byte UTF-8 split across
  chunks), LF/CRLF/CR, multi-line `data:`, comments and `retry`, unterminated final events, `[DONE]`.
- **Responses events**: text deltas, refusal delta and done, `response.completed`, `error` (flat
  and nested), `response.failed`, `response.incomplete`, the SSE event name as fallback type,
  malformed JSON.
- **OpenAI client**: request URL, headers and exact JSON body (`model`, `instructions`, `input`,
  `stream`, `store`, optional `reasoning`). Missing or blank keys. A stubbed `URLProtocol` covers
  streaming deltas, HTTP 401 with the API's error message, `response.failed`, refusals, and
  truncated streams.
- **Anthropic client**:
  - Request construction: the exact JSON body, including `cache_control`. No
    `thinking`/`temperature`/`top_p`/`top_k` and no prefill for any model or effort. `fallbacks` and
    the beta header only for Opus/Sonnet 5.5. Effort is omitted on Model default.
  - Missing key.
  - Event decoding and streaming: text deltas; thinking blocks and pings ignored; a fallback block
    yields `.servingModelChanged`; refusal with explanation; `max_tokens`;
    `model_context_window_exceeded`; mid-stream `error`; truncation.
  - HTTP error mapping: 401, 429 with `retry-after`, 529, 5xx and others.
- **Settings**:
  - Defaults are `gpt-6-luna` and `claude-sonnet-5-5`.
  - The default provider follows the configured keys.
  - Switching providers keeps each provider's model and effort; custom model IDs persist.
  - Per-provider keys; efforts the provider doesn't offer reset; Model default sends no `reasoning`.
- **Form pipeline** (mock `TextGenerating`):
  - `registration.jsonl` in token-sized chunks compiles to exactly `registration.json`.
  - The form builds progressively, and Stop cancels the underlying stream.
  - Stopping or superseding a run before it starts sends no request. With the real client and a
    counting `URLProtocol`, 20 such runs open no connections.
  - A refused edit and a prose-only edit are reported, and the form is left unchanged. An edit
    whose only patch is flushed by `finish()` succeeds.
  - Edit mode sends the current spec and state and keeps user input.
  - A fallback continues the output and shows "Continued on Claude Sonnet 5.5". This holds for
    new forms and edits, for a fallback in the middle of a JSONL line, and end to end through
    `AnthropicClient` with a stubbed stream (both patches applied).
  - Cut-off responses (Claude `max_tokens` and context window, OpenAI incomplete) are errors and
    keep the partial edit.
  - The provider is chosen when the run starts; switching mid-run doesn't affect it.
  - `autoFixSpec` repairs misplaced `visible`, and the banner can be dismissed.
  - Replay uses the same pipeline.
- **Document pipeline**:
  - `statement.jsonl` in chunks compiles to exactly `statement.json`, using the PDF system prompt.
    The result renders to a multi-page PDF.
  - Edit mode sends the current document.
  - "No document" is reported, and Stop keeps the partial document.
  - Every PDF example passes `validateSpec(catalog: .pdf)`.
  - The export file is named from the resolved `$template` title.
- **Fillable PDF**:
  - The mapper covers every SwiftUI component type, visibility, seeded values (submitted data over
    state), unseeded passwords, numeric option tokens, date formats and template labels. The
    mapped spec passes `validateSpec(catalog: .pdf)`.
  - `formFields` names for the mapped registration form (6) and RSVP form (7, or 8 once a hidden
    field becomes visible).
  - Reader round trip through `PDFPreviewModel`: edit widgets with PDFKit, read the values back,
    and confirm a second `show` of the same spec keeps the edits. Then apply to state and
    re-render: the values persist.
  - A render held at a slow image loader can't replace a newer document or its edits. A new
    revision or `reset()` drops cached edits. Share/export snapshots the edited document,
    including unbound fields, and falls back to rendering when the preview is outdated or has no
    fields.
  - `application-form.jsonl` compiles to exactly `application-form.json`.
- **Modes**: form and document controllers keep independent spec, stream, state and errors. Launch
  arguments parse.
- **Screens** (`ScreenModeTests`):
  - All 14 screen examples are bundled, load, and pass `validateSpec(catalog: .screen)` with the
    app's host actions (no `unknown_action`).
  - Each of the 7 recorded screen streams, replayed through the controller, compiles to exactly its
    `.json` fixture with no validation errors.
  - Generation uses the screen catalog's system prompt with the host-action rules; a follow-up sends
    the current spec and the live state and keeps the session.
  - `loadMore` pages `feed` (cursor, `loading`), `inbox` (a List's `endReached` paging a Section's
    repeat, `nextPage`) and an explicit `statePath`, with unique keys, and stops after four pages.
    Keys stay unique across loads of a list shorter than a page whose keys look like generated
    ones. A cancelled load clears `loading`; after a reset (a new screen, or the same one attached
    again), an older load finishing or cancelled neither clears a newer load's flag, nor appends,
    nor lets a second load of the list start.
  - `submit`, `signOut`, `refresh`, `log` and `openURL` reach the action log; only URLs the policy
    allows open; a rejected Markdown link is logged. A new screen starts a new log.
  - Exactly `tabbed-app`, `master-detail`, `drilldown`, `settings-flow` and `mailbox` bring their own
    navigation; loading or replaying one opens the runner, `-inline` doesn't, clearing closes it.
    A replay going `TabView` → `VStack` → `TabView` ends with the runner open; one ending on the
    `VStack` keeps it open too, until Close.
  - Lower render limits make `isRenderTruncated` true (the banner's condition). Launch arguments parse.
- **Submission summary**:
  - Values come from the submitted `data`, not the live state, resolved against its exact root.
    With `/billing/email` and `/shipping/email` and only `/shipping` submitted, billing isn't
    reported, and an absent nested email isn't filled from a same-named field.
  - One row per visible submitted field, with option labels, Yes/No, masked passwords, and hidden
    fields skipped.
  - Template labels drop a trailing value placeholder.
  - The summary spec passes PDF validation and renders the title, labels and "Page 1 of 1".
  - The controller attaches the summary and marks `-submit` sheets as not validated.

`FormDemoUITests` drives the app with real input. `ScreenModeUITests` opens the Screens tab and loads
the feed from the Examples menu (pages load as its last row appears; the Log tab lists the
`loadMore` calls); replays the dashboard into the canvas and checks the JSONL tab; replays the tabbed
app, which runs full screen, and switches tabs, pushes a shelf and goes back, selects a tab from a
button, opens the compose sheet, types a note and saves it (the `submit` with the note reaches the
log, the sheet closes), then closes the runner and reopens it from the "Run full screen" card; and
in `settings-flow` pushes the account screen, edits the name, saves (submit, then pop) and confirms a
sign out (both in the log); and in `delivery` turns the details Toggle on and off (the card appears and goes) and steps the bag count; and in `mailbox` swipes a row right to pin it, swipes one left to Delete and Archive it (the list's Delete beside the row's Archive), holds a pinned row and picks Unpin from its context menu, and holds the Compose button (its `longPress` runs, its `press` doesn't). With streams from `JSONRENDER_REPLAY_JSONL`, it checks that a root going
`TabView` → `VStack` → `TabView` leaves the runner open on the tab app, that a run ending on a
`VStack` shows it in the runner until Close (then in the canvas), and that a stream's error and
validation issues show (and dismiss) in the runner. `NavigationUITests` launches it with a screen spec in
the `JSONRENDER_SCREEN_FIXTURE` environment variable (a JSON document); the app then shows only that
spec, rendered with the screen components, instead of its usual UI. The tests open a sheet, type in it,
confirm a dialog from it and swipe it away; tap the tab bar; tap a navigation link and the back
button; select a sidebar row on an iPhone, where the split view collapses into a stack; and, from a
full-screen cover presented from a sheet, show an alert and confirm a write.
