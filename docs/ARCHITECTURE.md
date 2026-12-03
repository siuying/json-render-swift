# json-render for Swift: architecture

json-render-swift renders json-render specs (the flat element-map format of `@json-render/core`) as native SwiftUI
forms, charts and multi-screen apps, and as PDF documents. A model generates a spec as a stream of JSONL patches
against a catalog's system prompt; the SDK compiles the stream, runs the spec's state, expressions, validation,
actions and navigation natively, and renders it.

This document is the contract between the TypeScript package, the Swift SDK and the demo app. It describes current
behaviour, one section per subsystem. Related documents:

- `docs/PDF.md`: the PDF renderer's contract; `docs/PDF-FORMS.md`: fillable PDF forms.
- `docs/research.md`: background research. Upstream checkout (read-only reference): `/Volumes/External/Developer/json-render`.
- `apps/docs`: the documentation site (`pnpm docs:dev`, `pnpm docs:build`).

Contents: [Overview](#overview) · [Spec model](#spec-model) · [Expressions and visibility](#expressions-and-visibility) ·
[Render plan and limits](#render-plan-and-limits) · [Instance identity and lifetimes](#instance-identity-and-lifetimes) ·
[State store and merge](#state-store-and-merge) · [Actions and chains](#actions-and-chains) ·
[Validation](#validation) · [Navigation](#navigation) · [Catalogs, registries and the renderer contract](#catalogs-registries-and-the-renderer-contract) ·
[JS bridge API](#js-bridge-api-globalthisjsonrenderbridge) · [PDF](#pdf) · [Testing](#testing) · [Demo app](#demo-app-iosformdemo)

## Overview

### Packages

| Path | Contents |
|---|---|
| `package.json`, `pnpm-workspace.yaml` | pnpm workspace root (Node >= 24, pnpm 11) |
| `packages/swift` | `@json-render/swift` (TypeScript): catalogs, prompts, spec validation, the JavaScriptCore bridge bundle, the contract generator |
| `swift/JSONRender` | Swift package (iOS 26, macOS 26, Swift 6 language mode): libraries `JSONRenderSwiftUI` (runtime, SwiftUI renderer, bridge) and `JSONRenderPDF` (native PDF renderer, depends on `JSONRenderSwiftUI`) |
| `ios/` | demo app `FormDemo`; XcodeGen `project.yml` generates `FormDemo.xcodeproj` |
| `apps/docs` | documentation site (Astro + Starlight) |
| `fixtures/` | fixtures shared by the TS and Swift tests (below) |
| `docs/` | this contract, the PDF contracts, research, the checked-in sample system prompts |

`packages/swift`:

| File | Contents |
|---|---|
| `src/schema.ts` | `defineSchema(...)` for the forms spec, the forms prompt template and rules |
| `src/catalog.ts` | forms component and action definitions (zod v4) |
| `src/charts.ts` | chart component definitions, shared by both SwiftUI catalogs |
| `src/screen-catalog.ts` | `swiftui-screen` components (composes the forms and chart definitions) |
| `src/screen-style.ts` | style tokens and the modifier props every screen component accepts |
| `src/screen-schema.ts` | screen prompt template, rules and JSONL example |
| `src/screen-navigation.ts` | app-structure components (stack, tabs, split view, sheet, toolbar, menu) and the screen actions |
| `src/navigation-validate.ts` | navigation warnings (code `navigation`) for the screen catalog |
| `src/interaction-validate.ts` | context menu, swipe action and long press placement (code `interaction`) for the screen catalog |
| `src/prompt-sections.ts`, `src/prompt-format.ts` | prompt sections and prop formatting shared by the templates |
| `src/pdf.ts`, `src/pdf-forms.ts`, `src/pdf-forms-validate.ts` | PDF schema and catalog (upstream `@json-render/react-pdf` definitions) and its form-field checks |
| `src/validate.ts` | catalog-generic spec validation and autofix; lists every issue `code` |
| `src/contract.ts`, `src/contract-swift.ts` | the native renderer contract of the catalogs, and its Swift rendering |
| `src/bridge.ts` | `installBridge()`, exported as `@json-render/swift/bridge` |
| `src/bridge-entry.ts` | entry of the shipped bundle: `installBridge()` with the built-in catalogs |
| `src/index.ts` | public exports (schemas, catalogs, prompt helpers, PDF catalog) |
| `scripts/build-bridge.mjs` | esbuild IIFE `dist/json-render-bridge.js`, copied to `swift/JSONRender/Sources/JSONRenderSwiftUI/Resources/json-render-bridge.js` (checked in); also bundles `test/fixtures/test-catalog-bridge.ts` into `fixtures/bridge/test-catalog-bridge.js` |
| `scripts/gen-parity-fixtures.ts` | runs `@json-render/core` over cases and writes `fixtures/parity/*.json` (`pnpm gen:fixtures`) |
| `scripts/gen-system-prompt.ts` | writes `docs/system-prompt*.sample.txt` for the forms, screen and PDF catalogs (`gen:prompt`) |
| `scripts/gen-swift-contract.ts` | writes `swift/JSONRender/Tests/JSONRenderSwiftUITests/Generated/CatalogContract.generated.swift` (`pnpm gen:contract`; `--check` fails when it is stale) |
| `scripts/extract-pdf-examples.ts`, `render-pdf-references.ts`, `gen-pdf-stream.ts` | PDF fixture tooling (`docs/PDF.md`) |
| `test/` | vitest suite |

`fixtures/`:

| Path | Contents |
|---|---|
| `specs/*.json`, `*.jsonl` | hand-authored form specs; the demo app bundles them as offline examples |
| `screens/*.json`, `*.jsonl` | hand-authored `swiftui-screen` specs, validated by the TS tests and rendered by the Swift tests; the demo app bundles them as the Screens mode's offline examples |
| `charts/*.json` | chart specs rendered by the SwiftUI and PDF chart tests |
| `parity/*.json` | generated: expected results from `@json-render/core` |
| `pdf/*.json`, `pdf/reference/` | PDF specs and upstream reference renders |
| `bridge/test-catalog-bridge.js` | generated: a bridge with an extra `test` catalog, for the Swift tests |
| `benchmarks/` | layout benchmark specs (`alternating-stacks.json`) |

### How a spec flows

```mermaid
flowchart LR
  H["host app"] -- "prompt, current spec, state" --> B["JSONRenderBridge (JavaScriptCore): systemPrompt, buildUserPrompt"]
  B -- "system + user prompt" --> M["LLM"]
  M -- "JSONL patches" --> C["SpecStreamCompiler (core, in JavaScriptCore)"]
  C -- "Spec after each chunk" --> S["FormSession: StateStore, RenderPlan, lifetimes, validation, actions"]
  C -.->|"optional"| V["validateSpec / autoFixSpec (catalog + zod, in JavaScriptCore)"]
  S --> R["JSONRenderView + ComponentRegistry"]
  C -- "Spec" --> P["PDFRenderer / JSONRenderPDFView"]
  R -- "user input, events" --> S
```

The host asks the bridge for the catalog's system prompt and for a user prompt (with the current spec and state for
edits), sends both to a model, and pushes the streamed text into a `SpecStreamCompiler`. Each push yields the spec so
far; the host assigns it to `FormSession.spec`, which merges streamed state, re-plans and reconciles, and the
`JSONRenderView` showing the session re-renders. A PDF spec goes to `PDFRenderer` (or `JSONRenderPDFView`) instead.

### Division of responsibility: JS vs Swift

| Concern | Where | Why |
|---|---|---|
| Catalog / schema definition, system prompt, user prompt (edit mode) | TS, bundled into JavaScriptCore | `@json-render/core` `catalog.prompt()` / `buildUserPrompt()` verbatim |
| JSONL patch stream compilation | JS bundle (`createSpecStreamCompiler`) | core's exact semantics |
| Spec structural validation and autofix, catalog (zod) validation | JS bundle | core + zod |
| Rendering, state store, expression resolution, visibility, field validation, actions, navigation | native Swift | hot path on every keystroke; synchronous and observable |

Native runtime semantics match `@json-render/core`. Parity fixtures generated from core (`fixtures/parity/*.json`)
are asserted in the Swift tests.

### Swift SDK at a glance

- `Spec`, `Element`, `JSONValue` (`null | bool | number | string | array | object`) models.
- `JSONRenderBridge`: an actor over JavaScriptCore (see [JS bridge API](#js-bridge-api-globalthisjsonrenderbridge)).
- `FormSession` (alias `JSONRenderSession`): the runtime of one rendered spec, form or whole app: `StateStore`,
  render plan, lifetimes, validation, `ActionDispatcher`, navigation.
- `JSONRenderView(session:)` with a `ComponentRegistry` (`.standard` for forms, `.screen` for screens); hosts override
  or add components by type name.
- `PDFRenderer`, `JSONRenderPDFView` (`JSONRenderPDF`).

### Toolchain

Xcode 27 (`xcodebuild`, `xcrun swift`). The `swift` on `PATH` may be a swiftly toolchain that breaks the package build:
use `xcrun swift` / `xcodebuild` so the Xcode SDK is used. iOS simulator runtimes: iOS 26.2 and 27.0. esbuild, tsup,
tsx and vitest are devDependencies of `packages/swift`. The demo project is generated with XcodeGen. `pnpm test` runs
`build-bridge.mjs --check`, `gen-swift-contract.ts --check`, then vitest.

## Spec model

A spec is a flat element map plus optional initial state, exactly as in `@json-render/core`. A model streams it as
JSONL, one RFC 6902 patch per line.

```json
{
  "root": "form",
  "elements": {
    "form": { "type": "Form", "props": { "title": "Sign up" }, "children": ["account", "submit"] },
    "account": { "type": "Section", "props": { "header": "Account" }, "children": ["email"] },
    "email": {
      "type": "TextField",
      "props": {
        "label": "Email", "placeholder": "you@example.com", "keyboard": "email",
        "value": { "$bindState": "/form/email" },
        "checks": [ { "type": "required", "message": "Email is required" },
                    { "type": "email", "message": "Enter a valid email" } ],
        "validateOn": "blur"
      },
      "children": []
    },
    "submit": { "type": "Button", "props": { "label": "Create account", "style": "borderedProminent" },
                "on": { "press": { "action": "submit", "params": { "data": { "$state": "/form" } } } },
                "children": [] }
  },
  "state": { "form": { "email": "" } }
}
```

Element fields: `type`, `props`, `children` (element keys), and optional `visible`, `on`, `watch`, `repeat`.

- `repeat: { statePath, key? }` renders the element's children once per item of a state array (see
  [Repeat](#repeat)). The SwiftUI and PDF renderers both expand it. The screen and PDF schemas declare it;
  the forms schema doesn't (its prompt never mentions it, and its validator warns about item-scope expressions).
- `slots` is parsed and ignored.
- The TS schemas declare `state`, `on`, `visible` and `watch` (and `repeat` where supported), so zod validation never
  strips them.

Swift `Spec` is a tolerant parsed view over the raw document, so partially streamed specs decode: `root` is `nil`
until the stream provides a non-empty one, element entries that are not objects are skipped, `state` is kept only
when it is an object, and the raw document is preserved in `json` (fields the SDK doesn't model survive a round trip).
Missing child keys render nothing.

Each `Spec` computes a 128-bit `digest` of its document once, when it is made, in time linear in the document: two
64-bit `Hasher` values (SipHash, seeded per process) accumulated independently under their own salts, each object's
members combined order-independently by a wrapping sum of salted member hashes, with nothing shared between the
halves (not even a per-object aggregate). Modelling the salted hashes as independent random functions, two different
documents collide with probability about 2^-128, and the per-process seed keeps a spec author from choosing a
collision. It is not a cryptographic digest. `FormSession.spec`'s setter compares digests only (a hand-written
observation setter: the generated one would compare specs structurally), so assigning a spec with the same document
(the same value, or the same JSON decoded again) is no change. `Spec ==` compares digests and then documents.

## Expressions and visibility

Expressions may appear in props, action params and check args. The native resolver ports core's
`resolvePropValue`, `resolveElementProps`, `resolveBindings` and `resolveActionParam`:

- `{ "$state": "/ptr" }` reads (RFC 6901 JSON Pointer, core `getByPath` semantics).
- `{ "$bindState": "/ptr" }` reads and gives inputs a two-way write path.
- `{ "$cond": <VisibilityCondition>, "$then": x, "$else": y }`.
- `{ "$template": "Hello ${/form/name}" }`. Bare names (`${name}`) read the current repeat item first, then
  `/<name>` in state. Confirmation titles and messages use core's `interpolateString` (`${path}` read verbatim as a
  pointer).
- `{ "$item": "field" }`, `{ "$index": true }`, `{ "$bindItem": "field" }` resolve inside a `repeat` scope
  (`RepeatScope`: item, index, base path) and to absent outside one, as in core. In action params inside a repeat,
  `$item` resolves to the field's absolute state pointer (for `setState`/`removeState`) and `$index` to the index.
  Parity-tested with `fixtures/parity/repeat.json` and `repeat-ui.json`.
- `$computed` is not supported: it resolves to absent and never crashes.

Visibility ports core's `evaluateVisibility`. `visible` is a boolean, `{ "$state": ptr, eq|neq|gt|gte|lt|lte, not? }`
(also with `$item` or `$index` in place of `$state`), an array (implicit AND), `{ "$and": [...] }` or
`{ "$or": [...] }`, with core's truthiness when no operator is given. A malformed condition (one that makes core throw)
is hidden. An element hidden by its own or an ancestor's `visible` takes no part in validation, `submit` or `watch`.

## Render plan and limits

### Render limits

`FormSession.renderLimits` (`RenderLimits`) is the single source of the limits; rendering, validation, `submit` and
`watch` cover only the elements within them:

| Limit | Default | Meaning |
|---|---|---|
| `maxDepth` | 16 | levels that render, the root's included |
| `maxElements` | 10,000 | element instances counted depth-first from the root, hidden ones included, an element once per place it appears; the same number bounds child references that render nothing (repeated, missing or cyclic keys) |
| `maxNestedFrames` | 8 | `frame` and `aspectRatio` style modifiers applied along one path (screen registry), an element with both counting once; one nested deeper is ignored and logged at debug level in DEBUG builds |
| `maxCascadeRuns` | 1,000 | watcher runs one cascade may start in total (see [Watchers](#watchers)) |

The first three are traversal ceilings; `maxCascadeRuns` bounds work. All are normalized on every write (`maxDepth`,
`maxElements` and `maxCascadeRuns` at least 1, `maxNestedFrames` at least 0), so they can't be switched off; a host
that trusts its specs raises them. Set them with `FormSession(renderLimits:)` or assign `session.renderLimits`; a
change re-plans and reconciles like a spec update, except that a change of `maxCascadeRuns` alone re-plans nothing
(`RenderLimits.plansLike`) and applies from the next watcher run.
Past a limit the renderer stops descending and draws `RenderLimitPlaceholder` in place of the cut-off children (a
caption in DEBUG builds, nothing in release builds).

The limits bound traversal, not layout time. Deeply nested alternating `HStack`/`VStack` lays out slowly on the iOS
26.2 simulator (roughly doubling per level), while iOS 27.0 and macOS stay roughly linear.
`fixtures/benchmarks/alternating-stacks.json` and the opt-in `LayoutDepthBenchmark` (`JSONRENDER_BENCHMARK=1`;
`TEST_RUNNER_JSONRENDER_BENCHMARK=1` with xcodebuild) measure it.

### The plan

`RenderPlan` is built eagerly by the session, per spec, limits, child policy and the state arrays its repeats
expand. It is the only traversal of the element graph: an iterative pre-order walk that stops at `maxElements`
instances or `maxElements` child references that render nothing. The session never recurses through the raw graph.

```mermaid
flowchart LR
  S["spec + RenderLimits + ChildPolicy + repeated arrays"] --> P["RenderPlan"]
  P --> N["PlanNode per container: ElementChildren"]
  P --> V["fields per instance: validateAll, submit, reconcile"]
  P --> W["watchers per element and item"]
  P --> L["LocalValueStore and validation eviction"]
  M["MountResolver: visibility + item filters of instances and ancestors"] --> V
  M --> W
```

The plan lists each instance's planned children and marks instances whose children were cut off. The walk also
indexes instances by key, field instances, the elements watching each pointer (each element once, so the index grows
with pointers per element, not pointers times rows), the watchers of each element, the repeat sources, the `Sheet`
presentations, and the stack entries whose route no destination declares (`RenderPlan.placeholders`).

### Child policy

The walk follows an element's `children` only when its component renders them (`ChildPolicy`, from the registry:
built-ins by their contract's `acceptsChildren`, host components as registered with `acceptsChildren:` (default
`true`), unregistered types never; an unregistered type renders a placeholder). Children of a component that doesn't
render them are not rendered, validated or watched, and don't count against the limits.

Each `JSONRenderView` commits its registry's policy to the session from `onChange(initial:)`/`onAppear` (never during
`body`) through a registration object it holds in `@State`, and withdraws it in `onDisappear`. Deinit is the
backstop; it can run during a view update, so it withdraws on the next main-actor turn. A registration is identified by
a `PolicyRegistrationID` from a counter, never by its address, so a late withdrawal can't withdraw a newer view's
policy.

Reachability is exact per registry: the walk carries, per instance, the committed policies that reach it (all of them
at the root); a child is reached by those of its parent's policies that render the parent's type, and an instance is
planned when at least one policy reaches it along its whole path. With two views whose registries disagree (`X` a leaf
in one, `Y` a leaf in the other), `X`, `Y`, `field` plans no field. Commit and withdrawal both re-plan and reconcile
(validation, values, watchers, container chains) before they return. A withdrawal drops at once what only that view
reached, except that the last view leaving keeps the membership, so values survive the view being shown again. Before
any view commits, the session uses the built-in childless types (`ChildPolicy.builtIn`). A component renders its
children only where its registry does and the plan has a node for its path, so nothing renders that the plan doesn't
cover; a registry overridden below the root changes renderers, not planning.

### Rendering from the plan

The session keeps one `@Observable` `PlanNode` per container instance path; `ElementChildren` renders its node's
children (plus a placeholder when cut), so a container re-renders only when its own planned children change, not when
another container's do or when an item's data changes. Reading the plan observes nothing. `ElementView` is `Equatable`
on plain inputs (key, parent path, item, item scope, item filter), so a container whose list changed re-renders only
rows whose inputs changed. `ElementView` renders nothing for missing keys, hidden elements, items filtered out by
their repeat's `visible`, and reference cycles.

### Cost

A state change compares only the plan's watched pointers and resolves visibility (`MountResolver`, memoized per call)
only for the field and watcher instances involved and their ancestors, so its cost follows the fields and watchers,
not the spec. Watcher dispatch compares the watched pointers, then looks only at the watchers of elements watching a
changed one, working out each element's triggered bindings once. A state change also compares the paths of the stacks
whose path pointer is at, above or below a written pointer (found through the repeat-source index), for the path
revision ([Rendering](#rendering)). Every plan change (spec, limits, child policy,
repeated array) reconciles validation, unbound values, watchers and container chains. Merging the state of a same-root
spec is proportional to the state size, not bounded by the limits (see [State store and merge](#state-store-and-merge)).

### Repeat

A `repeat` element renders once; its children become one plan instance per item (and per child key), in array order,
counted against `maxElements`. The walk never reads past the budget, and a repeat without children never reads its
items.

Item identity (`ItemIdentity`): the value of the item's `repeat.key` field converted like JavaScript `String(value)`
when it is a string, number or boolean (so `1` and `"1"` are the same key); the index otherwise (no `repeat.key`, or
a missing, `null`, object or array field). Items repeating an earlier item's key are told apart by an occurrence
count: every item renders and a warning is logged, but those duplicates follow their order rather than their data when
the array is reordered. Each item's children carry an `ItemScope` (index, base path); the item value is read from the
store at render time, observed per item.

A repeat element outside any repeat splits its `visible` with core's `splitRepeatVisibility`: in an array or `$and`,
the conjuncts that read `$item`/`$index` filter the items and the others gate the element; any other condition that
reads the item scope filters the items entirely. Filtered items stay planned.

A state change re-plans only when it changes a planned item's identity or an expanded array's length: a write inside
item `k` (`/todos/k/...`) checks item `k`'s key only, so typing never re-plans.

A `statePath` (absolute, or `{ "$item": "field" }` relative to the enclosing item) must write every token that reads
as an array index canonically (`0`, `12`). `/groups/01/rows` or `/groups/1st/rows` names an index in an array but a
member in an object, so such a repeat is not supported: it renders and declares nothing, whatever the state (DEBUG
builds log it, and the TS validator reports it as `invalid_repeat`). Source pointers are therefore canonical by
construction; written pointers are canonicalised (`JSONPointer.canonical`: `/groups/0foo` writes `/groups/0`) before
they are compared. Everything that follows an item (unbound values, validation, bindings, events, action, watcher and
container chains) is tied to it by its instance lifetime (next section). `ElementView` re-resolves its scope from the
current plan and renders nothing once its instance is gone. Validation eligibility is plan membership, never which
lazy rows exist.

### Collections and `endReached`

A `List` filters hidden rows itself and gives every row exactly one view (wrapped in the row modifier for tap,
selection and swipe), so SwiftUI creates rows lazily; `Section` children of a `List` contribute their children as rows
under a header. `LazyVStack`, `LazyHStack` and `LazyVGrid` are lazy through the registry's `AnyView` path. `List` rows
are identified by their full `InstancePath`: a `List` flattens its sections' rows, so equal steps in two sections must
not collide.

A `List` row stores as its selection value its item's repeat key value, its index when the item has no key, or its
element key outside a repeat. A `List` resolves `selection` to at most one visible row
(`FormSession.selectedListRow`): exact JSON equality first (`1` is not `"1"`), JS string conversion only when nothing
matches exactly; among several, the row the user tapped (`ListSelectionMemory`), else the first in list order. Rows
are tappable when the list declares `press` or `selection`; `delete` adds a swipe action and `refresh` pull to
refresh (both also offered as accessibility actions).

`endReached` follows the container's last *visible* repeat item row: hidden and filtered rows never count, a trailing
loading or footer row doesn't count, and in a `List` it is the list's own last visible item row, else the last visible
item row of its last `Section` that has one. `EndReachedTrigger` fires when that row appears, or becomes the end while
on screen (it observes the end row's lifetime id, so another lifetime at the same place is a new end). Its condition
includes whether the collection is complete (`FormSession.collectionIsComplete`: the container's node and, in a
`List`, every `Section`'s node, a trailing one included, are uncut). That condition is observed, so a limit change that
completes the list re-arms a last row that stays on screen. The trigger hands the session the end row's lifetime as of
the render that made it the end; the session runs nothing for an ended lifetime or for a row that is not the
container's end now (`FormSession.endRow(of:)`, mirroring the views, so a late callback from a removed or superseded
row is dropped). It runs the chain once per distinct end row lifetime (another item in the same place, or a row in
another section, is another end), row count and container lifetime, never while the collection is incomplete or a
container between it and the row is cut, and supersedes a running chain (`ContainerChain`, stopped when the
container's lifetime ends or the root changes).

## Instance identity and lifetimes

### Instance paths

Every planned instance has a stable identity, `InstancePath`: a scope plus one step (element key, optional
`ItemIdentity`) per level from the root. An element listed by several parents renders once per place, each with its
own path. A path says where an instance renders, not which item it renders for; that is the lifetime's job. The path
doesn't depend on the view tree, so unbound input values, which live in the lifetime instead of view `@State`, survive
any rebuild of the views (a style modifier appearing, a subtree moving between lazy containers, a container recreating
its rows). Everything renders in `InstancePath.Scope.main`; pushed screens get their identity from item steps (see
[Navigation](#navigation)). A new root ends all lifetimes.

### The rule

Specs are untrusted. The rule everything that can act later follows: an edit, binding write, validation mark or action
lands only on the item it was made for, and never after that item is gone. Handles are fail-closed: when the session
can't tie a handle to its item with certainty, the handle is dead.

### The token: `InstanceLifetime`

A lifetime starts the first time a planned `InstancePath` is asked for and gets an `id` from a counter (never reused).
It records the instance's lineage: per enclosing repeat item, an `ItemAnchor` (the item's array as a logical location,
the array's `repeat.key` field and the item's `ItemIdentity`) and the position of every array item on that location
(`ItemPosition`: canonical array pointer, index, key, ambiguous or not). A logical location names arrays from the
state root with each array item by identity (`groups/[g1]/rows`), so an item-relative source keeps its identity when
its parent moves, and `{ "$item": "rows" }` under `g1` and `/groups/0/rows` while `g1` is at index 0 are the same
array (one watcher per row, not two). An array item no planned repeat identifies (`/matrix/0/cells`) is a positional
step.

Every handle holds a lifetime and resolves it when it is used: `ComponentContext` (bindings of every kind, `emit`,
`didFinishEditing`, `field`), the `FormField`s the session issues (`FormField.lifetime`, an id resolved in O(1);
validation records of per-instance fields are keyed by it), `List` row events and the tapped-row memory,
`ActionOrigin` (event, row, container and watcher chains), container chains and `endReached` tokens. Views read
`isLive`, so a view showing an ended lifetime re-renders and picks up a new one. `lifetime(at:)` hands out an already
ended lifetime for an unplanned path that acts as an instance (`actsAsInstance`: inside a repeat item, a stack's route
entries included, or with [screen semantics](#screen-semantics) inside a navigation boundary: a `Sheet`'s content, a
`Tab`, a split-view column), so a view
rendering a removed row, a popped screen, a dismissed sheet or a removed tab once more can't start one.

### When a lifetime ends

A lifetime ends, for good, when

- its path leaves the plan (item removed, element removed or cut off by the limits, a new root);
- a re-plan gives its path another lineage: the repeat re-pointed at another array or key field, an enclosing item
  that is another item now, a changed key;
- an item on its lineage that is or ever was ambiguous during the lifetime may have moved. An item is ambiguous when
  its identity isn't backed by a unique key: identified by index (no usable key, or a positional step), a key another
  planned item of its array shares, or an array the plan only partly looked at (items past the budget could share its
  key). Ambiguity is sticky per lifetime, enclosing items included: once ambiguous, an item stays so for that lifetime
  even if its key becomes unique. Before a state change re-plans, the session compares every array on a live
  lifetime's lineage: a write inside an item or past the end moves nothing; a rewrite of the array (or an ancestor)
  moves every item once the array lost items (which one went can't be told from the values), else every item from the
  first that differs, up to the highest index a lifetime holds. Lifetimes with an ambiguous item at or after the first
  moved index end, with their items' last positions and values from the plan and state before the change;
- an item turns ambiguous in a re-plan after a change that may have moved it (a duplicate key inserted in front shifts
  the occurrence it is identified by);
- a write replaced or cleared its item's slot (`/rows/3` itself, not a pointer inside it), keyed or not, even with the
  same key: as far as the session can tell another item is there now. The exception is an in-place edit by one of the
  item's own handles (a binding to `{ "$bindItem": "" }`, an attached chain writing `{ "$item": "" }`): bindings and
  the state built-ins of an attached chain write as their lifetime (`FormSession.write(as:_:)`), and a slot write by a
  lifetime holding that slot is not a replacement. Only the commits the handle makes itself are its writes: the writer
  is recorded with its commit depth, so a commit a state observer makes while one of them is being notified (one level
  deeper) never inherits it, and an observer replacing the slot replaces the item;
- the stream won its list ([Streamed lists](#streamed-lists-the-stream-wins-lists-it-changes));
- one `StateStore.update` batch holds more than one write that can move or replace items (a write at or above an
  array a live lifetime has an item in, or of one of its slots): the session doesn't attribute such a batch write by
  write; it ends every lifetime with an item in an array those writes touched, or inside one.

A rewritten array is compared with itself where it is now: when its enclosing items are uniquely keyed, the array is
looked up inside the item with the same key in the new state (`ItemPosition.keyField`), so moving a keyed group keeps
its keyless rows; an enclosing item that is gone or no longer unique counts as having moved every item.

```mermaid
flowchart TD
  H["handle used: binding, field, event, chain step"] --> L{"lifetime live?"}
  L -- "no" --> X["nothing: no write, no dispatch, no mark; a chain halts unless its own step ended it"]
  L -- "yes" --> P["resolve the item where the current plan has it"] --> A["act on it"]
  C["state change"] --> M{"moved an item at or before an ambiguous position?"}
  M -- "yes" --> E["end lifetime, record last scope"]
  R["re-plan"] --> I{"same lineage, ambiguous positions unmoved?"}
  I -- "no" --> E
  W["slot write"] --> O{"by a handle of that item?"}
  O -- "no" --> E
  S["same-root spec update"] --> D{"changed the seed of the item's outermost list?"}
  D -- "yes" --> E
```

When a lifetime ends, its unbound values are dropped and every validation record keyed by it is removed.

### Fields and events

A `FormField` outside a repeat and outside a `Sheet` is its element's binding to a pointer: `validate(_:)` and
`fieldDidBlur(_:)` act on that pointer for any such field, even one issued before a new root; views guard their own
callbacks with their lifetime. A field inside a repeat (a pushed screen included: it is an item of its stack's path) or,
with [screen semantics](#screen-semantics), a `Sheet` is per instance, its validation record keyed by its lifetime, and fail-closed: a retained field of a removed
row, a dismissed sheet or a popped screen validates and marks nothing, even when a new instance renders at the same
place.

An event of an ended lifetime dispatches nothing, inside a repeat or not; outside a repeat and every navigation
boundary, a live event runs a plain chain with core's order (params resolve, then confirm). The host's `emit(_:from:)`
runs as the element's first planned instance (`run(_:as:)`), so it follows the same rules. An element with no planned
instance dispatches nothing when it renders only as an instance of a repeat item (an element whose children lead to
it in the element graph repeats them) or, with [screen semantics](#screen-semantics), inside a navigation boundary (it
is a `NavigationDestination` or a `Tab`, or such an element is a `Sheet`, `NavigationDestination`, `Tab` or
`NavigationSplitView`); any other element dispatches, planned or not.

### Cost

The lineage is computed after the plan walk, memoized per array and item, so it is linear in planned items. A re-plan
revalidates each live lifetime once (its anchors compared, O(depth)). A state change compares items of a rewritten
array only up to the highest index a lifetime holds.

## State store and merge

### `StateStore`

`StateStore` is an `@Observable` JSON document addressed by JSON Pointers (core `getByPath` / `immutableSetByPath`
semantics). Observation is per pointer: `value(at:)` observes only that pointer's slot, and a write re-reads only the
observed slots at, above or below a written location (or inside an array the write grew: padding with `null`s changes
slots the write doesn't name), so typing in one field doesn't re-render unrelated fields. Reading `state` observes the
whole document; `peek(at:)` reads without observing.

- `set(_:at:)` writes one value (`nil` removes it); `update(_:)` applies several writes as one commit with one
  notification. A write that changes nothing is left out, and so is a refused one: at the root, at a negative index,
  through a non-canonical intermediate index, or more than 10,000 items past an array's end (`JSONPointer.maxPadding`;
  the gap is padded with `null`s). When every write is left out, nothing is notified. `replace(with:)` replaces the
  document.
- Each commit carries a serial number and its nesting depth (`StateStore.Commit`; an observer writing during a
  notification makes a commit one level deeper).
- The session reconciles with every commit through an internal hook that runs before any host observer (item
  identity, the plan, validation, watchers). Host observers (`addObserver`) then run synchronously in registration
  order, so an observer always sees the new plan and lifetimes, and a binding used from it resolves its item where it
  is now. A write from an observer is a commit of its own, notified (to the session first) before the observers after
  it see the first one.

`PointerIndex` finds what a write can affect. It files values under JSON Pointers, with tokens `getByPath` reads as
array indices filed as that index (`/a/01` and `/a/1foo` are filed as index 1) and `-` matching any token, and returns
the values at, above or below a written pointer (over-approximating, never missing one). It indexes the store's
observed slots, the arrays live lifetimes hold and the plan's repeat sources. Validation has no index (see
[Validation](#validation)). A keystroke in a row therefore costs the same with 1,000 or 4,000 rows for state, lifetimes
and repeat sources, and grows with the visible fields for validation.

### Spec updates

Seeding and merging `spec.state` is initialization, not a user change: it neither triggers change validation nor
fires `watch` bindings.

- **New root** (the `root` key changed): the state is replaced by the new spec's `state`, which becomes the reset
  target; every lifetime ends, all validation state is cleared and per-instance records are dropped, and every watcher
  and container chain stops.
- **Same root**: when the new seed differs from the last one (or the repeat declarations are incomplete), the session
  merges it into the live state with `StateMerge`, ends the lifetimes of the lists the stream won, and replaces the
  state with the result; then it re-plans and reconciles.

### The ordinary merge

`StateMerge` first merges the new seed into the live state, recursively:

- a value the user has not changed (still equal to what was last seeded) takes the new seed wholesale;
- objects merge member by member; members only in live state are kept;
- arrays merge by index: positions that were seeded merge recursively; seed items beyond the previously seeded length
  (streamed appends) are appended after the live items, so items the user added or removed are respected;
- any other edited value keeps the user's version.

The ordinary merge is linear in the three state documents.

### Streamed lists: the stream wins lists it changes

A same-root spec update never merges a list item by item. `RepeatDeclarations` works out, from the element graph of
every spec since the root loaded, which array locations a `repeat` (or a `NavigationStack`'s `path`) expands: a static
walk from the root that ignores the limits and child policies and visits each element once per enclosing repeat array.
An item-relative source is declared under its enclosing array with any item, `/groups/*/rows`. A repeat whose source the
walk can't place (not a string or `{ "$item": string }`, item-relative outside any repeat, or a non-canonical index
token) renders nothing and declares nothing. An array a later spec stops repeating still counts as repeated.

After the ordinary merge the list rule has the last word, at each outermost declared location where live state, the
old seed or the new seed holds an array. A declared location that is an object or absent in all three (a `repeat` over
`/panel`) is not a list, and the lists declared inside it (`/panel/rows`) are decided on their own; nested repeated
arrays go with their outermost repeated ancestor. The rule compares the old seed with the new seed there:

- **unchanged**: the result there is exactly the live value (edits, action-driven inserts, removals, reorders), absent
  included: a list the user deleted is not brought back by an update that leaves its seed alone;
- **changed** in any way (any value at any depth, appearing, disappearing, another type, its container gone or of
  another type): the stream wins. The result there is exactly the streamed value, with containers created or removed
  as the new seed has them, and every lifetime with an item in it (or in an array inside it) ends before the new state
  is written, with its items' last positions. Unbound drafts, validation records, bindings and running chains of those
  items end with them.

A declared location inside an array no repeat expands (`/matrix/0/cells`) is known only by position, and position
never proves that an item is the same one. So when such a list changed, or an unchanged one can't be put back exactly
where the live state has it (a streamed item was appended among the user's), the stream wins the whole outermost
undeclared array around it: the result there is the new seed's, and its lifetimes end. When the walk can't work the
declarations out (more than 200,000 visits, or a `statePath` of more than 64 tokens), every outermost array either seed
has counts as a changed list, even when the seeds are equal: the stream wins.

For users: editing a list while the model streams a change to that list resets the unsaved edits in that list;
everything else is kept.

```mermaid
flowchart TD
  U["same-root spec, new seed"] --> M["ordinary merge: objects by member, arrays by index"]
  M --> R{"each outermost declared list"}
  R --> C{"old seed == new seed there?"}
  C -- "yes" --> A{"undeclared array around it, and live can't be put back exactly?"}
  A -- "no" --> K["result there = live value, absent included"]
  A -- "yes" --> W
  C -- "no" --> W["result = new seed there, or over the whole outermost undeclared array around it; end every lifetime in it"]
```

Cost: declarations are worked out once per assignment of a spec with `repeat` elements or a `NavigationStack`; other
specs skip it. The list rule walks the declaration trie and the documents together, one token per step, and writes its
decisions in one more pass over the same trie nodes (outermost claims fall out of it), so it grows with declarations
plus documents, never their product (`RoundFiveTests` counts the steps for 64,000 sibling lists and for many lists under
one long prefix).

## Actions and chains

### Bindings

`on: { <event>: binding | [binding, ...] }` and `watch: { "/ptr": binding | [binding, ...] }`, where a binding is
`{ action, params?, confirm?, onSuccess?, onError? }`. Params are expression-resolved; each binding's params resolve
against the live state, so later bindings see earlier writes.

- `confirm: { title, message, confirmLabel?, cancelLabel?, variant? }` (`variant: "danger"` makes the confirm button
  destructive) shows a confirmation before the binding runs; cancelling halts the chain. A new confirmation cancels a
  pending one.
- `onSuccess` / `onError`: `{ "set": { "/ptr": value } }` (in `onError`, `"$error.message"` is replaced by the error's
  message) or another binding `{ action, params? }`. `onSuccess.navigate` is not supported (logged).
- A chain stops when a binding halts: `submit` fails validation, a confirmation is cancelled, or a handler throws
  without `onError`, mirroring core, where these reject.
- `{ "$datum": "path" }` in params reads the datum of the event (a chart's tapped datum; `""` is the whole datum).
- In `pushState` values, `"$id"` or `{ "$id": true }` becomes a unique id.

### Built-in actions

| Action | Params | Behaviour |
|---|---|---|
| `setState` | `statePath`, `value` | writes `value` at `statePath` |
| `pushState` | `statePath`, `value`, `clearStatePath`? | appends `value` to the array; clears `clearStatePath` to `""` in the same commit |
| `removeState` | `statePath`, `index` | removes the item at `index` |
| `resetForm` | `statePath`?, `value`? | restores the initial `spec.state` (or writes `value`, else the initial value, at `statePath`) and clears the affected validation; `watch` bindings still fire |
| `submit` | `data` (usually `{ "$state": "/form" }`), `scope`? (screen semantics) | validates the visible fields with checks: with [screen semantics](#screen-semantics) those in the action's scope (see [Submit scope](#submit-scope)), otherwise all of them, `scope` being an ordinary param; if any fail, marks them touched and validated (errors show) and halts; else invokes the host's `submit` handler with the resolved params |
| `showAlert` | `title`, `message` | SwiftUI alert |
| `openURL` | `url` | opens the URL through `FormSession.urlOpener`, else the SwiftUI environment's `openURL`, else the system |
| `push` / `pop` / `popToRoot` | `route`, `params`?, `stack`?, `id`? / `count`? (whole number at least 1), `stack`? / `stack`? | screen semantics: writes a stack's path |
| `selectTab` | `tab`, `tabView`? | screen semantics: writes a tab view's selection |
| `present` / `dismiss` | `sheet`, `item`? / `sheet`? | screen semantics: writes a sheet's `isPresented` / `item`; `dismiss` clears both, or pops the pushed screen it is on |

Precedence for an action name: the state built-ins (`setState`, `pushState`, `removeState`, `resetForm`) and
`submit`'s validation always run natively; then host handlers (`ActionDispatcher.register`, or
`.onJSONRenderAction(_:)` in the environment, which takes precedence); then the built-ins a host handler can override:
`showAlert`, `openURL` and, with screen semantics, the navigation actions. Anything else is logged and ignored, never a
crash.

#### Screen semantics

One gate decides what the navigation names and `submit`'s `scope` mean: `FormSession.hasScreenSemantics`. A session
has screen semantics from the first time a `JSONRenderView` renders it with a registry whose `hasScreenSemantics` is
`true` (`ComponentRegistry.screen`; `false` for `.standard` and a new registry): in the view's body, and again with
the view's child policy (`ChildPolicyRegistration`), or from the start when created with `FormSession(screenSemantics: true)` (a session
the host drives before or without a view). It never loses them. With them, `push`, `pop`, `popToRoot`, `selectTab`,
`present` and `dismiss` are built-ins a host handler can intercept ([Host interception](#host-interception): `$target`
added, a spec's own `$target` dropped), and `submit` validates its scope. Without them, as for every plain form,
those six names are ordinary host actions whose handlers get the resolved params unchanged (unhandled, logged and
ignored like any unknown action), and `submit` validates every visible field and passes `scope` to its handler like
any other param, exactly as at `fdc07f2` (`PlainFormCompatibilityTests`, `PlainFormDifferentialTests`). The
navigation names' destination params count as computed destinations of a detached chain only with screen semantics.
The same gate decides what the navigation components' type names mean to the session and its views. With screen
semantics a `NavigationStack` plans its path's screens (its `NavigationDestination` children only as entries), a
`Sheet` plans its content only while presented and keys its fields per instance, `Sheet` and `ToolbarItem` children
are attachments rather than laid out, and a `Sheet`'s content, a `NavigationDestination`, a `Tab` and a split-view
column are navigation boundaries (`actsAsInstance`, `emit`'s off-plan rule, watcher placements, submit scope).
Without them those names are ordinary element types, as custom components of a plain form: every child plans and
lays out like any container's, fields are keyed by pointer, and an element outside the plan dispatches unless it
is inside a repeat. Gaining screen semantics re-plans (`RenderPlan.screenSemantics`; the repeat declarations add
the stacks' paths; without them a spec with no `repeat` is never walked for declarations, `NavigationStack`s or
not). A `JSONRenderView` with a screen registry gives its session screen semantics in its body, before
any element below it reads the plan, so its first render (a one-shot `ImageRenderer` render included) already plans
navigation; this happens once per session, and the commit after the update does the same for a registry that
changes later. Views decide attachments by their registry's `hasScreenSemantics` or the session's; the session's is
observed, so gaining it re-renders every view showing the session (a forms-registry view mounted earlier included).
`FormSession.runningActions` lists host actions in flight (e.g. `"submit"` while its handler awaits).
`FormSession.perform(_:params:)` runs an action by name from the host.

### Chains for an instance

An event, `List` row, watcher or container chain from an instance that acts for itself (`actsAsInstance`: inside a
repeat item, a stack's route entries included, or with screen semantics inside a navigation boundary: a `Sheet`'s
content, a `Tab` and what it holds, a `NavigationSplitView` column and what it holds) acts through an `ActionOrigin`, which holds that instance's
lifetime. A boundary instance stays planned across a tab switch, a hidden column or a re-render; it leaves the plan
(ending every lifetime in it) only when the spec, a dismissal or a pop removes it, so those chains halt then and only
then. Outside them all, an event runs a plain chain whose params resolve before the confirmation, as in core. An `ActionOrigin` resolves `$item`/`$index` at each binding, after its
confirmation and after the previous handler returned, against where the current plan has the instance. Once the
lifetime ended the origin is detached for good, and who ended it decides what happens next:

- anything other than one of the chain's own state built-ins (the user, the host, another chain, the stream, a
  re-plan): the chain halts; nothing more of it runs, literal destinations and host actions included;
- the chain's own state built-in (its `removeState` removed its own row): params see the item's last value and index
  (from just before the change, so `[removeState, save]` saves the removed item even when another item slid into its
  index) with no base path, so item pointers resolve to absent; host actions and writes to literal paths run
  (`[removeState, setState /lastRemoved]`). An action whose destination params are an expression rather than a literal
  (any object or array: `$item`, `$index`, `$bindItem`, but also `$state`, `$cond`, `$template`, which could resolve to
  the slot the item left) halts the chain. Destination params are `statePath` (`setState`, `pushState`, `removeState`,
  `resetForm`), `index` (`removeState`), `clearStatePath` (`pushState`), and the navigation targets `stack`,
  `tabView` and `sheet`. A value param that is an expression doesn't decide where a write lands and doesn't halt.

Who ended a lifetime is decided by commit. A lifetime records the commit whose reconciliation ended it. A chain's step
counts as having retired its item only when a commit the step itself made (same depth, after the step started) ended
the lifetimes, never one a host observer made while the step's commit was being notified. A chain that may not go on
(retired by someone else, or a computed destination after its own removal) presents no confirmation, so it can't
replace the one another chain is waiting for; the rule is checked again once a confirmation is answered. Watcher and
container chains follow the same rule: a re-plan caused by the chain's own removal of its item doesn't cancel it, and
it goes on with the item's last data until a newer run supersedes it or a new root loads.

The instance that started a chain (its trigger) is threaded through every chain the session runs: events, list rows,
watchers, container chains. Navigation actions and `submit` resolve their target and scope from it. The host's
`perform` has none.

### Watchers

A `watch` binding fires when the value at its pointer changes, for mounted (visible, within the limits) watchers, in
render order. A watcher (`WatcherID`: scope, element key and the identities of its lineage's anchors) is an element
once per logical repeat item it renders in: an element shared by several parents, or placed under two repeats that
reach the same array, is one watcher; the same template under two different arrays is one watcher per array. Each
watcher runs one chain at a time; a newer change cancels the older chain. Inside a repeat or a navigation boundary its
`ActionOrigin` holds the lifetimes of the placements of the watcher (the instances with that `WatcherID`) on the screen
it started from: the instance it started from first, then the others whose nearest navigation boundary
(`navigationBoundary(of:)`) is the same instance. It resolves the item through the first that is still live, so the
chain survives one placement moving onto another item (an absolute `/groups/0/rows` repeat after the groups were
reordered) while another on the same screen still renders it; a placement in a sibling sheet, another pushed screen,
tab or column never carries it on (an element shared by two tabs runs for the tab of its first mounted placement, and
halts once that tab leaves the plan). Each placement keeps its own lineage check, and the chain stops once all of them
ended, no instance of it mounts, or a new root loads.

**Cascades.** Every commit made while a watcher chain runs (its own steps across their awaits, the chains and
unstructured tasks they start, and observers' commits during their notification) belongs to that chain's cascade, a
task-local `WatcherCascade` the chain's task carries; any other commit (the user, the host, a stream update, an event's
chain) starts a new cascade. One cascade starts at most `RenderLimits.maxCascadeRuns` (default 1,000) watcher runs in
total, whichever watchers they are. Past that no watcher run starts in the cascade, a warning is logged once, state
stays as the last chain left it, and the next outside commit starts a fresh cascade. Counting runs rather than
watchers bounds loops that make new watchers (a pushed screen whose watcher pops it and pushes the route again: a new
entry id, so a new `WatcherID`, each time) as well as watchers toggling each other's state or presenting and
dismissing a sheet, while finite workflows within the budget (a counter advanced one step per run to 500, a long chain
of watchers, a fan-out to a few hundred rows) run to their end; one change watched by more rows than the limit needs a
higher limit (each row's watcher is a run). Each run is its own task, enqueued on the main actor, so the run loop
gets a turn between runs and the UI keeps handling input. For plain forms this is an accepted exception to
`fdc07f2`, where such a loop ran forever.

### Container chains

A container's lifecycle event (`endReached`) runs as a `ContainerChain`: one at a time per container and event, a
newer run supersedes a running one, and it stops once the container's instance leaves the plan or a new root loads.
Its params resolve against the container's repeat item, like an event's.

### Lifecycle events

Elements that bind `appear` or `disappear` carry a `LifecycleTrigger` (elements without one get no modifier; gaining
the first binding rebuilds the subtree once, as a first context menu does). The trigger only tells the session that
one of its views is on screen (`lifecycleViewAppeared`, keyed by a per-view id held in a `LifecycleViewRegistration`
that remembers the session it reported to, moves over when the view is given another session, and withdraws on
`onDisappear` or when its state is released). Whether an instance is shown is the session's call
(`isLifecycleShown`): a view of its live lifetime is on screen in a `JSONRenderView` still committed to the session,
it mounts (it and its ancestors visible), every `Tab` on its path is its tab view's shown tab, it is the top of every
stack on its path (root content while the path is empty, the last path entry otherwise), and every `Sheet` on its
path is presented. A retained view in an unselected tab, a covered screen or a removal transition decides nothing.

```mermaid
sequenceDiagram
  participant V as LifecycleTrigger
  participant S as FormSession
  participant C as LifecycleCascade
  V->>S: lifecycleViewAppeared / Disappeared (coalesced to the next turn)
  Note over S: a state change or re-plan reconciles at once
  S->>S: reconcileLifecycle: shown = views on screen and isLifecycleShown
  S->>S: exits first (disappear), then entries (appear)
  S->>C: admit(path, event) on the next main-actor turn
  C-->>S: within maxRunsPerInstance and maxCascadeRuns
  S->>S: actions.run(bindings, origin, trigger: path)
```

`reconcileLifecycle` runs after state changes that can change what shows (a re-plan, a shown lifetime that ended, or
a write related, in a `PointerIndex` rebuilt once per plan, to a pointer a `visible` condition, a stack path, a tab
selection or a sheet presentation reads; item-scoped conditions add the repeated arrays), after unbound writes of
`selection`, `path`, `isPresented` or `item` (`localValueDidChange`), after re-plans, and on the next main-actor turn
after views change (so a view replaced by another in one update is no exit and entry). One pass memoizes mounts and
each tab view's shown tab. Exits run before entries. A presented `Sheet` stops the walk up the path: it and its
content show until dismissed, whatever the tab or stack that presented it does. A view that leaves the screen after
the state already stopped showing its instance (or a sheet's placeholder) stays registered, dormant, until its
lifetime ends, so state decides when the instance shows again. Split-view columns are not modelled; they follow the
platform's callbacks.

Causality follows state, not time: a change a lifecycle chain makes passes its cascade to the exits and entries
reconciled with it. Entries whose views come later are noted per element (`PendingLifecycleCause`: a count and a
lifetime-id watermark): one per shown lifetime the change retired (even when its replacement has the same path) and
one per instance a re-plan added to the element. The next that many lifetimes of the element made after the change
enter in that cascade; records are bounded by the elements with lifecycle bindings. View-driven entries otherwise
start new cascades. A cascade admits each `(path, event)` `maxRunsPerInstance` (4) times and `maxCascadeRuns` runs in
all. `streaming(_:)` counts its running calls and restores `isStreaming` when the last ends; the stream-end flush
reconciles holding entries, then runs every waiting `appear` in plan order.

Chains run on the next main-actor turn after checking the root generation, the binding, and that the
`JSONRenderView` is still committed; each step rechecks the generation and the view (`lifecycleRendererWithdrawn`
also drops the view's reports without running anything). An `appear` asked for before a stream started waits:
`isStreaming` is checked when it dispatches, and the record stays for `streamDidEnd()`. An `appear` chain stops when
its lifetime ends; a `disappear` chain's origin has `outlivesLifetimes`, so after a removal, pop or dismissal it runs
with the item's last snapshot, and state built-ins with a computed destination stop it. Each lifecycle chain bumps
its slot's epoch (`LifecycleSlot`: element, parent instance, item index; epochs come from one counter, and a slot's
record is removed when its latest chain ends); a `disappear` chain stops at its next step once the epoch moved, so an
exit that awaited never overwrites what the replacing entry set up.

## Validation

Field props `checks: [{ type, args?, message }]`, `validateOn: "change" | "blur" | "submit"` (default `"submit"`) and
`enabled` follow core's `ValidationConfig` and `runValidation`. Built-in check types are exactly core's
`builtInValidationFunctions` (`required`, `email`, `minLength`, `maxLength`, `pattern`, `min`, `max`, `numeric`, `url`,
`matches`, `equalTo`, `lessThan`, `greaterThan`, ...; `catalog.test.ts` asserts the list matches core). `args` values may be
expressions (`matches: { "other": { "$state": "/form/password" } }`, `$item`/`$index` inside a repeat); when a
`matches`/`equalTo` `other` reads the same state container as the value, the two are the same reference, as in core.
`FormSession.validators` adds custom check types (built-ins take precedence); unknown types pass. A falsy but present
`enabled` (e.g. `false`) does not disable validation, mirroring core's `if (config.enabled)` guard.

A field is an element with `checks` whose value prop binds with `$bindState` (or `$bindItem` inside a repeat).
`FormSession.visibleFields` lists the fields that are planned and visible (own and ancestors' `visible`), one per
element outside a repeat and a `Sheet` (keyed by its pointer, so every place binding one pointer shares the state) and
one per instance inside one (keyed by its lifetime). Lazy containers don't change it: every planned row counts,
whether or not its view exists. Hidden fields are excluded from validation and keep their state.

- **On change**: every state change re-runs every visible field that shows a result, plus `validateOn: "change"` fields
  whose value changed, so cross-field checks and fields that were hidden while what they read changed are always
  current.
- **On blur**: `fieldDidBlur(_:)` marks the field touched and validates `validateOn: "blur"` fields.
- **On submit**: `submit` validates the fields in its scope ([Submit scope](#submit-scope)). `validateAll()`
  validates every visible field.
- **On re-plan**: the validation state of fields no longer planned (removed, rebound, cut off, of a removed item) is
  cleared, and validated fields are re-run, since their checks may have changed.

Errors show inline under the field (a red caption) once it has been validated. Each field's validation state is its
own observable object, so one field's errors re-render only that field.

## Navigation

Multi-screen UI lives in one session and one spec, with navigation as state. Where the user is lives at spec-declared
pointers: a `NavigationStack`'s `path` (an array of `{ id, route, params? }` entries), a `TabView`'s `selection`, a
`Sheet`'s `isPresented` (or `item`), a sidebar `List`'s `selection`. Navigation therefore streams, binds, resets and is
observed like any state, and the navigation built-ins are validated writes to it (`FormSession+Navigation`). Component
type names and helpers: `Navigation/NavigationElements.swift`. Everything in this section holds for a session with
[screen semantics](#screen-semantics); without them the navigation components' names are ordinary element types.

```mermaid
flowchart LR
  A["push, pop, popToRoot, selectTab, present, dismiss"] --> S
  B["system back, tab tap, swipe to dismiss"] --> S
  H["host writes, streamed state"] --> S
  S["state: path, selection, isPresented"] --> P["RenderPlan"]
  P --> E["stack: one destination instance per entry, keyed by id"]
  P --> T["TabView: every Tab planned"]
  P --> C["Sheet: children planned only while presented"]
  E --> L["InstanceLifetime per instance"]
  T --> L
  C --> L
```

### Stacks

The walk expands a stack like a keyed `repeat` over its path (`RepeatSource.Kind.navigationStack`, keyed by `id`): its
root content (children that are not `NavigationDestination`s) first, then per entry the `NavigationDestination` child
whose `route` matches (the first one declaring it). An entry with an unknown route keeps its place and renders a
placeholder. Routes are indexed once per stack (`NavigationElements.destinationsByRoute`). A stack whose `path` binds no
pointer has root content only.

The destination instance's step carries the entry's `ItemIdentity` and its `ItemScope` is the entry, so `$item` reads
it (`{ "$item": "params/id" }`, `${params/id}`), its lineage has an `ItemAnchor` for the entry, and every identity rule
applies unchanged: two pushes of one route are two instances with their own lifetimes; popping removes the entry, so
its path leaves the plan and its lifetimes end (unbound values, validation records, chains); duplicate or missing ids
are ambiguous and fail closed. An entry's identity is its `id` and its `route`: the source records each planned entry's
route (`RepeatSource.routes`), so a route changed in place (a write inside the entry, of its slot or of the whole path)
re-plans, the old destination's path leaves the plan and its lifetimes end, and the new one is planned; a `params` edit
keeps the screen. Every entry is charged against `maxElements` before anything is worked out for it (its identity, its
route): one unit for its destination instance, or for its placeholder (`RenderPlan.placeholders`), so a path of unknown
routes stops at the budget like any other. Pushed screens render in `InstancePath.Scope.main`: the item step per entry
gives per-entry identity and eviction.

### Presentation

A `Sheet`'s children are planned only while it is presented (`RenderPlan.Presentation`: presented while its
`isPresented` or its `item` presents it; a state change that flips a presentation pointer re-plans, via
`changeAffectsRepeats`). Dismissing (a write, `dismiss`, the system) removes them from the plan, so their lifetimes
end. `lifetime(at:)` hands out ended lifetimes for unplanned paths under a `Sheet` (as for every navigation boundary),
so a view rendering dismissed
content once more can't start one; fields under a `Sheet` are per instance. Chains from inside a sheet (events,
watchers and container chains alike) act through an `ActionOrigin`, whose `locate` tells "planned outside any repeat"
from "not planned", so they halt when something else dismisses the sheet, and the own-step rule applies to
`[dismiss, save]`.

### Retention

Every `Tab` of a `TabView` and every column of a `NavigationSplitView` is a plain child and stays planned whatever is
selected or hidden; views disappearing never end lifetimes, so switching tabs keeps drafts, errors and running chains.
A tab or column the spec removes leaves the plan: its lifetimes end and its chains halt
([Chains for an instance](#chains-for-an-instance)). Watchers in
tabs that are not shown run. Child-policy registrations are per `JSONRenderView`: a tab's view going away withdraws
nothing.

### The shown tab

One function, `FormSession.tabs(of:in:mounts:)`, decides which tabs of a `TabView` show (its `Tab` children that
mount) and which one is shown: the one whose value (`Tab.value`, the element key by default) equals the selection
(bound, unbound or literal; compared as JS strings), else the first visible one. The tab view renders those tabs and
that selection, writes back only a visible tab's value, and `submit` uses the same rule.

### Navigation actions

One resolver (`navigationTarget`) finds what an action acts on:

- `push`/`pop`/`popToRoot`: the stack named by `stack`, else the one nearest the instance that started the chain (the
  planned instance sharing the deepest ancestor with it; an enclosing one first), else the first planned one;
- `selectTab`: likewise with `tabView`;
- `present`: the sheet named by `sheet`;
- `dismiss`: the sheet named by `sheet` (a name no planned `Sheet` has is a `NavigationError`, never a fallback), else
  the sheet the trigger is in, else the pushed screen it is on (popped with everything above it).

Refusals:

- `push` refuses an unknown route, a duplicate `id` and a path already at 64 entries
  (`NavigationElements.maxPathLength`, so a chain pushing in a loop stops); without `id` it generates a UUID. Ids
  compare as the plan identifies entries (`NavigationElements.entryID`: JS `String(value)` of a string, number or
  boolean), so an entry with id `1` refuses a push of `"1"`.
- `pop`'s `count` (default 1) must be a whole number of at least 1 that converts to an `Int` (`Int(exactly:)`);
  anything else (fractional, zero, negative, `1e100`, infinite, not a number) is refused before conversion, and a count
  past the path pops it all.
- `selectTab` refuses a tab no `Tab` has. An unbound `selection` is the tab view's lifetime value.
- `present` of a sheet bound with `item` requires an `item`; a sheet whose `isPresented` binds no state can't be
  presented.
- Dismissal has one write path, for `dismiss` and the system alike (`dismissal(of:)`): every binding that keeps the
  sheet presented is cleared in one commit (`isPresented` to `false`, `item` to `null`). A sheet that a value it
  doesn't bind keeps presented (a literal `true`, a `$state` read) can't be dismissed.
- A chain whose trigger instance is gone may only act on targets it names, and a detached chain refuses navigation
  targets that are expressions (see [Chains for an instance](#chains-for-an-instance)).

Refusals throw `NavigationError` (`onError` runs, or the chain halts). Writes go through the chain's origin
(`write(as:)`), so a pop of the chain's own screen is its own step.

A `NavigationLink` runs its `press` bindings, then a `push` of its `route`, `params` (resolved like action params) and
`stack`, as one chain of the link's instance. Its children, when it has any, are its label.

### Host interception

With [screen semantics](#screen-semantics), a host handler registered under a navigation action's name takes
precedence over the built-in. Its params carry the
resolved target as `$target` (the target instance's lifetime id as a string) and its element key (`stack`, `tabView`
or `sheet`, filled in when missing) for reading. `FormSession.navigate(_:params:)` with those params acts on exactly
that instance while its lifetime lives (even after the handler awaited, and for the second of two stacks of one
element) and throws once it ended. When the built-in resolves no target (a stack inside a closed sheet; a chain whose
trigger instance is gone and whose params name no target), `$target` is the token `"unresolved"`
(`FormSession.unresolvedTarget`) and `navigate` throws, even if a target appeared while the handler awaited: forwarding
fails closed as the built-in would have. The handler vetoes the navigation by returning without calling `navigate`.
Without `$target` (a host navigating with its own params), `navigate` resolves the target from the params alone. A
spec's own `$target` param is dropped before dispatch.

### Submit scope

`FormSession+Scopes`, with [screen semantics](#screen-semantics) only (otherwise `submit` validates every visible
field and `scope` is an ordinary param). The scope is the planned instance of `params.scope` nearest the trigger (any element, a `Form`
included; a key that isn't rendered logs a warning and uses the default), else the nearest navigation boundary
enclosing the trigger (`navigationBoundary(of:)`: a `Sheet`, a `NavigationDestination`, a `Tab`, or a column of a
`NavigationSplitView`), else the whole plan. Validated: the visible field instances inside the scope, minus those under
a `Sheet` or `NavigationDestination` nested below it, minus those in a `Tab` that is not its `TabView`'s shown tab
(anywhere on the path). A `Form` is no boundary, so a spec without navigation validates every visible field. Two forms on one screen
that submit separately each name their `scope`. `validateAll()` validates every visible field.

### Streaming

A stack's path is declared by `RepeatDeclarations` like a repeated array (`$bindState`, or `$bindItem` inside a
repeat), so the list rule applies: an unchanged seed path keeps the user's screens, a changed one wins and ends their
lifetimes. Tab selection and sheet flags are scalars and merge like values. Partial specs render: unknown routes show a
placeholder, links to routes not streamed yet are refused, tabs may have no content. `navigation-validate.ts` reports
structure the runtime would ignore and routes, tabs and sheets that actions name but the spec doesn't declare, with
code `navigation`: as errors (`valid: false`) a push or link naming a literal stack without the literal route and a
`selectTab` naming a literal tab view without the literal tab, which can never work; everything else as warnings.

### Rendering

- `NavigationStack(path:)` binds to the planned entries (`navigationPath(of:)`: one `InstancePath.Step` per entry the
  plan covers, built from the plan, so the SwiftUI path never holds an entry past the budget). Each stack path has a
  revision (`PathRevision`: its pointer and a counter the session bumps on every change it makes to that path: the
  host, the stream, actions, observers; never a back written from the view). The setter only ever shortens state, and
  only for a back made on the path the session has now: a write-back carries a revision and is applied only when that
  revision is the current one and the new path is a shorter prefix of the current one. SwiftUI applies a late back
  callback to the path it has by then (after the stream replaced `[a, b]` with `[c, d]`, the pop of `b` arrives as
  `[c]`, through the binding of SwiftUI's latest update, even once `d` has appeared), so the revision is taken where
  the native transition starts: on iOS each pushed screen renders a probe (`BackStartProbe`, a child view controller
  of the screen's hosting controller) with the revision it rendered with (pushed screens observe the revisions), and
  when UIKit takes the screen off its stack (seen when it starts to disappear, or when SwiftUI updates it first,
  reusing it for a path changed in the same turn) the probe reports that revision (`backStarted`); the next
  write-back uses it, and a cancelled interactive pop withdraws it. Otherwise (macOS, where the back button writes
  at once) the write-back carries the revision the stack's update captured with its path. A refused write-back
  writes nothing, and `navigationRefusals` makes the stack read the session's path again. Write-backs don't bump the
  revision, so backs in a row all apply.
- While a pop's transition runs, SwiftUI can drop a path change (macOS shows the title of the new top, not its
  screen, until the next change; UIKit finishes popping a screen SwiftUI reused for the new path). So when the view
  and the session disagree during a pop (a refused write-back, or a change the session makes within `popTransition`,
  0.5 s, of a pop), the stack is rebuilt (`.id(stackRebuild(of:))`) from the session's path once the transition is
  over. Changes made in the same main-actor job as a pop by the session (`[popToRoot, push]`) reach SwiftUI with the
  pop in one update and rebuild nothing.
- `Sheet` and `ToolbarItem` children are attachments (`AttachedChildren`): left out of in-place layout, `List` rows and
  `endReached`. Sheets hang off the parent's background; toolbar items go in the parent's `.toolbar` (a
  `NavigationStack` and a `Sheet` put theirs inside the navigation they create). `Sheet.style` is `sheet`,
  `fullScreenCover` (iOS) or `popover`; `detents` apply on iOS.
- `ContextMenu` and `SwipeActions` children are attachments too. They are planned like any child, so inside a repeat
  their buttons are planned per item and resolve `$item` and `$index` against the row. Neither switches
  `AttachedChildren` on (it is applied for `Sheet` and `ToolbarItem` children only, `presentationTypes`).
  - A `List` row's `ListRowModifier` always applies the row's `ContextMenuAttachment` (an empty menu while there is
    none) and both `.swipeActions` edges (empty when unused), so a row's first menu or swipe group streaming in
    doesn't rebuild the row. The row's element (`jsonRenderListRowPath` names it) gets no menu of its own.
  - Elsewhere `ElementView` applies `ContextMenuAttachment` only to elements listing a `ContextMenu` child, and so
    rebuilds such an element once when its first menu arrives. Applying an empty menu everywhere would be stable but
    is not neutral: on iOS the innermost `.contextMenu` takes a long press even when it is empty, so a stack inside a
    Card would hide the Card's menu over its area, and an empty one on a `List` hides every row's menu.
  - `InteractionAttachments` resolves each swipe group's `edge` and `allowsFullSwipe` in the group's scope and takes
    the first visible group per edge; a value that doesn't resolve turns full swipe off. The trailing edge holds the
    list's Delete first, then the group's buttons, under the group's full-swipe policy.
  - Menu and swipe items are not rendered as elements: `AttachedButton` resolves each visible `Button` (and
    `Divider`) into a plain SwiftUI `Button` carrying only the tint and disabled state, because on iOS a button with
    other modifiers around it (an element's, or even `accessibilityLabel`) shows in a swipe action or menu but never
    runs, or leaves the menu empty. Its activation checks again that the item is mounted (its plan instance, with
    the group and every ancestor visible, through `MountResolver`), enabled and not running
    (`ButtonComponent.isRunning`), and from an accessibility action that it isn't `accessibilityHidden`; then it
    reserves its host actions synchronously (`AttachedActivations`) until its chain ends, so two activations in one
    turn can't both pass the busy check. A swipe button's `accessibilityLabel` goes on its title `Text` (still a
    `Text`, which the platform reads and names the swipe action by); the platform exposes every swipe button, so
    `accessibilityHidden` can't hide one. The menu's accessibility actions are separate buttons named by
    `accessibilityLabel` (else `label`), without disabled or `accessibilityHidden` items.
- `longPress` (`LongPressAction`) is a `LongPressGesture` sequenced before a `DragGesture`, recognised beside the
  view's own gestures, with a light haptic and a "Long press" accessibility action. `LongPressGate` follows each touch
  sequence: going down clears it, recognising the hold marks it, and the sequence ending (lifted, dragged off,
  cancelled; seen when the gesture's `@GestureState` resets) clears it shortly after, unless a newer touch began. The
  button's tap asks it, so the tap ending a held touch runs nothing however long the hold was, and a cancelled hold
  never swallows the next tap. Toolbar items become system bar buttons, which ignore the gesture.
- Presentation content (a pushed destination, a sheet, a tab) resets the `jsonRenderInsideForm` and list-row
  environment.
- The session's alerts and confirmations are presented by one presenter, chosen by one rule
  (`FormSession+Dialogs`, `SessionDialogs`). Every `JSONRenderView` is a root presenter, and the content of every
  sheet presented from it a presenter under that root (`DialogPresenter`: id, root, sheet path, ready). A presenter
  registers with the session its view shows (`DialogPresenterRegistration`, from `onChange(of:initial:)` on the
  session's identity and from `onAppear`), so a view given another session moves its registration to it. In
  `onDisappear` the content of a sheet the plan no longer presents withdraws; anything else that disappears while still
  presented (a full-screen cover hides the sheet or view under it) stays registered but not ready
  (`dialogPresenterDisappeared`). Releasing the view's state withdraws it (on the next main-actor turn). A chain started by a view (a button, a row,
  a link, refresh) carries its root in a task-local `DialogOrigin`, recorded with the dialog it asks for; the host's
  own requests have none and use the last registered root that is ready, else the root registered last (as does a
  request whose root is gone). The presenter of a dialog is the topmost of its root: starting at the root, the
  registered presenter of a sheet the plan presents directly under the current one, then under that one, and so on,
  whatever the readiness of those in between (a full-screen cover takes the sheet under it off screen, so that sheet
  stops being ready while the cover is up), and through a presented sheet with no presenter once its grace period is
  over (a full-screen cover can release the content of the sheet under it). Only the topmost's readiness counts: the dialog
  waits (no presenter) while it is not ready: a sheet presenter mid-transition (iOS: until its view controller's
  `viewDidAppear`, and again from `viewWillDisappear`), or a sheet that state presents whose content hasn't
  registered yet, for `presentationGrace` (1 s) after it was presented; a sheet that never shows stops holding dialogs
  back after that. So a button that runs `present` and then a confirmed action gets the confirmation from the new
  sheet once it is up, not from the view under it (which would close the sheet). The first presenter to show a dialog
  keeps it while it is registered (`dialogBindings`), and only that presenter's buttons or dismissal callback answer
  it, and only for the request it displayed: a late dismissal callback never answers another request or one shown
  elsewhere. With two windows on one session, a dialog is shown in the window whose view asked for it.
- `Form` in the screen registry sets the navigation title and subtitle only when it has them, so a `Form` on a pushed
  screen or in a sheet keeps that screen's title; in the forms registry it always sets them (empty when unset), as at
  `fdc07f2`.
- A sidebar `List` (environment `jsonRenderInSidebar`) uses `List(selection:)` with rows tagged by their
  `InstancePath` (sections' rows and direct rows alike); a native selection looks the path up among the list's planned
  rows (`listRow(at:of:)`), writes that row's value, remembers it as the tapped row (rows sharing a value stay apart)
  and dispatches `press`. A path that is not a row of the list writes nothing; deselecting writes `null`. Tags are
  never parsed. On a compact width the split view collapses into a stack.

### Not supported

`searchable`, an `onAppear`-style lifecycle event, value-typed `NavigationLink`s (SwiftUI-managed pushes), a
`columnVisibility` binding for the split view, and a lookup expression for detail screens (a detail screen shows its
entry's params, or a `repeat` filtered on a selection id).

## Catalogs, registries and the renderer contract

Three catalogs ship: `swiftui` (forms, the default), `swiftui-screen` (general screens, opt-in) and `pdf` (documents,
see [PDF](#pdf)). Component names are SwiftUI-flavoured so a model maps them naturally. All props are optional unless
noted, and optional props accept `null` (models emit it).

### Forms catalog (`swiftui`)

| Component | Props | Events | SwiftUI |
|---|---|---|---|
| `Form` | `title`, `subtitle` | | `Form` (+ navigationTitle), usually the root |
| `Section` | `header`, `footer` | | `Section` |
| `VStack` / `HStack` | `spacing`, `alignment` (leading/center/trailing; top/center/bottom) | | stacks |
| `Text` | `content` (req), `style` (largeTitle, title, title2, headline, subheadline, body, callout, caption, footnote), `color` (primary, secondary, accent, red, orange, green, blue) | | `Text` |
| `TextField` | `label` (req), `placeholder`, `value`, `keyboard` (default, email, number, decimal, phone, url), `contentType` (name, givenName, familyName, email, phone, username, newPassword, password, oneTimeCode, streetAddress, city, postalCode, countryName, organizationName, url), `autocapitalization` (never, words, sentences, characters), `multiline` (bool), `lineLimit`, `disabled`, `checks`, `enabled`, `validateOn` | `submit`, `change` | `TextField` (axis `.vertical` when multiline) |
| `SecureField` | `label` (req), `placeholder`, `value`, `contentType` (password, newPassword, oneTimeCode), `disabled`, `checks`, `enabled`, `validateOn` | `submit`, `change` | `SecureField` |
| `Toggle` | `label` (req), `isOn`, `disabled`, `checks`, `enabled`, `validateOn` | `change` | `Toggle` |
| `Picker` | `label` (req), `selection`, `options` (req: `[{label, value}]`, value string or number), `style` (menu, segmented, inline, wheel, navigationLink), `disabled`, `checks`, `enabled`, `validateOn` | `change` | `Picker` |
| `DatePicker` | `label` (req), `selection` (ISO-8601 string: `YYYY-MM-DD` for date, full ISO datetime otherwise), `components` (date, hourAndMinute, dateAndTime), `minimum`, `maximum` (ISO strings), `style` (automatic, compact, graphical, wheel), `disabled`, `checks`, `enabled`, `validateOn` | `change` | `DatePicker` |
| `Stepper` | `label` (req), `value` (number), `minimum`, `maximum`, `step`, `disabled`, `checks`, `enabled` | `change` | `Stepper` |
| `Slider` | `label` (req), `value` (number), `minimum` (req), `maximum` (req), `step`, `showValue`, `disabled`, `checks`, `enabled` | `change` | `Slider` |
| `LabeledContent` | `label` (req), `value` (string; often `$template`/`$state`) | | `LabeledContent` |
| `Button` | `label` (req), `systemImage` (SF Symbol), `role` (cancel, destructive), `style` (automatic, borderedProminent, bordered, borderless, plain), `disabled` | `press` | `Button` |
| `Divider` | | | `Divider` |
| `BarChart` / `LineChart` / `AreaChart` | `data` (req: array of objects, or `{ data: [...] }`, usually `$state`), `xKey` (req), `yKey` (req), `aggregate` (sum, count, avg), `color` (hex), `height` (default 300), `title`, `valueFormat`, `displayKey`, `otherKey`, `missing` (skip, show), `valueLabelColor`, `valueLabelBackground`, `accessibilitySummary`; `BarChart` adds `labelKey`, `horizontal`, `maxCategories`, `otherLabel`, `otherColor` | `press` | Swift Charts `BarMark` / `LineMark` / `AreaMark` + `LineMark` over `ChartData` |
| `PieChart` | `data` (req), `nameKey` (req), `valueKey` (req), `aggregate`, `donut` (bool), `colors` (hex list, cycled; default palette), `legend` (bool, default true), `height` (default 300), `title`, `valueFormat`, `displayKey`, `otherKey`, `maxCategories`, `otherLabel`, `otherColor`, `valueLabelColor`, `valueLabelBackground`, `accessibilitySummary` | `press` | Swift Charts `SectorMark` over `PieChartData`, legend rows below |

`packages/swift/src/catalog.ts` and `src/charts.ts` are authoritative for prop types; `test/catalog.test.ts` pins the
component and action names (`ARCHITECTURE_COMPONENTS`, `ARCHITECTURE_ACTIONS`). Value-binding props (`value`, `isOn`,
`selection`) take `{ "$bindState": ptr }`. Chart `press` dispatches with the tapped datum (`$datum`). Forms actions:
`setState`, `pushState`, `removeState`, `resetForm`, `submit`, `showAlert`, `openURL`.

### Screen catalog (`swiftui-screen`)

General screens and whole apps, opt-in. Same spec grammar and actions as forms, plus `repeat`; the root may be any
component. Components:

- every forms and chart component, with their forms props;
- layout: `ScrollView`, `ZStack`, `Grid`/`GridRow` (native SwiftUI grid), `Spacer`, `Card` (`press`),
  `DisclosureGroup` (bindable `isExpanded`);
- display: `Markdown` (inline; links run the `openURL` action when the `JSONRenderURLPolicy` allows them), `Link`
  (the same for one link; disabled when a scheme-based policy rejects its URL), `Label`,
  `Icon`, `Image` (SF Symbol, bundled asset name or `https` URL), `Badge`, `ProgressView`, `WebView` (an `https` page or
  fixed HTML behind `JSONRenderWebViewPolicy`; see [Web content](#web-content)), `Map` (SwiftUI MapKit; see
  [Maps](#maps));
- actions: `Button`, `ShareLink` (one `url` or `text` to the system share sheet; also a `ContextMenu` item), `ContextMenu`, `SwipeActions`;
- collections: `List` (`style`, bindable `selection`; `press`, `delete`, `refresh`, `endReached`), `LazyVStack`,
  `LazyHStack` and `LazyVGrid` (fixed `columns` 1 to 6, or adaptive `minColumnWidth`), each with `endReached`;
- app structure: `NavigationStack` (bindable `path`), `NavigationDestination`, `NavigationLink` (`press`),
  `NavigationSplitView`, `TabView` (bindable `selection`), `Tab`, `Sheet` (bindable `isPresented`, `item`),
  `ToolbarItem` and `Menu` (see [Navigation](#navigation)).

Screen-only props: `VStack`/`HStack` `spacing` takes tokens, `Text` gains `weight`/`alignment`/`lineLimit` and drops
`color` (colour it with `foreground`), `Button` gains `fullWidth`. `Picker` options gain `systemImage` (a symbol before the label;
alone in a segment, with the label as its VoiceOver label), and a segmented `Picker` outside a `Form` shows no title
(the forms catalog always shows it, since its pickers are in a `Form`). Screen-only actions: `push`, `pop`, `popToRoot`,
`selectTab`, `present`, `dismiss`; `submit` takes `scope`. They act as such in a session with
[screen semantics](#screen-semantics), which rendering with `ComponentRegistry.screen` gives.

### Styling

Styling is a fixed token set (spacing `none, xs, sm, md, lg, xl`; corner radius `none, sm, md, lg, xl, full`; colours
`primary, secondary, accent, success, warning, danger, background, surface, surfaceSecondary, separator`; border widths
`thin, regular, thick`; shadows `none, sm, md, lg`) and fourteen modifier props every screen component accepts. Twelve
are applied by the renderer outside the component in this order: `padding`, `aspectRatio` (a ratio box),
`frame` (fixed `width`/`height`, min/max points or `"fill"`, alignment), `background`, `border`, `cornerRadius`
(clips), `shadow`, `offset`, `foreground`, `opacity`, `accessibilityLabel`, `accessibilityHidden`; `animation` and
`transition` wrap the whole element (see [Animation](#animation)). Values resolve through `JSONRenderTheme`
(environment, host-themeable); `full` is always a capsule. Unknown tokens and malformed values read as absent; sizes
are clamped to finite, non-negative points, ratios to 0.1–10 and offsets to ±1,000. The `border`, `aspectRatio` and
`offset` objects are strict like the validator's: an unknown member (or, for `border`, a width outside 0–20) drops
the prop. The
prompt describes the modifiers once; `docs/system-prompt-screen.sample.txt` is checked in and tested for freshness.

The order decides what each layer covers:

```mermaid
flowchart LR
  P[padding] --> AR[aspectRatio box] --> F[frame] --> B[background] --> BD[border] --> R[cornerRadius clip] --> SH[shadow] --> OF[offset] --> FG[foreground] --> O[opacity] --> A[accessibility]
```

- The aspect ratio box (`AspectRatioLayout`) holds the padded content and the frame sizes the box, so `maxHeight`
  bounds a ratio and a fixed frame fixes it. The box, not the content, sets the size, so an `Image` keeps its size
  through loading, loaded and failed states; the content is proposed the box and clipped to it. With nothing offered
  on either axis the box takes the content's ideal width, except for a remote `Image`, whose ideal size changes with
  its phase: that box is a fixed 100 points wide.
- `width`/`height` become the axis's min and max of the one flexible frame, so min/max/fixed combinations always
  satisfy min ≤ max and count as one frame.
- Background and border are drawn in the corner radius shape (`ElementShape`, an insettable rounded rectangle or
  capsule) inside the clip; the border is the ring between the shape and the shape inset by the width
  (`BorderRing`, filled even-odd) over the content, inside the edge, so it never changes size and the clip never
  cuts it. A width of half the short side or more fills the shape, where a stroke would collapse to nothing.
- The shadow comes after the clip, so it shows outside the rounded shape. The offset comes after the shadow, so the
  shadow moves with the element; it changes drawing only, never layout.

Padding, background, border, clip, shadow, offset, opacity and accessibility are always applied, with a neutral value
when unset (zero padding, no fill, no stroke, unbounded clip, a clear zero-radius shadow, a zero offset, full
opacity, disabled accessibility overrides), so they never change the element's structural identity. `aspectRatio`,
`frame` and `foreground` have no neutral form (an always-on flexible frame or ratio box makes nested stacks
re-measure exponentially; any foreground, `.primary` included, replaces an inherited hierarchical style such as
`.secondary`), so each is applied only while it resolves to a valid value. Gaining or losing one rebuilds the
element's subtree once; values survive because bound values live in state and unbound ones in the session, and only
focus and scroll position reset. Applied frames and ratio boxes share `RenderLimits.maxNestedFrames` (an element with
both counts once); an unset expression, `null` or a value without a valid size or ratio is none.

### Animation

`animation` (a curve token `default, smooth, snappy, bouncy, easeInOut, linear, none`, or `{ curve?, duration? }` with
0.05–2 s) and `transition` (`opacity, scale, slide, moveTop, moveBottom, moveLeading, moveTrailing`) animate state
changes only. The mechanism is a custom transaction key, not `.animation(_:value:)`, which would need a value covering
everything the subtree reads:

- `StateStore` runs every commit (the write, the session hook's re-plan and the host observers) inside
  `withTransaction(\.jsonRenderStateChange, true)`. The key-path form keeps the enclosing transaction, so a host's
  `withAnimation { store.set(…) }` keeps its animation. `StateStore.withoutAnimation(_:)` sets a task-local
  (`StateStore.animatesWrites`) under which commits run with the key cleared to `false` (not just unset, since the write
  may sit inside another commit's marked transaction). Being task-local, it reaches the chains started inside it:
  continuous input (`ComponentContext.binding(…, animates: false)`, used by text fields and `Slider`) wraps the write,
  its validation and its `change` emit, so the `change` chain and the watchers the commit starts don't animate either.
- Spec assignment (the assignment and the whole reconciliation, seeding included) runs in a transaction with every
  relevant key set explicitly: no animation, `disablesAnimations`, not a state change, animation off. An empty
  `Transaction()` would not do: keys it leaves unset are taken from the enclosing transaction.
- `ElementView` (screen registries) applies `ElementMotionModifier` and `.transition(…)` to every rendered element,
  with neutral values when the props are unset (no transaction change; `.opacity`, SwiftUI's default transition), so
  neither prop changes structural identity. The modifier's `.transaction` sets the element's curve on marked
  transactions, and records `none` as `jsonRenderAnimationOff` (a curve clears it). `none` applies whatever Reduce
  Motion says, and also strips a host animation from unmarked changes. It is mirrored in the environment
  (`EnvironmentValues.jsonRenderAnimationOff`) for animations views add themselves. Ancestors' transaction closures run
  first, so the nearest `animation` wins. Nothing is injected when the transaction has `disablesAnimations`.
- A view being inserted has no transaction of its own to change (its `.transaction` closures don't run, and modifiers
  on a `Group` are copied onto the inserted child), so a `transition` without an animated ancestor is the parent's
  job. `transitionWatch(of:)` lists the planned children with a `transition` prop that render now (visibility only,
  without reading their items). `TransitionFallback` keeps the previous list in `@State` and counts the updates in
  which a child entered or left with a transition: an entering child's `transition` is resolved then (with its item
  when the expression reads `$item` or `$index`; a literal token needs no state), a leaving child's is what it last
  rendered with (`renderedTransitions`, recorded by the child's `ElementView`). Children that stay shown never count,
  so reordering or a `transition` changing on a mounted child does nothing. A `.transaction(value:)` on that count sets
  `.default` on a marked transaction with no animation, no `jsonRenderAnimationOff` and no `disablesAnimations`.
  `transitionParents` (the planned containers with such a child) is collected in `refreshNodes` from the plan's own
  children, so the work is bounded by the render limits and unreachable elements cost nothing. `JSONRenderView` does
  the same for a root with `visible` and `transition`.
- `FieldContainer` fades its validation message in with `ValidationMessageAnimation`: `.default` unless the
  transaction is continuous input (`jsonRenderContinuousInput`, set on commits under `withoutAnimation`, so a
  `validateOn: "change"` error appears at once while typing), inside `none`, under Reduce Motion or with
  `disablesAnimations`. A curve already on the transaction is kept.
- Reduce Motion: the element's curve is not applied (changes jump unless the host animates them; `none` still removes
  the host's animation) and every transition becomes `.opacity`.
- `Text` `contentTransition: "numericText"` applies `.contentTransition(.numericText(value:))` when the content
  resolves to a number, `.numericText()` otherwise (SwiftUI's default roll, counting up; no direction guessed from formatted text), only when set (on a leaf
  Text, so switching it rebuilds nothing below).

```mermaid
flowchart TD
  W["StateStore commit"] -->|"marked unless withoutAnimation"| T["Transaction<br/>jsonRenderStateChange"]
  T --> E1["ancestor ElementMotionModifier:<br/>its curve"]
  E1 --> E2["parent: default curve if a<br/>transitioning child changed"]
  E2 --> E3["nearer animation:<br/>its curve wins"]
  E3 --> V["inserted / removed views<br/>use their .transition"]
```

### URLs and images

URLs from specs are untrusted. `JSONRenderURLPolicy` (environment, `.jsonRenderURLPolicy(_:)`) decides each link by
`Source` (`markdownLink`, links tapped in `Markdown`; `link`, a tapped `Link`, which `standard` limits to `linkSchemes`,
`https` and `mailto`; `webView`, a link tapped in a `WebView`) as `allow`,
`reject` (inert, a warning is logged) or `handled` (the
host took it). Default: `http`, `https`, `mailto`, case-insensitive. `ShareLink`s don't use it: the system sheet
opens without a callback, so the share is decided when the button is drawn, by `JSONRenderSharePolicy`
(`.jsonRenderSharePolicy(_:)`), a pure `(Request) -> Bool` or `allowedSchemes` / `allowsText` (default `https` with a
host, and text; `.disabled`). Limits come first and count Unicode scalars with a ceiling of three UTF-8 bytes per scalar,
as the TS validator does: text 4,000, subject 200, message 1,000. A context menu draws a `ShareLink` item with the
registry's renderer (`ShareItem`: built-in with the share policy, the host's override, or left out when unregistered). The explicit `openURL` action is not filtered: a
host handler or `FormSession.urlOpener` decides what it opens. `Source` is an open struct, so more sources can be added;
`switch` over it with a `default`.

`Image` shows SF Symbols (`systemName`), images bundled with the app (`name`, looked up in
`jsonRenderImageBundle`, the main bundle by default) and remote images (`url`). Names shaped like paths or URLs (a
leading `/` or `~`, a `..` segment, `\` or `:`) are refused; asset-catalog folder namespaces (`Icons/star`) are allowed.
A missing asset falls back to `systemName`, then to a placeholder symbol. An element with both `name` and `url` shows
`name` and never fetches.

Image URLs have their own policy, `JSONRenderImagePolicy` (`.jsonRenderImagePolicy(_:)`): showing an image contacts its
server without a tap, so link policies, which may route URLs on `handled`, never see them. Default: `https` with a host,
any host unless `allowedHosts` is set. URLs over 2,048 UTF-8 bytes, as written or once percent-encoded, are refused
first.

`RemoteImage` loads in a `.task(id:)` keyed by the URL, the policy's id, the loader's id and timeout, and the laid-out
size in pixels (rounded up to 64). A change of URL, policy or loader cancels the running load and hides the previous
result. A change of size or content mode decodes again from the source bytes the view kept (sources up to 4 MB), or loads
them again; the current image stays meanwhile and stays if that fails. Loads and decodes go through a shared limiter
(four at a time). There is no shared decoded-image cache: a loader's answer can depend on the policy and on the user it
authenticates as, so pixels live only in the view that loaded them (at most 2,048 × 2,048 pixels each).

```mermaid
flowchart LR
    url["Image url"] --> policy{"JSONRenderImagePolicy"}
    policy -- reject --> failed["failure state:<br/>systemName or photo symbol"]
    policy -- allow --> limiter["limiter<br/>(4 at a time)"]
    limiter --> loader["JSONRenderImageLoader<br/>(off the main actor, timeout)"]
    loader -- "redirect" --> policy
    loader -- "error / timeout" --> failed
    loader -- bytes --> decode["ImageIO: ≤ 40 MP,<br/>decoded at the shown size, ≤ 2,048 px"]
    decode -- "not an image" --> failed
    decode --> shown["resizable Image,<br/>contentMode fit / fill"]
```

The built-in loader uses its own `URLSession` (ephemeral, no cookie or credential storage, cookies neither sent nor
accepted, its own memory `URLCache`) and a per-task delegate that asks the image policy about each redirect and refuses
authentication challenges other than server trust. While loading, the frame shows a `ProgressView` on
`surfaceSecondary`. The validator reports `name` together with `url` as an error, and warns about an `Image` with no
source and about a literal `url` that is not `https`.

### Web content

`WebView` (`url` or `html`, `height`) wraps WebKit's SwiftUI `WebView(page)` around a `WebPage` built per element
(`WebPageFactory`), rebuilt when the content or the policy's id changes. `JSONRenderWebViewPolicy`
(`.jsonRenderWebViewPolicy(_:)`) decides which pages load: `https` with a host by default, `allowedHosts`, a closure, or
`.disabled` (a placeholder, no `WebPage` at all); `allowsHTML` and `allowsJavaScript` opt in or out. JavaScript runs only on
`url` pages (`WebViewComponent.runsJavaScript`): fixed `html` never runs scripts, since WebRTC and other script APIs can
open connections a content rule list doesn't see.

The page's configuration is fixed: `WKWebsiteDataStore.nonPersistent()` per page, `deviceSensorAuthorization` denying
everything, `allowsContentJavaScript` from `runsJavaScript` (with it on, a document-start user script replaces
`navigator.geolocation` and makes `getUserMedia` / `getDisplayMedia` reject), and for `html` no subresource loads and an
`about:blank` base URL. `WebContentRules` adds a content rule list, compiled once per rule set (identified by an FNV-1a
hash of its JSON, concurrent first requests waiting on the one compile in flight) and awaited before the `WebPage` exists, so nothing loads unprotected; a compile error is the failure
state. Fixed `html` blocks `^https?://` and `^wss?://`; a `url` page under `allowedHosts` blocks the same and then
`ignore-previous-rules` for each host and its subdomains, matching the whole authority (`host/` or `host:<digits>/`,
subdomain labels without `/:@?#`), then blocks any URL with `@` in its authority again; other pages get none. The
navigation policy refuses URLs with credentials too. Tapped links go to the page's `WebPageLinks`, created with each
`WebPage` and invalidated when the page is replaced or its view disappears (withdrawing its pending confirmation with
`FormSession.cancelConfirmation(_:)`). It reads the element's `WebLinkRouter`, updated on each render (context, current
`JSONRenderURLPolicy`): it drops links once the page is invalid, the element's lifetime ended or its key left the spec,
throttles to one a second, and when the page runs JavaScript asks `requestConfirmationIfIdle` (which never replaces a
pending confirmation; the link is dropped then). A cancelled confirmation mutes the page for its lifetime. Then the URL
policy (`.webView`) and `openURL`. A `SilentDialogs` presenter
drops alerts and cancels confirms, prompts and file pickers; the SwiftUI view turns off link previews, back/forward
gestures and element fullscreen.

```mermaid
flowchart TD
    action["navigation action"] --> dl{"download, or no URL?"}
    dl -- yes --> cancel["cancel"]
    dl -- no --> link{"link activated?"}
    link -- yes --> open["cancel; page links: live page and element,<br/>≤ 1 per second, confirm if JS (never replacing one),<br/>current URL policy (.webView), openURL"]
    link -- no --> win{"new window or form?"}
    win -- yes --> cancel
    win -- no --> blank{"about:blank / about:srcdoc?"}
    blank -- yes --> allow["allow"]
    blank -- no --> html{"html content?"}
    html -- yes, any frame --> cancel
    html -- no --> policy{"JSONRenderWebViewPolicy"}
    policy -- allow --> allow
    policy -- reject --> cancel
```

Responses WebKit can't show are cancelled. The element is `height` points tall (default 300, clamped to 50-2,000),
shows a `ProgressView` until the load's events finish, and "Couldn't load this page" when the load throws (a refused
redirect included). `html` is capped at 100,000 UTF-8 bytes and a `url` at 2,048. The validator reports both or neither
of `url` and `html` and oversized html as errors, a literal non-`https` url and `<script>` in html as warnings.

### Maps

`Map` (`MapComponent`) is a SwiftUI MapKit `Map(position:interactionModes:selection:)`. The camera is a region around
the centre with `span` degrees both ways (default 0.05, clamped to 0.0005-180), or `.automatic` (framing the markers)
when the centre is out of range; with neither the element shows "Map unavailable". The position is view state set on
appear and reset whenever the spec's camera changes, so an interactive map the user panned moves back when the spec moves
it. `interactive` (default `false`) switches `interactionModes` between `[]` and `.all`.

`markers` resolve like any prop (usually `$state`); `MapComponent.pins` keeps objects with finite coordinates in range
and stops at 100. Each pin is a `Marker` identified and tagged by its unique `id` (string or number), else by its
position (`PinID`), so reordering keeps annotations and selection; with an existing SF Symbol glyph and a
colour-token tint. When the element has `on.press`, the map's selection is bound: a selected marker emits `press` with
`datum` = the marker object plus `index` (read with `$datum`, as for chart presses), and the selection is cleared so the
same marker can be tapped again. No `UserAnnotation` is added unless `jsonRenderMapShowsUserLocation` is set; nothing
requests location authorization.

### Component registries

`ComponentRegistry.standard` renders the forms catalog and ignores modifier props. `ComponentRegistry.screen` is the
standard renderers plus the screen renderers with `appliesStyleModifiers = true`; the modifiers apply to every element,
host components included, except components that need them inside a tappable area (`Card`) and apply them themselves.
Renderers shared by both registries (`Text`, `VStack`, `HStack`, `Button`) take a `CatalogVariant` at registration and
read only that catalog's props (forms `Text` keeps its `.primary` default). Hosts register or replace components by
type name (`register(_:acceptsChildren:content:)`, `registering`, `unregister`, or `.jsonRenderComponent(_:)` scoped to
a view hierarchy) and choose the registry with `.jsonRenderRegistry(_:)`. On the bridge side the screen catalog is
`JSONRenderBridge.Catalog.screen`.

### Renderer contract

`pnpm gen:contract` writes, from the TS catalogs (`src/contract.ts`, `src/contract-swift.ts`), per component: prop
keys, enum string values, events, whether it takes children, bindable props, plus the screen modifiers and tokens, as
Swift for the test target (`Tests/JSONRenderSwiftUITests/Generated/CatalogContract.generated.swift`); `pnpm test`
fails when the checked-in file is stale. Each built-in renderer is registered with a hand-declared `ComponentContract`
(its `acceptsChildren` also drives the `ChildPolicy`). `ContractTests` assert declared equals generated for both
registries, and (DEBUG only, through a task-local hook in `Props`) render every component of each registry with that
catalog's sample props and record the keys only that component reads (its child is not recorded), to catch unread or
undeclared props per registry. The shared chart model's `BarChart`-only reads for line, area and pie charts
(`horizontal`, `labelKey`, `maxCategories`) are pinned exactly as a compatibility exception.
`InteractionContractTests` (macOS) drive each component with events or bindable props through its real control (AppKit
views, or SwiftUI accessibility nodes with `AXEnhancedUserInterface`) and require every declared event to dispatch and
every bindable prop to write its `$bindState` path.

## JS bridge API (`globalThis.JSONRenderBridge`)

Object arguments may be plain JS values or JSON strings (`compilerPush`'s chunk is raw stream text, never parsed).
Return values are plain JSON-serialisable values. The Swift SDK calls everything through `invoke`, which takes a JSON
array of arguments and returns a JSON string `{"result": ...}` or `{"error": {"message", "stack"}}`. `catalog` selects
`"swiftui"` (forms, the default), `"pdf"`, `"swiftui-screen"` (screens), or a catalog the bundle added with
`installBridge`; an unknown name throws `Unknown catalog: <name> (expected swiftui | pdf | swiftui-screen | ...)`,
listing the available names.

```ts
version(): string
systemPrompt(options?: { catalog?, customRules?: string[], mode?: "standalone" | "inline" }): string
buildUserPrompt(input: { prompt: string, currentSpec?: Spec|null, state?: object|null, maxPromptLength?: number }): string
catalogManifest(options?: { catalog? }): { components: string[], actions: string[] }
jsonSchema(options?: { catalog?, strict?: boolean }): object      // strict: true throws
validateSpec(spec, options?: { catalog?, hostValidators?: string[], hostActions?: string[] }):
  { valid: boolean, issues: { severity, message, path?, code? }[] }
autoFixSpec(spec, options?: { catalog? }): Spec
createCompiler(initial?: Spec): number                    // returns handle
compilerPush(handle, chunk: string): { spec: Spec, newPatches: Patch[] }
compilerFinish(handle): Spec                               // flushes trailing line, frees handle
compilerDispose(handle): void                              // frees an abandoned compiler without flushing; no-op for unknown handles
invoke(method: string, argsJSON?: string): string          // {"result"} or {"error"} envelope; "Unknown bridge method" for bad names
```

- `jsonSchema` describes the spec (root, elements map, state); per-component props are described by the system prompt
  and checked by `validateSpec`. `strict: true` throws: strict structured-output schemas need fixed keys with
  `additionalProperties: false`, and a spec keys `elements` and `state` by model-chosen names.
- `validateSpec` runs core `validateSpec`, the catalog grammar and per-component prop and action-param schemas; issue
  `code`s are listed in `packages/swift/src/validate.ts`. `hostValidators` and `hostActions` name the host's custom
  check types and actions so they aren't reported as unknown. The PDF form-field checks run for the built-in `pdf`
  catalog only (a `Symbol.for` marker on `pdfCatalog`), never because a catalog has a `FieldSet` component.
- `buildUserPrompt` and the stream compiler are catalog-agnostic.

The API object is built by `installBridge(options?: { catalogs?: Record<string, Catalog> })`, exported from
`@json-render/swift/bridge` (`src/bridge.ts`) with the types `Catalog`, `CatalogName`, `CatalogOptions` and
`InstallBridgeOptions`. It merges `catalogs` after the built-ins, installs `globalThis.JSONRenderBridge` (replacing any
previous one) and returns the API. A custom name equal to a built-in (`swiftui`, `pdf`, `swiftui-screen`) or a value
that is not a catalog (made with `defineCatalog`) throws. Importing the module installs nothing; the shipped bundle's
entry `src/bridge-entry.ts` calls `installBridge()`. An app with its own catalogs bundles its own entry the same way.

### Bundle

esbuild IIFE of `src/bridge-entry.ts`, `platform: neutral`, target `safari18`,
`define: { "process.env.NODE_ENV": "\"production\"" }`, bundling zod (English locale only). It loads in a bare
`JSContext`: no `fetch`, `structuredClone`, `TextEncoder` or `setTimeout`; the bundle banner stubs `console` when it is
missing. The vitest suite evaluates the built IIFE in a bare `node:vm` context with no globals to prove this.
`pnpm test` first runs `pnpm check:bridge`, which rebuilds the bundle and `fixtures/bridge/test-catalog-bridge.js` into
a temporary directory and fails if the checked-in copies differ.

### Swift side

`JSONRenderBridge` is an actor that loads `json-render-bridge.js` from `Bundle.module` (`init()`) or evaluates a custom
script (`init(script:sourceURL:)`, which must install `globalThis.JSONRenderBridge`). All JavaScript of every bridge
instance runs on one shared serial queue (the actors' executor) in one JavaScriptCore virtual machine, so
JavaScriptCore is never used concurrently. JavaScript exceptions surface as `JSONRenderBridgeError.javaScript(message:stack:)`.
It exposes typed `systemPrompt`, `buildUserPrompt`, `catalogManifest`, `jsonSchema`, `validateSpec` (with
`hostActions`/`hostValidators`), `autoFixSpec` and `makeStreamCompiler` (a `SpecStreamCompiler`).

`JSONRenderBridge.Catalog` is an open `RawRepresentable` struct, so an app declares
`static let database: Self = "database"` for a catalog its script adds. `allCases` lists the built-ins
(`.swiftui`, `.pdf`, `.screen`); `init?(rawValue:)` is failable but never fails; an exhaustive `switch` needs a
`default`.

## PDF

`JSONRenderPDF` renders specs built from the `@json-render/react-pdf` catalog (the bridge's `pdf` catalog) to PDF. Its
contract is `docs/PDF.md`; fillable AcroForm fields are `docs/PDF-FORMS.md`. It reuses the runtime's `Spec`,
`JSONValue`, expressions and visibility (including `repeat`, `$item` and `$index`) but not `FormSession`.

- `PDFRenderer(options:)` with `render(_:)` (bytes) and `renderResult(_:)` (bytes, page count, and anything dropped,
  clipped or truncated). Options: a shallow `state` override, an image loader (`PDFImageLoader`), a per-image timeout,
  image byte/pixel/concurrency limits, and `maxPages`.
- Pipeline: resolve (state, expressions, visibility, `repeat`), load images, measure and lay out (Core Text, top-left
  points), paginate, draw (Core Graphics PDF context). Pagination completes before drawing, so `PageNumber` knows the
  total. Element depth and count budgets drop and report runaway specs.
- Partial specs render whatever resolves; an empty spec yields one blank A4 page. Rendering checks for cancellation
  between stages and pages.
- `JSONRenderPDFView(spec:)` is a PDFKit preview that re-renders when the spec changes and keeps the last good document
  on screen meanwhile.
- Charts render through the same `ChartData` model as SwiftUI.

## Testing

- **Parity**: `fixtures/parity/*.json` are generated from `@json-render/core` and asserted by the Swift tests
  (`ParityTests`, `RepeatParityTests`, `RepeatUIParityTests`).
- **Contract**: `ContractTests` and `InteractionContractTests` (see [Renderer contract](#renderer-contract)).
- **Plain forms**: `PlainFormCompatibilityTests` drive scripted scenarios through the public API (change, blur and
  submit validation, a throwing submit with `onError`, a scoped reset, hidden fields, a same-root streamed update with
  local edits, the same document assigned again, watchers, confirmations with follow-ups, state observation, fields
  kept across a new root, a submit inside a `Form`, a watcher's 20-step async workflow, a submit with a `scope` param,
  host actions named like the navigation actions) and compare them with baseline traces recorded from `fdc07f2`.
  `PlainFormDifferentialTests` run 200 seeded random plain forms whose chains use the navigation names as host
  actions and `scope`/`$target`-like params against a reference of the `fdc07f2` semantics (handler calls, validation
  records and state after every step).
- **Scaling**: `KeystrokeScalingTests` count the write path for 1,000 and 4,000 rows; `PointerIndexTests` check
  `PointerIndex` against full scans; `RoundFiveTests` count the list-rule steps.
- **Prompts**: the TS tests compare `docs/system-prompt*.sample.txt` with the generated prompts (`gen:prompt`).
- **Platforms**: the Swift tests use Swift Testing; they run with `xcodebuild test` on an iOS 26 simulator and with
  `xcrun swift test` on macOS.
  - On macOS 26, synthesizing input on the toolbar tab bar (an accessibility press or a mouse event) makes the test
    process exit silently a little later, so tests drive the macOS tab bar only through state.
  - In the iOS SwiftPM test bundle's host process UIKit starts a presentation (the host controller gets a presented
    controller) but its transition never runs, so the presented content is never attached to a window, whether or not
    the process reports a window scene; a plain SwiftUI sheet behaves the same. Hosted iOS tests put a presented
    controller's view in the window themselves to check its content; such a sheet never appears, so its dialog
    presenter never becomes ready there. Real input (presenting, typing, confirming,
    swiping a sheet away, the tab bar, a link and the back button, a sidebar on a compact width, a toolbar menu, a
    full-screen cover) is covered by `ios/FormDemoUITests/NavigationUITests` on the demo app, launched with a screen
    spec in `JSONRENDER_SCREEN_FIXTURE` (the app then shows only that spec, `ScreenFixtureView`).
    `ScreenModeUITests` cover the demo's Screens mode.
  - SwiftUI's `TabView` uses `UITab`s on iOS 27 and view controllers on iOS 26.1; the hosted tab test drives either
    through the tab bar controller's delegate.
  - A path change made while a stack's pop transition runs is dropped by SwiftUI; the session rebuilds the stack once
    the transition is over ([Rendering](#rendering)), and the hosted tests assert the visible destination on both
    platforms. The iOS hosted tests pop with the back button's animation (`popNow`), since UIKit starts a popped
    screen's disappearance at once only then.

## Demo app (`ios/FormDemo`)

An iOS 26 app with three modes: **Form** asks a model (OpenAI or Claude, chosen in Settings) for a form and renders the
streamed JSONL live; **Document** does the same with the PDF catalog and shows a live PDF preview; **Screens** does
the same with the `swiftui-screen` catalog and `ComponentRegistry.screen`, handles the screen's host actions
(`ScreenHost`), and runs a spec that brings its own navigation full screen. The system prompt
comes from the bridge and the user prompt from `buildUserPrompt`, so follow-up prompts edit the current spec. API keys
come from the Keychain (entered in Settings), else the `OPENAI_API_KEY` / `ANTHROPIC_API_KEY` environment
variables. Offline examples (`fixtures/specs`, `fixtures/pdf`, `fixtures/screens`) and recorded streams work without a
key. Details: `ios/README.md`.
