# JSONRender

The Swift package of json-render for Swift. It renders [json-render](https://github.com/vercel-labs/json-render)
specs, which an LLM generates against one of the `@json-render/swift` catalogs, natively:

- `JSONRenderSwiftUI`: the SwiftUI renderer and runtime for **forms** (the `swiftui` catalog),
  **charts**, and **screens and whole apps** (the `swiftui-screen` catalog: layout, lists, tabs, stack
  navigation, a sidebar and sheets). Real SwiftUI controls, two-way state binding, validation,
  visibility rules, actions, `repeat` lists and navigation kept in state.
- `JSONRenderPDF`: lays out and paginates **PDF documents** built from the PDF catalog, including
  fillable form fields and charts (see [PDF documents](#pdf-documents-jsonrenderpdf)).

- **Native hot path**: state store, expressions, visibility, validation and action dispatch are Swift. They
  follow `@json-render/core` semantics, checked against fixtures generated from core (`fixtures/parity`).
- **JavaScriptCore for the rest**: system prompt, user (edit) prompt, catalog manifest, spec validation and
  autofix, and the JSONL patch stream compiler come from the bundled `json-render-bridge.js`.

Requirements: iOS 26 / macOS 26, Swift 6 language mode, no third-party dependencies.

```swift
.package(path: "../swift/JSONRender")   // then depend on "JSONRenderSwiftUI" (and "JSONRenderPDF")
```

## Quick start

```swift
import JSONRenderSwiftUI
import SwiftUI

struct SignUpScreen: View {
    @State private var session = FormSession(spec: try! Spec(jsonString: specJSON))
    @State private var submitted: JSONValue?

    var body: some View {
        NavigationStack {
            JSONRenderView(session: session)
                // Runs only after every visible field passes validation.
                .onJSONRenderAction("submit") { params, session in
                    submitted = params["data"]
                }
        }
    }
}
```

A screen uses the screen components and the screen catalog:

```swift
struct OrderScreen: View {
    @State private var session = FormSession(spec: try! Spec(jsonString: screenJSON))

    var body: some View {
        // A spec whose root is a NavigationStack, TabView or NavigationSplitView brings its own
        // navigation: render it without this NavigationStack.
        NavigationStack {
            JSONRenderView(session: session)
                .jsonRenderRegistry(.screen)              // screen components + style modifiers
                .jsonRenderTheme(theme)                   // optional: token values
                .onJSONRenderAction("contactSupport") { params, session in
                    try await support.open(params["order"]?.stringValue ?? "")
                }
        }
    }
}
```

State changes in a screen can animate. `"animation": "smooth"` on an element animates what changes
inside it (values, rows added or removed, children shown or hidden), `"transition": "moveTop"` sets how an
element appears and disappears, and `Text` takes `"contentTransition": "numericText"`. Only state changes
after the screen renders animate: never the first render, a streaming spec, typing or a slider drag. Reduce
Motion turns the curves off and the transitions into fades. A host write wrapped in `withAnimation` animates
too. See `fixtures/screens/delivery.json` and the docs' Screens › Animation page.

Screen elements take `border` (a colour token, or `{ color, width }`), `shadow` (`none` to `lg`), a fixed
`frame` `width` and `height`, `aspectRatio` (a ratio, or `{ ratio, contentMode }`) and `offset` (`{ x, y }`, a
visual nudge that doesn't change layout). The border and background follow `cornerRadius`, the shadow shows
outside its clip, and border widths and shadows come from `JSONRenderTheme`. See the avatar and About card in
`fixtures/screens/profile.json` and the docs' Screens › Layout and Styling page.

Items can have more than one action. A `ContextMenu` child (Buttons and Dividers) is the parent's menu, shown
when it is held down; `SwipeActions` children of a `List` row add leading or trailing swipe buttons (after the
list's Delete on the trailing edge); `Button`, `Card`, `NavigationLink` and `List` rows take `on.longPress`.
Inside a repeat the menu and swipe buttons resolve `$item` against the row, and they are also the row's
accessibility actions. See `fixtures/screens/mailbox.json` and the docs' Screens › Lists and Repeat page.

Every screen element except `ContextMenu` and `SwipeActions` takes `on.appear` and `on.disappear`: run when it
comes on screen and when it leaves (scrolled in or out, `visible` toggled, a tab selected, a screen pushed or popped,
a sheet presented or dismissed). Use `appear` to load what a screen shows; inside a repeat `$item` and `$index`
are the row's. Each runs once per appearance, as the resolved state shows the element (selected tab, top screen, presented
sheet), never while `session.isStreaming` is set (`session.streaming { }`; the elements on screen run theirs when
it ends), and a cascade budget stops an `appear` that keeps re-showing its own element.
`Link` (`label`, `url`, `systemImage`, `style` `inline`, `bordered` or `borderedProminent`) opens its `https` or `mailto` URL
through `JSONRenderURLPolicy` (source `.link`) and the `openURL` action, like a `Markdown` link; a URL the policy can't
open renders disabled. See `fixtures/screens/help.json` and the docs' Actions page.

`ShareLink` (`url` or `text`, `subject`, `message`) opens the system share sheet, from a stack, a toolbar, a `Menu`
or a `ContextMenu`. `JSONRenderSharePolicy` (pure; `https` URLs and text by default, `.disabled` for none) decides each
share when the button is drawn; text is capped at 4,000 Unicode scalars. A share it can't make renders disabled.

`WebView` (`url` or `html`, `height`, default 300 points) shows an `https` page or fixed HTML. What it loads is
`JSONRenderWebViewPolicy`'s to decide (`https` pages and HTML without JavaScript by default; `.disabled` turns web views
off). Each one has its own non-persistent data store; fixed HTML loads nothing over `http(s)` or `ws(s)` (a WebKit content
rule list), and `allowedHosts` also blocks subresources from other hosts. A tapped link goes through the current
`JSONRenderURLPolicy` (source `.webView`) and the `openURL` action instead of navigating, after the user confirms it
when the page runs JavaScript (only `url` pages can; fixed HTML never runs scripts).

`Map` (`latitude`, `longitude`, `span`, `markers`, `interactive`, `style`, `height`, default 220 points) shows Apple Maps
around a place with up to 100 markers, usually bound to state. It is a still preview unless `interactive`, `on.press`
runs for a tapped marker with the marker as `$datum`, and it never asks for or shows the user's location unless the host
opts in with `.jsonRenderMapShowsUserLocation()`.

A screen `Picker` with `style: "segmented"` bound to UI state switches what a screen shows, such as a filter above
a list: outside a `Form` it has no title (VoiceOver still reads its label), and an option's `systemImage` makes an
icon segment, read by the option's label. See `fixtures/screens/store.json` and the docs' Screen Components page.

Four of the screen fixtures in `fixtures/screens` (`tabbed-app`, `master-detail`, `drilldown`, `feed`):

<p>
  <img src="../../docs/screenshots/screens/tabbed-app.png" width="190" alt="A tabbed app: a Today list of articles above a tab bar with Home, Library and Profile">
  <img src="../../docs/screenshots/screens/master-detail.png" width="190" alt="A contacts list that opens a detail screen">
  <img src="../../docs/screenshots/screens/drilldown.png" width="190" alt="A Tasks list with an add button in the toolbar">
  <img src="../../docs/screenshots/screens/feed.png" width="190" alt="A team feed of posts with like buttons">
</p>

Four more show the newer components and props: `store` (a segmented filter, a Map with store markers, a
ShareLink and a WebView with fixed HTML), `mailbox` (swipe actions, context menus and long press), `delivery`
(animated progress and transitions) and `profile` (a remote avatar with a border, shadow and fixed size):

<p>
  <img src="../../docs/screenshots/screens/store.png" width="190" alt="A Stores screen: a segmented filter, a map of London with three store markers, store cards with opening hours and visiting notes">
  <img src="../../docs/screenshots/screens/mailbox.png" width="190" alt="A Mailbox list with a Compose button, unread dots and a pinned message">
  <img src="../../docs/screenshots/screens/delivery.png" width="190" alt="An order screen with a delivery progress bar, a Packed, Shipped, Delivered segmented control and a bag counter">
  <img src="../../docs/screenshots/screens/profile.png" width="190" alt="A profile with a round avatar, a verified badge, an About card and Message and Follow buttons">
</p>

## Streaming from an LLM

```swift
let bridge = try JSONRenderBridge()                       // loads the bundled JS once; keep it around
let system = try await bridge.systemPrompt()              // forms; `catalog: .screen` or `.pdf` for the others
let user = try await bridge.buildUserPrompt(prompt, currentSpec: session.spec, state: session.store.state)

let compiler = try await bridge.makeStreamCompiler()
do {
    for try await chunk in llmTextStream {                // arbitrary chunk boundaries are fine
        let update = try await compiler.push(chunk)
        if !update.newPatches.isEmpty { session.spec = update.spec }
    }
    session.spec = try await compiler.finish()            // flushes the last line and frees the compiler
} catch {
    await compiler.dispose()                              // cancelled/failed: free without flushing
}

// .valid, .issues [{severity, message, path, code}]; host actions/validators aren't reported as unknown
let report = try await bridge.validateSpec(session.spec!, hostActions: ["track"], hostValidators: ["postalCode"])
```

You can assign `session.spec` on every patch. A partial spec renders whatever has arrived so far, and
missing child keys are skipped. State is re-seeded from `spec.state` only when `root` changes; that also
clears validation and cancels pending `watch` chains. Otherwise newly streamed state is merged in and
values the user has already entered are kept:

- A value still equal to what was last seeded takes the new seed.
- Objects merge key by key; keys only the user added are kept.
- Arrays merge by index for previously seeded positions. Newly streamed seed items (beyond the previously
  seeded length) are appended after the live items, so user-added and user-removed items are respected.
- Any other value the user edited wins.
- Lists (arrays a `repeat` expands) are never merged item by item: one whose streamed state is unchanged
  stays exactly as the user left it; one whose streamed state changed is replaced by the streamed list, and
  the unsaved edits, drafts, errors and running chains of its rows are reset. A list inside an array no
  `repeat` expands (`/sections/0/rows`) is only known by position, so when it changes the whole outer array
  takes the streamed version.

Seeding and merging do not fire `watch` bindings or change-validation. After a same-root update,
validated fields re-validate against their possibly changed checks. Fields no longer in the spec (removed
or rebound) lose their validation state; hidden-but-present fields keep it.

## Public API

| Type | Purpose |
|---|---|
| `FormSession` (`@Observable`, `@MainActor`; also named `JSONRenderSession`) | Owns `store`, `validation`, `actions`. Holds `spec`, `initialState`, `alert`, `confirmation`, `runningActions`. Methods: `validateAll()`, `validate(_:)`, `visibleFields` (one field per repeat item inside a `repeat`), `isRenderTruncated`, `fieldDidBlur(_:)`, `resetForm(statePath:value:)`, `emit(_:from:)`, `perform(_:params:)`, `navigate(_:params:)` (performs a navigation action, for host handlers that intercept one), `resolveConfirmation(_:)`, `hasScreenSemantics`. `validators:` adds custom check types; `screenSemantics: true` gives screen semantics from the start (see below). |
| `RenderLimits` (`session.renderLimits`) | `maxDepth` (16), `maxElements` (10,000), `maxNestedFrames` (8, applied `frame` and `aspectRatio` modifiers along one path): what is past them isn't rendered, validated or watched; `isRenderTruncated` reports it, DEBUG builds draw a placeholder and every build logs a warning. `maxCascadeRuns` (1,000): watcher runs one change can set off in total. |
| `JSONRenderTheme`, `TokenValues`, `SpacingToken`, `CornerRadiusToken`, `ColorToken`, `BorderWidthToken`, `ShadowToken` | The values of the screen style tokens (spacing, corner radii, colours, border widths and shadows); install with `.jsonRenderTheme(_:)`, read with `@Environment(\.jsonRenderTheme)`. |
| `JSONRenderURLPolicy` | Decides what happens to links tapped in `Markdown`, `Link` and `WebView` (default: `http`, `https`, `mailto` only); install with `.jsonRenderURLPolicy(_:)`. The `openURL` action itself is not filtered: override it with a handler. |
| `JSONRenderSharePolicy` | Decides what `ShareLink` elements may share (default: `https` URLs and text; `.disabled` for none); pure, asked when the button is drawn; install with `.jsonRenderSharePolicy(_:)`. |
| `JSONRenderWebViewPolicy` | Decides what `WebView` elements show (default: `https` pages and fixed HTML, JavaScript off; `.disabled` for none); install with `.jsonRenderWebViewPolicy(_:)`. |
| `JSONRenderImagePolicy` | Decides which `Image` URLs load (default: `https` only; `allowedHosts` limits the hosts); install with `.jsonRenderImagePolicy(_:)`. Also applied to every redirect the built-in loader follows. |
| `JSONRenderImageLoader` | Fetches the bytes of an allowed `Image` `url`; install with `.jsonRenderImageLoader(_:)`. `.default` uses its own `URLSession` (no cookies or credentials, its own 20 MB memory cache, 15 s request timeout, 10 MB per image); `.disabled` loads nothing. The renderer loads four images at a time, gives up after the loader's `timeout` (20 s), refuses images over 40 megapixels, decodes at the displayed size (at most 2,048 pixels, about 16 MB per image) and shares no decoded images between views. |
| `.jsonRenderImageBundle(_:)` | The bundle `Image` looks up named images in (the main bundle by default). `Image` never loads files. |
| `NavigationError` | Thrown by the navigation actions (`push`, `pop`, `popToRoot`, `selectTab`, `present`, `dismiss`) when they can't act: an unknown route or tab, no stack or sheet, a path at 64 entries. |
| `JSONRenderView(session:)` | Renders the spec and presents `showAlert` and `confirm` dialogs. |
| `.onJSONRenderAction(_:perform:)` | Host handler for an action name (`submit` or a custom action). Signature: `(params: [String: JSONValue], session: FormSession) async throws`. Environment handlers attach when the `JSONRenderView` first renders; for actions performed before that (e.g. `session.perform` in tests) register on the session with `session.actions.register`. |
| `.jsonRenderComponent(_:content:)` / `.jsonRenderRegistry(_:)` | Override or add component renderers by type name. |
| `ComponentRegistry` | `.standard`, `.screen`, `register(_:acceptsChildren:content:)`, `registering(_:acceptsChildren:content:)`, `renderer(for:)`, `rendersChildren(of:)`. |
| `FieldContainer(context:control:)` / `FieldTitle(text:)` | The built-in field chrome (inline red error caption, caption-style title) for custom input components. |
| `ComponentContext` | Passed to renderers: `props` (resolved, typed accessors), `binding(_:)`, `emit(_:)`, `children`, `errors`, `field`, `didFinishEditing()`, `session`, `element`. |
| `ActionDispatcher` (`session.actions`) | `register(_:handler:)`, `unregister(_:)`, `dispatch(_:)`. |
| `StateStore` (`session.store`) | `value(at:)` (observes one pointer), `peek(at:)`, `state` (observes everything), `set(_:at:)`, `update(_:)`, `replace(with:)`, `addObserver(_:)`. |
| `Spec`, `Element`, `ActionBinding`, `ActionConfirm`, `JSONValue` | Tolerant models. `Spec(json:)` never fails, and `spec.json` keeps the raw document. `JSONValue.jsonString(prettyPrinted:)` writes sorted keys, JS-style numbers, and in pretty mode two-space indentation, `"key": value`, and `[]`/`{}` for empty containers. |
| `Expressions`, `Visibility`, `Validation`, `JSONPointer` | Pure functions with core's semantics: `resolve`, `resolveProps`, `bindings`, `evaluate`, `run`, `runCheck`, `builtInFunctions`, `value(at:)`, `setting(_:at:)`. |
| `ValidationConfig`, `ValidationCheck`, `ValidationResult`, `FieldValidation`, `FormField` | Validation types and per-field `touched`, `validated` and `result`; `session.validation.field(for:)` returns a field's state (per item inside a `repeat`). |
| `JSONRenderBridge` (actor) | `init()` (bundled script) or `init(script:sourceURL:)` (an app's own bundle). `version()`, `systemPrompt(customRules:mode:catalog:)`, `buildUserPrompt(_:currentSpec:state:maxPromptLength:)`, `catalogManifest(catalog:)`, `jsonSchema(strict:catalog:)`, `validateSpec(_:hostActions:hostValidators:catalog:)`, `autoFixSpec(_:catalog:)`, `makeStreamCompiler(initial:)`. JS exceptions are thrown as `JSONRenderBridgeError.javaScript`. |
| `JSONRenderBridge.Catalog` | The catalog a call targets, by name: `.swiftui` (the default), `.screen` (`swiftui-screen`) and `.pdf` are built in. An open `RawRepresentable` struct: apps add their own names with `Catalog("database")` or a string literal (see [Custom catalogs](#custom-catalogs)). `allCases` is the built-ins only; `init?(rawValue:)` never fails. A name the script doesn't know throws `.javaScript` (`Unknown catalog: …`). A `switch` over it needs a `default` case. |
| `ChartData` | The processed series of a `BarChart`/`LineChart`/`AreaChart`: `ChartData(props:)` or `init(records:xKey:yKey:aggregate:)`, `points` (`id`, `label`, `value`), `valueKey`, `records(from:)`, `height(_:)`. See [Charts](#charts). |
| `PieChartData`, `ChartColors` | The slices of a `PieChart` (`PieChartData(props:)`, `slices` with `label`, `value`, `fraction`, `percentText`; `donutRatio`) and the shared hex parser and default `palette`. |
| `SpecStreamCompiler` | `push(_:) -> Update(spec, newPatches)`, `finish() -> Spec`, `dispose()` (free without flushing; idempotent). A compiler released without `finish`/`dispose` is disposed automatically. |

### Custom components

```swift
JSONRenderView(session: session)
    .jsonRenderComponent("Rating") { context in
        RatingView(stars: context.binding("value"), label: context.props.string("label") ?? "")
    }
    .jsonRenderComponent("Text") { context in      // override a standard component
        Text(context.props.string("content") ?? "").font(.body.monospaced())
    }
```

Container components render `context.children`. Inputs should wrap their control with an error caption
from `context.errors` and call `context.didFinishEditing()` when editing ends, so `validateOn: "blur"`
works.

### Custom catalogs

The bundled `json-render-bridge.js` knows the `swiftui`, `swiftui-screen` and `pdf` catalogs. An app with catalogs of its own
(any `defineCatalog` catalog with a `{ root, elements, state? }` spec) builds its own bridge bundle from
`@json-render/swift/bridge` and loads it instead. The entry file:

```ts
// bridge-entry.ts
import { installBridge } from "@json-render/swift/bridge";
import { databaseCatalog } from "./database-catalog";

installBridge({ catalogs: { database: databaseCatalog } });
```

`installBridge` adds the catalogs after the built-ins, installs `globalThis.JSONRenderBridge` and returns
it. A name that is already built in (`swiftui`, `swiftui-screen`, `pdf`) throws. Importing the module installs nothing, so
the entry decides. Bundle it with esbuild for a bare `JSContext`:

```js
// build-bridge.mjs
import { build } from "esbuild";

await build({
  entryPoints: ["bridge-entry.ts"],
  outfile: "dist/database-bridge.js",
  bundle: true,
  format: "iife",                       // a script, not a module
  platform: "neutral",                  // no Node or browser globals
  mainFields: ["module", "main"],
  target: "safari18",
  minify: true,
  define: { "process.env.NODE_ENV": '"production"' },
  // JavaScriptCore has no console unless the host installs one.
  banner: {
    js: 'if (typeof globalThis.console === "undefined") globalThis.console = { log() {}, info() {}, warn() {}, error() {}, debug() {} };',
  },
});
```

Code in the bundle must not use `fetch`, `URL`, `TextEncoder`, `structuredClone`, timers or `process`.
The `zodEnglishOnly` plugin in `packages/swift/scripts/build-bridge.mjs` drops zod's non-English messages
to keep the bundle small (the bundled `json-render-bridge.js` is about 340 KB). Add the file to the app
target and name the catalog in Swift:

```swift
extension JSONRenderBridge.Catalog {
    static let database: Self = "database"
}

let url = Bundle.main.url(forResource: "database-bridge", withExtension: "js")!
let bridge = try JSONRenderBridge(script: String(contentsOf: url, encoding: .utf8), sourceURL: url)
let system = try await bridge.systemPrompt(catalog: .database)
let report = try await bridge.validateSpec(spec, catalog: .database)
```

`systemPrompt`, `catalogManifest`, `jsonSchema`, `validateSpec` and `autoFixSpec` all take the custom
catalog; validation follows the element fields (`on`, `watch`, `repeat`) its schema declares. Render
its component types with `.jsonRenderComponent` / `.jsonRenderRegistry`.

### Actions

| Action | Behavior |
|---|---|
| `setState` / `pushState` / `removeState` | Built in. `pushState` also supports `clearStatePath` and `"$id"` tokens. |
| `resetForm` | With no params, restores `initialState` and clears validation. With `statePath`, writes `value` (or the initial value) at that path and clears validation under it. |
| `submit` | Validates every visible field that has `checks`. With screen semantics, only those in its scope: the screen it runs from (the presented `Sheet`, pushed screen, `Tab` or split-view column it is in), else everything, so a spec without navigation validates every visible field (a `Form` is no scope of its own); never a field on another screen or in a tab that isn't shown; `scope` names an element (a `Form` included) instead. Without screen semantics `scope` is an ordinary param. If any fail, errors appear and dispatch stops. Otherwise the host `submit` handler runs with the resolved params. |
| `showAlert` / `openURL` | Built in, and hosts can override them by registering a handler with the same name. |
| `push` / `pop` / `popToRoot` / `selectTab` / `present` / `dismiss` | With screen semantics: validated writes to the navigation state (a stack's `path`, a tab view's `selection`, a sheet's `isPresented`/`item`). `push`, `pop`, `popToRoot` and `selectTab` act on the stack or tab view they name, else the nearest one; `present` names its sheet; `dismiss` closes the sheet it names, else the sheet or pushed screen the element is on. Hosts can intercept them by name and perform them with `session.navigate(_:params:)`. Without screen semantics they are ordinary host actions whose handlers get their params unchanged. See the docs' Navigation and Presentation page. |
| anything else | Host handler if registered. Otherwise it is logged (`os.Logger`, subsystem `JSONRenderSwiftUI`) and ignored. |

A session has screen semantics once a `JSONRenderView` renders it with `ComponentRegistry.screen`
(any registry whose `hasScreenSemantics` is `true`), or from the start with
`FormSession(spec:screenSemantics: true)`, and keeps them. A session rendered only with
`ComponentRegistry.standard` treats the navigation names and `submit`'s `scope` as plain forms always
have.

`openURL` uses `session.urlOpener` if set, else the SwiftUI environment's `openURL` (once a
`JSONRenderView` has rendered), else the system (`UIApplication` / `NSWorkspace`).
`session.runningActions` lists an action until every concurrent run of it has finished.

Params are resolved against live state, so in a binding array later actions see earlier writes. A chain
stops when `submit` fails validation, a confirmation is cancelled, a handler throws without `onError`, or
(for a chain from a repeat item) the item was removed or replaced by anything but the chain's own action.
`confirm`
shows a confirmation alert (`variant: "danger"` makes the confirm button destructive). `onSuccess` and
`onError` support `{ "set": {...} }` (including `"$error.message"`) and `{ "action", "params" }`.
`watch` bindings fire when a watched pointer changes (including through `resetForm`), for mounted
(visible) elements only. Each element runs one chain at a time: a newer change cancels the older chain,
and a chain stops after any suspension once its element is removed or hidden, or a new root is loaded.

### Validation UX

A field is an element with `checks` and a `$bindState` value prop (`value`, `isOn` or `selection`).
Validation state is keyed by the bound pointer.

- `validateOn` defaults to `"submit"`. `"blur"` runs when a text field loses focus; other controls count
  each committed change as a blur. `"change"` runs on every value change.
- Once a field has been validated, it re-validates on every state change. Errors clear as soon as the
  input is fixed, and cross-field checks such as `matches` stay current.
- Hidden fields are skipped. The first error shows as a red caption under the control.

## PDF documents (`JSONRenderPDF`)

A second product renders specs built from the PDF catalog (Document, Page, View, Row, Column,
Heading, Text, Image, Link, Table, List, Divider, Spacer, PageNumber, whose definitions come from
`@json-render/react-pdf`'s standard catalog), plus
fillable form fields and [charts](#charts), to PDF natively. It uses Core Text for measurement and drawing, a Core Graphics PDF context for output, and
PDFKit for the preview. It runs on iOS 26 and macOS 26.

```swift
import JSONRenderPDF

let renderer = PDFRenderer(options: .init(
    state: ["customer": "Ada"],          // shallowly overrides spec.state keys
    imageLoader: .default,               // http(s) + data: only; failures draw a placeholder
    maxPages: 500                        // longer documents are truncated (see renderResult)
))
let data: Data = try await renderer.render(spec)
let document: PDFDocument = try await renderer.document(for: spec)
let result = try await renderer.renderResult(spec)   // data, pageCount, warnings, isTruncated

JSONRenderPDFView(spec: spec)            // PDFKit preview; re-renders when `spec` changes
    .onPDFRender { result in lastPDF = try? result.get() }

// Prompting and validation use the PDF catalog through the bridge:
let system = try await bridge.systemPrompt(catalog: .pdf)
let report = try await bridge.validateSpec(spec, catalog: .pdf)
```

| API | Notes |
|---|---|
| `PDFRenderer(options:)` | `render(_:) -> Data` and `document(for:) -> PDFDocument`. The pipeline is resolve → load images → measure → paginate → draw. Pagination finishes before drawing, so `PageNumber` knows the total. `PDFRenderer.componentTypes` lists the supported types. |
| `PDFRenderer.Options` | `state`, `imageLoader`, `imageTimeout` (default 10 s), `imageLimits`, `maxPages` (default 500). |
| `PDFRenderResult` / `PDFRenderWarning` | From `renderResult(_:)`: what was dropped (nesting deeper than 32 levels, more than 20,000 elements), clipped, truncated at `maxPages`, or replaced by an image placeholder. |
| `PDFImageLoader` | `.default` (= `.http()`: streamed `http(s)` and `data:` URLs, 10 MB each), `.files(in: directory)` (opt-in local files inside one directory), `.placeholders` (no loading, deterministic), or `PDFImageLoader { source in Data }`. `loader.fallback(.default)` tries a custom loader first and falls back to another. The default never reads local files. A thrown error, undecodable bytes, a timeout or an exceeded budget draws a grey placeholder box; rendering never fails because of an image. Loaders should honour cancellation; the deadline does not wait for them. |
| `PDFImageLimits` | Bytes per image (10 MB) and per document (50 MB), decoded pixels per image (40 MP), concurrent loads (4), and the longest side images are downsampled to before drawing (2048 px). |
| `JSONRenderPDFView(spec:options:id:)` | SwiftUI preview. It keeps the last good document and the current page while a new render runs. It re-renders when the spec, `options.state`, timeout, limits or page cap change; pass `id` for changes it can't compare, such as a new loader. Debouncing streamed updates is up to the host. |
| `JSONRenderBridge.Catalog` | `.swiftui` (default), `.screen`, `.pdf` or a [custom catalog](#custom-catalogs), accepted by `systemPrompt`, `catalogManifest`, `jsonSchema`, `validateSpec` and `autoFixSpec`. |

Rendering checks for task cancellation between stages and pages and throws `CancellationError`.
Numeric props are clamped to finite ranges (negative lengths become 0, and page margins leave at least
a third of the page). Partial (streaming) specs render without throwing. Missing children, unknown types and cycles are
skipped, and an empty spec gives one blank A4 page. Document `title`, `author` and `subject` become PDF
metadata. `Link` produces URL annotations.

### Fillable forms

`FieldSet`, `TextInput`, `Checkbox`, `RadioGroup`, `Select` and `ListBox` produce real AcroForm fields
that Preview, PDFKit's `PDFView` and Acrobat can fill. Labels are drawn as static text above the widget
(placeholders as a grey hint next to the label), each field's label and widget move between pages
together, and widgets never split. Field names are the enclosing `FieldSet` names and the field name
joined with "."; a repeated full name gets `#2`, `#3`…

```swift
let result = try await PDFRenderer().renderResult(spec)
result.formFields      // [PDFFormFieldInfo]: name, type, value, pointer, options, flags…

// Later, with a PDF the user filled in (PDFView, Preview, Acrobat…):
let reader = try PDFFormReader(data: filledPDF)
let values = reader.values(for: result.formFields)         // validated: [name: JSONValue]
for update in PDFFormReader.stateUpdates(values, fields: result.formFields) {
    session.store.set(update.value, at: update.pointer)      // fields bound with $state/$bindState/$bindItem
}
```

| API | Notes |
|---|---|
| `PDFRenderResult.formFields` | `PDFFormFieldInfo` per field, in document order: fully qualified `name`, `type` (`PDFFormFieldType`), the written `value` (string, bool or `[String]`), the bound state `pointer`, `options` (`PDFFormOption` label/value), `isRequired`, `isReadOnly`, `allowsMultipleSelection`, `isEditable`, `maxLength`, `exportValue`. |
| `PDFFormReader(data:)` | Reads a filled PDF: text → string, checkbox → bool, radio/select → export value, multi-select list → `[String]`. `values(for:)` keeps only known fields whose stored value has the expected PDF type: text strings (cut to `maxLength`), a checkbox on with its own export state or off, radio/choice tokens that are options (a list with any unknown token is dropped whole). Invalid values are dropped, never turned into clearing updates. `values()` returns everything raw. `stateUpdates(_:fields:)` pairs values with their bound pointers. The PDF is untrusted: traversal shares one 200,000-operation budget (nodes, kid entries, annotations), depth 32, strings 100,000 characters. |

How the form is written: the page content (labels, field frames) is drawn by Core Graphics as usual, and
the form is then appended to that PDF as an **incremental update** by a small writer in this package. It
holds the catalog `/AcroForm` (`/Fields`, `/NeedAppearances true`, `/DR` with Helvetica and ZapfDingbats,
`/DA`), a field tree with FieldSets as non-terminal fields, one parent field per radio group with a widget
kid per option, field flags, `/MaxLen`, `/Q`, `/Opt` export/label pairs, `/MK`, and appearance streams
for every widget (check marks, radio dots, current text/choice values). Button appearance states are
named after export values, except that the reserved `Off` (and duplicates) get unique names such as
`Off_1`; the reader maps them back. `formFields` lists exactly the fields written (not those cut by
`maxPages`, nor a RadioGroup without options). PDFKit's own
`dataRepresentation()` writes widgets without the `/AcroForm` root and radio parents, which is why it is
not used for writing. Output passes `qpdf --check`. On iOS, Core Graphics can leave an unused object
marked in use at offset 0 when it embeds CJK fonts; the renderer frees such slots (only when nothing
references them) in its incremental update, also for documents without fields.

Viewer notes: PDFKit (and so Preview) draws list boxes itself without scrolling, so a list's font size
is reduced until every option fits its box. When PDFKit saves an edited form it rewrites the field tree in its own way. Button states may end up
as strings in `/V` on the widgets, radio flags may move to the kid widgets, and names may be flattened
to full dotted names; `PDFFormReader` reads all of these as well as the standard form. PDFKit before
iOS/macOS 27 drops multi-select list values when it saves, and its text extraction inserts spaces
between tightly kerned letters (the drawn text is unaffected). PDFKit draws choice widgets itself and
highlights only one selected row, so a multi-select list with several preselected values shows none
highlighted there; the PDF still carries every selection (`/V` array, `/I` indices and a highlighted
appearance stream used by other viewers), and `PDFFormReader` returns them all.

### Text layout

The renderer uses its own text model rather than Core Text's defaults:

- **Metrics.** Glyph advances and pair kerning come from the Adobe Helvetica AFM metrics
  (`Resources/helvetica-metrics.json`). The line box is 1.1 × font size (or `lineHeight` × size), with
  the baseline at 0.9 × size (an ascent of 900 and a descent of −200 units).
- **Line breaking.** Paragraphs split at newlines, words split into en-US Liang syllables
  (`Resources/hyphenation-en-us.json`), and Knuth & Plass decides the breaks. Tests check the line
  breaks and hyphenation of the example documents against the reference renders in
  `fixtures/pdf/reference`.
- **Component styling.** Heading sizes and margins, table padding and colours, list markers, divider and
  spacer defaults and `Link` styling follow the catalog's component definitions; emoji are stripped.
- **`repeat`.** `repeat`, `$item`, `$index` and `$bindItem` resolve through the shared runtime and are
  checked against fixtures generated from core (`fixtures/parity/repeat.json`).

Pagination:

- Text splits between lines.
- Rows (and each visual line of a wrapped Row) move to the next page whole when they fit on one; taller
  rows split every child at the same cut.
- Views, Columns and Lists move whole only when they are at most a third of the page tall. Taller ones
  flow, splitting between children; moving every View that fits left pages nearly blank.
- Tables split only between rows and repeat their header row on each continuation page. A row taller
  than a page is split across pages under the repeated header.
- Every page makes progress. Unsplittable oversized content is clipped (images are scaled) and
  reported as a `contentClipped` warning.
- A Column with a definite height (the page area, or a container stretched by its Row) gives extra
  space to `flex` children and applies `justifyContent`.
- `PageNumber` is a page footer: it is drawn on every page inside the bottom margin, wherever it sits
  in the element tree, and takes no flow space. `align` is relative to the content width. If the bottom
  margin is too small, the footer reserve grows so the number never overlaps content. Only the first
  `{pageNumber}` / `{totalPages}` is replaced, with real totals.

Other layout rules:

- **Natural heights.** Content that overflows a page is never shrunk to fit; the page breaks before it.
- **Narrow boxes.** Text in a box narrower than half a point is not drawn, and text is clipped to its
  box.
- **Overflowing lines.** Knuth & Plass may pick a line up to its shrink limit; that line's spaces are
  narrowed evenly.
- **Fonts.** Core Text's Helvetica outlines are embedded as a subset. Characters outside WinAnsi fall
  back to Core Text fonts instead of rendering as missing glyphs.
- **Long words.** A word wider than its box is cut to fit.
- **No orphan/widow control.** A paragraph may leave a single line at the bottom of a page.
- **Images.** Images load through the injectable loader, and their natural pixel size is used as points.

Regenerate the metric and pattern resources from a pnpm install with
`node scripts/gen-helvetica-metrics.cjs <pdfkit>` and
`node scripts/gen-hyphenation-patterns.cjs <hyphen>`.
Screenshots of each fixture's first page (and first continuation page) are in `docs/screenshots/pdf/`.
Regenerate them with
`JSONRENDER_PDF_SCREENSHOTS=1 xcrun swift test --filter PDFScreenshots` and compare them with
`fixtures/pdf/reference/*.png`.

## Charts

`BarChart`, `LineChart` and `AreaChart` are in the forms, screen and PDF catalogs with the same props: `data` (an array of
objects, usually `{ "$state": "/sales" }`, or an object with a `data` array), `xKey`, `yKey`,
`aggregate` (`sum`, `count`, `avg`), `color` (hex), `height` (default 300, at least 200) and `title`.
`PieChart` takes `data`, `nameKey`, `valueKey`, `aggregate`, `donut`, `colors` (hex list, used in
turn), `legend` (default true), `height` and `title`.

SwiftUI bar, line, area and pie annotations accept optional `valueLabelColor` and
`valueLabelBackground` hex props. The former sets formatted-value text; the latter
adds a compact rounded background, useful when chart bounds fit a label inside a
mark. Both are opt-in; omitted props retain inherited text and transparent labels.
They do not change mark colors, values, domains, animation identity or `$datum`.
PDF rendering currently ignores these two SwiftUI presentation props.

`ChartData` does the data processing for both renderers. Without `aggregate`, each record is one point
in order, and records whose `yKey` is not a number or numeric string are skipped. With `aggregate`,
records are grouped by `xKey` and sorted by key; `count` plots the value as `count`. When the first
record's `xKey` is an ISO date, dates are labelled `MMM dd` (`Mar 05`, en-US) from the day as written,
and aggregation groups by day.

`PieChartData` makes the slices: records with a positive value, in order (or, with `aggregate`,
groups by the name as written, sorted: `sum`/`avg` of the positive values, `count` of all records), unnamed ones labelled `Segment N`, with fractions from an
overflow-safe total and rounded percentages. `ChartColors` holds the hex parser and the default
five-color palette, so both renderers color slices identically.

- **SwiftUI**: Swift Charts. Bars have rounded corners; the line is monotone, 2 pt, with no point
  markers; an area adds a 25% fill down to zero under that line. Horizontal gridlines with value
  labels, one label per category, the app's tint unless `color` is set, and "No data available" when
  there is nothing to plot. Pies are `SectorMark`s from 12 o'clock clockwise (`donut` cuts out the
  middle half) with legend rows (swatch, name, percentage) below.
- **PDF**: Core Graphics and Core Text, in the same style. The title, plot and legend are kept
  together and move to the next page whole; a chart taller than the page gets a shorter plot (at
  least 120 pt, or 40 pt to stay under a long title), and legend rows that still do not fit continue
  on the next pages.
  Category labels are thinned when they would overlap, and legend names wrap within the chart's
  width. Tests can inspect the drawn `chart` (plot area or pie circle), `chartBar`, `chartPoint`,
  `chartArea` and `chartSlice` items; legend swatches are `box`es keyed `<key>#legend<n>`.

## Semantics notes

- Absent values (JS `undefined`) are `Optional<JSONValue>.none`. JSON `null` is `.null`.
- `eq`/`neq`/`matches` use JS `===`. Strings compare by UTF-16 code units (so `"é"` ≠ `"e\u0301"`), and
  so does `JSONValue` equality and state change detection. Arrays and objects are equal only when both
  sides read the same state location (`{"$state": "/a", "eq": {"$state": "/a"}}`), matching core's
  reference equality; distinct containers never compare equal, even if they look alike. Object keys are
  stored in a Swift `Dictionary`, so keys differing only by Unicode normalization collide.
- Strings use UTF-16 lengths and ordering, as in JS. Template and label stringification follows JS
  `String(value)`.
- `url` approximates the WHATWG URL parser, including `file:` hosts, without IDNA.
- `pattern` translates the JavaScript regex language to ICU. `\d \w \s \b` (and negations) use JS's
  ASCII and JS-whitespace definitions. `.` excludes only JS line terminators, and `$` matches only at the
  end of input. Annex B literals (`\a`, `\p{…}`, lone `{`, `[]`, `[^]`) behave as in JS. Syntax JS
  rejects (`(?i)`, `(?>…)`, `a*+`) fails the check. Remaining differences: matching is by code point, not
  UTF-16 unit, so an astral character is one `.`; ICU only supports bounded look-behind; and
  back-references to missing groups fail the check.
- Zone-less date-times (`2026-03-08T09:15`) are local wall-clock times built through `Calendar`. A time
  in a spring-forward gap moves to the next valid time; an ambiguous fall-back time takes the first
  occurrence.
- Repeat scope: `Expressions.resolve(_:state:scope:)`, `Visibility.evaluate(_:state:scope:)`,
  `Expressions.bindings(in:scope:)` and `resolveActionParam(_:state:scope:)` take a `RepeatScope`
  (item, index, base path). Elements expose `repeat` as a `RepeatConfig`. Both renderers expand
  `repeat`. `JSONRenderView` identifies each item by its `repeat.key` (or index), so rows, unbound
  values, per-row validation, watchers and `$bindItem` bindings follow the item through inserts,
  removals and reorders, and splits a repeat element's `visible` into a gate and an item filter
  (core `splitRepeatVisibility`, checked against `fixtures/parity/repeat-ui.json`). Outside a
  scope, `$item`, `$index` and `$bindItem` resolve to absent, as in core. `$computed` and `slots` are not supported.

## Tests

```sh
# Every test target (forms + PDF):
xcodebuild -scheme JSONRender-Package \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' test
# or, on the host Mac:
xcrun swift test
```

On the iOS 26.2 simulator runtime, JavaScriptCore intermittently crashes the test host
(`JSRopeString::resolveToBuffer` under `RegExp` construction in `evaluateScript`), in both test bundles.
A minimal host with no package code reproduces it, so it is a simulator runtime bug; it has not been
seen on iOS 27 or macOS. All bridges already share one serial queue and one `JSVirtualMachine`;
confining JavaScriptCore to the main thread was tried and crashes the same way (on the main thread), so
the bridge keeps its queue. Disabling the concurrent JIT makes the package suite pass reliably in
practice:
`TEST_RUNNER_JSC_useConcurrentJIT=false xcodebuild … test`.

The suites cover JS semantics, pointers and state, expressions, visibility, validation, actions and the
submit flow, spec updates and streaming merges, fixture spec decoding, the JSC bridge (system prompt,
manifest, user prompt, validate/autofix, error surfacing, a custom catalog from `fixtures/bridge`), and chunk-by-chunk JSONL streaming. `ChartData` and `PieChartData` are tested against `fixtures/charts`, and pies are rendered and checked pixel by pixel. There is
also a render smoke test for every fixture and chart fixture, every streaming prefix and malformed specs, plus every
case in `fixtures/parity`. The PDF suites cover every fixture rendering inside page bounds, text
extraction through `PDFDocument.string`, page counts and page numbers, repeat rows, table header
repetition, image loading and placeholders, link annotations, line breaks and hyphenation against reference renders,
partial and streaming specs, charts (bars, points, area fills, pie slice angles, donuts and legends, labels, keeping a chart on one page, rows), the PDF catalog through the bridge, the preview view, and fillable forms (fields checked against `fixtures/parity/pdf-form-fields.json`, AcroForm
dictionaries, `qpdf --check` on macOS when qpdf is installed, a PDFKit fill-and-save round trip through
`PDFFormReader`, field pagination and duplicate names). Fixtures are
read from the repo through `#filePath`.
