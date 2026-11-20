# json-render for Swift — prototype architecture & contract

This is the binding contract between the TypeScript package, the Swift SDK and the demo app.
Background research: `docs/research.md`. Upstream checkout (read-only reference): `/Volumes/External/Developer/json-render`.

Scope: **forms**. Prove that an LLM can generate a json-render spec targeting a SwiftUI catalog,
and that a native Swift SDK renders it with two-way data binding, actions, validation and visibility.
A second module, `JSONRenderPDF`, renders specs from the `@json-render/react-pdf` catalog to PDF; its
contract is `docs/PDF.md`. Documentation site: `apps/docs` (`pnpm docs:dev`, `pnpm docs:build`).

## Repository layout

```
json-render-ios/
  package.json, pnpm-workspace.yaml     # pnpm workspace root (Node >= 24, pnpm 11)
  packages/swift/                       # @json-render/swift (TypeScript)
    src/schema.ts                       # defineSchema(...) for the SwiftUI spec
    src/catalog.ts                      # component + action definitions (zod v4)
    src/screen-catalog.ts               # swiftui-screen components (composes the forms + chart definitions)
    src/screen-style.ts                 # style tokens + modifier props shared by every screen component
    src/screen-schema.ts                # screen prompt template, rules and JSONL example
    src/screen-navigation.ts            # app-structure components (stack, tabs, split view, sheet, toolbar) + screen actions
    src/navigation-validate.ts          # navigation warnings (code "navigation") for the screen catalog
    src/prompt-sections.ts              # prompt sections shared by the forms and screen templates
    src/contract.ts, src/contract-swift.ts  # native renderer contract, written as Swift for the Swift tests
    src/index.ts                        # public exports (schema, catalog, prompt helpers, PDF catalog)
    src/pdf.ts                          # PDF schema + catalog (upstream @json-render/react-pdf definitions)
    src/validate.ts                     # catalog-generic spec validation / autofix
    src/bridge.ts                       # installBridge() -> globalThis.JSONRenderBridge (@json-render/swift/bridge)
    src/bridge-entry.ts                 # entry of the shipped bundle: installBridge() with the built-in catalogs
    scripts/build-bridge.mjs            # esbuild IIFE -> dist/json-render-bridge.js, copies into Swift Resources;
                                        #   also builds fixtures/bridge/test-catalog-bridge.js
    scripts/gen-parity-fixtures.ts      # runs @json-render/core over cases -> fixtures/parity/*.json
    scripts/gen-system-prompt.ts        # docs/system-prompt*.sample.txt (forms, screen, PDF)
    scripts/gen-swift-contract.ts       # Tests/JSONRenderSwiftUITests/Generated/CatalogContract.generated.swift
                                        #   (--check: fail when stale; run by pnpm test)
    test/                               # vitest
  fixtures/
    specs/*.json                        # hand-authored sample form specs (also bundled in the demo as offline examples)
    screens/*.json, *.jsonl             # hand-authored swiftui-screen specs (validated by TS, rendered by Swift tests)
    parity/*.json                       # generated: expected results from @json-render/core
    pdf/*.json, pdf/reference/          # PDF fixture specs + upstream react-pdf reference renders
    bridge/test-catalog-bridge.js       # generated: bridge with an extra "test" catalog (Swift tests)
  swift/JSONRender/                     # Swift package (SDK), iOS 26, Swift 6 language mode
    Package.swift
    Sources/JSONRenderSwiftUI/
      Resources/json-render-bridge.js   # copied by build-bridge.mjs (checked in)
    Sources/JSONRenderPDF/              # native PDF renderer (see docs/PDF.md)
    Tests/JSONRenderSwiftUITests/, Tests/JSONRenderPDFTests/
  ios/                                  # demo app; XcodeGen project.yml -> FormDemo.xcodeproj
  apps/docs/                            # documentation site (Astro + Starlight)
  docs/
```

Toolchain: Xcode 27 (`xcodebuild`, `xcrun swift`). NOTE: `swift` on PATH is a swiftly 6.3 toolchain — use
`xcrun swift` / `xcodebuild` so the Xcode SDK is used. iOS simulator runtimes: iOS 26.2 and 27.0.
XcodeGen is installed (`/opt/homebrew/bin/xcodegen`). esbuild is not global — add as devDependency.

## Division of responsibility: JS vs Swift

| Concern | Where | Why |
|---|---|---|
| Catalog / schema definition, system prompt, user prompt (edit mode) | TS → JS bundle in JSC | reuse `@json-render/core` `catalog.prompt()` / `buildUserPrompt()` verbatim |
| JSONL patch stream compilation | JS bundle (`createSpecStreamCompiler`) | reuse core; exact semantics |
| Spec structural validation / autofix, catalog (zod) validation | JS bundle | reuse core + zod |
| Rendering, state store, expression resolution, visibility, field validation, action dispatch | **native Swift** | hot path on every keystroke; must be synchronous & observable |

Native runtime semantics MUST match `@json-render/core`. This is enforced by parity fixtures generated
from core (`fixtures/parity/*.json`) and asserted in Swift tests.

## Spec format (unchanged from json-render core)

Flat element map. Stream format from the LLM: JSONL, one RFC 6902 patch per line.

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

Element fields: `type`, `props`, `children` (keys), optional `visible`, `on`, `watch`, `repeat`. `repeat` is
parsed into `Element.repeat` and expanded by both renderers (see Repeat below). The screen schema declares it; the
forms schema doesn't (its prompt never mentions it, its validator warns about item scopes). `slots` is out of
scope (parsed and ignored gracefully). The TS schema MUST declare `state`, `on`, `visible`,
`watch` so zod validation does not strip them (the RN schema has this bug — see research §1).

## Expressions (props, action params, check args)

- `{ "$state": "/ptr" }` read (RFC 6901 JSON Pointer)
- `{ "$bindState": "/ptr" }` read + two-way write path (inputs)
- `{ "$cond": <VisibilityCondition>, "$then": x, "$else": y }`
- `{ "$template": "Hello ${/form/name}" }`
- `{ "$item": "field" }`, `{ "$index": true }`, `{ "$bindItem": "field" }` resolve inside a `repeat` scope
  (`RepeatScope`; parity-tested with `fixtures/parity/repeat.json` and `repeat-ui.json`) and to absent outside one,
  as in core.
- Out of scope: `$computed` (resolves to absent, no crash).

## Visibility

Element-level `visible`: boolean | `{ "$state": ptr, eq|neq|gt|gte|lt|lte, not? }` | array (AND) |
`{ "$and": [...] }` | `{ "$or": [...] }`. Exactly core's `evaluateVisibility` semantics (incl. truthiness when
no operator). Hidden fields are excluded from validation.

## SwiftUI catalog (v1)

Component names are SwiftUI-flavored so the LLM maps them naturally. All props optional unless noted.
Zod props must be nullable-friendly like the RN catalog (LLMs emit `null`).

| Component | Props | Events | SwiftUI |
|---|---|---|---|
| `Form` | `title`, `subtitle` | — | `Form` (+ navigationTitle) — usually root |
| `Section` | `header`, `footer` | — | `Section` |
| `VStack` / `HStack` | `spacing`, `alignment` (leading/center/trailing; top/center/bottom) | — | stacks |
| `Text` | `content` (req), `style` (largeTitle,title,title2,headline,subheadline,body,callout,caption,footnote), `color` (primary,secondary,accent,red,orange,green,blue) | — | `Text` |
| `TextField` | `label` (req), `placeholder`, `value`, `keyboard` (default,email,number,decimal,phone,url), `contentType` (name,givenName,familyName,email,phone,username,newPassword,password,oneTimeCode,streetAddress,city,postalCode,countryName,organizationName,url), `autocapitalization` (never,words,sentences,characters), `multiline` (bool), `lineLimit`, `disabled`, `checks`, `validateOn` | `submit`, `change` | `TextField` (axis .vertical when multiline) |
| `SecureField` | `label` (req), `placeholder`, `value`, `contentType`, `disabled`, `checks`, `validateOn` | `submit`, `change` | `SecureField` |
| `Toggle` | `label` (req), `isOn`, `disabled`, `checks`, `validateOn` | `change` | `Toggle` |
| `Picker` | `label` (req), `selection`, `options` (req: `[{label, value}]`, value string\|number), `style` (menu,segmented,inline,wheel,navigationLink), `disabled`, `checks`, `validateOn` | `change` | `Picker` |
| `DatePicker` | `label` (req), `selection` (ISO-8601 string: `YYYY-MM-DD` for date, full ISO datetime otherwise), `components` (date,hourAndMinute,dateAndTime), `minimum`, `maximum` (ISO strings), `style` (automatic,compact,graphical,wheel), `disabled`, `checks`, `validateOn` | `change` | `DatePicker` |
| `Stepper` | `label` (req), `value` (number), `minimum`, `maximum`, `step`, `disabled`, `checks` | `change` | `Stepper` |
| `Slider` | `label` (req), `value` (number), `minimum` (req), `maximum` (req), `step`, `showValue`, `disabled`, `checks` | `change` | `Slider` |
| `LabeledContent` | `label` (req), `value` (string; often `$template`/`$state`) | — | `LabeledContent` |
| `Button` | `label` (req), `systemImage` (SF Symbol), `role` (cancel,destructive), `style` (automatic,borderedProminent,bordered,borderless,plain), `disabled` | `press` | `Button` |
| `Divider` | — | — | `Divider` |
| `PieChart` | `data` (req), `nameKey` (req), `valueKey` (req), `aggregate` (sum,count,avg), `donut` (bool), `colors` (hex[], cycled; default palette), `legend` (bool, default true), `height` (default 300), `title` | — | Swift Charts `SectorMark` over `PieChartData`, legend rows below |
| `BarChart` / `LineChart` / `AreaChart` | `data` (req: array of objects, usually `$state`), `xKey` (req), `yKey` (req), `aggregate` (sum,count,avg), `color` (hex), `height` (default 300), `title` | — | Swift Charts `BarMark` / `LineMark` / `AreaMark` + `LineMark` over `ChartData` |

Value binding props (`value`, `isOn`, `selection`) take `{ "$bindState": ptr }`.
`checks: [{ type, args?, message }]` and `validateOn: "change" | "blur" | "submit"` (default `"submit"`)
follow core's `ValidationConfig`. Built-in check types are exactly core's `builtInValidationFunctions`
(required, email, minLength, maxLength, pattern, min, max, numeric, url, matches, ... — mirror core's list).
`args` values may be expressions (e.g. `matches: { "other": { "$state": "/form/password" } }`).

## Screen catalog (`swiftui-screen`, opt-in)

General screens. Same spec grammar and actions as forms; the root may be any component. Components: every forms
and chart component (with their forms props) plus `ScrollView`, `ZStack`, `Grid`/`GridRow` (native SwiftUI grid),
`Spacer`, `Card` (`press`), `DisclosureGroup` (bindable `isExpanded`), `Markdown` (inline; links allowed by the
`JSONRenderURLPolicy` run the `openURL` action), `Label`, `Icon`, `Image` (SF Symbol or bundled asset name only; path/URL-shaped names refused), `Badge`,
`ProgressView`, and the collections `List` (style, bindable `selection`; `press`, `delete`, `refresh`, `endReached`),
`LazyVStack`, `LazyHStack` and `LazyVGrid` (fixed or adaptive columns), each with `endReached`, and the app-structure
components `NavigationStack` (bindable `path`), `NavigationDestination`, `NavigationLink` (`press`),
`NavigationSplitView`, `TabView` (bindable `selection`), `Tab`, `Sheet` (bindable `isPresented`, `item`), `ToolbarItem`
and `Menu` (see Navigation below). Screen-only props: `VStack`/`HStack` `spacing` takes tokens, `Text` gains `weight`/`alignment`/
`lineLimit` and drops `color`, `Button` gains `fullWidth`. Screen-only actions: `push`, `pop`, `popToRoot`, `selectTab`,
`present`, `dismiss`, and `submit` takes `scope`.

Styling is a fixed token set (spacing `none…xl`, corner radius `none…xl|full`, colours `primary, secondary, accent,
success, warning, danger, background, surface, surfaceSecondary`) and eight modifier props every screen component
accepts, applied by the renderer outside the component in this order: `padding`, `frame` (min/max points or
`"fill"`, alignment), `background`, `cornerRadius` (clips), `foreground`, `opacity`, `accessibilityLabel`,
`accessibilityHidden`. Values resolve through `JSONRenderTheme` (environment, host-themeable). The prompt describes
the modifiers once; `docs/system-prompt-screen.sample.txt` is checked in and tested for freshness. Padding,
background, clip, opacity and accessibility are always applied, with a neutral value when unset (zero padding, no
fill, unbounded clip, disabled accessibility overrides), so they never change the element's structural identity.
`frame` and `foreground` have no neutral form (an always-on flexible frame makes nested stacks re-measure
exponentially; any foreground, `.primary` included, replaces an inherited hierarchical style such as `.secondary`), so
each is applied only while it resolves to a valid value. Gaining or losing one rebuilds the element's subtree once;
values survive because bound values live in state and unbound ones in the session (see Render limits), only
focus and scroll position reset. Only applied frames count towards `RenderLimits.maxNestedFrames` (default 8); a
frame nested deeper is ignored and logged at debug level in DEBUG builds.

Swift: `ComponentRegistry.screen` (= standard + screen renderers, `appliesStyleModifiers = true`; components that
need the modifiers inside a tappable area, i.e. `Card`, apply them themselves). `ComponentRegistry.standard` is
unchanged and ignores modifier props. Renderers shared by both (`Text`, `VStack`, `HStack`, `Button`) take a
`CatalogVariant` at registration and read only that catalog's props (forms `Text` keeps its `.primary` default).
`JSONRenderBridge.Catalog.screen`.

URLs from specs are untrusted: `JSONRenderURLPolicy` (environment, `.jsonRenderURLPolicy(_:)`) decides each one by
`Source` (`markdownLink` today) as `allow`, `reject` (inert, logged) or `handled` (host took it). Default: `http`,
`https`, `mailto`. The explicit `openURL` action is not filtered yet (forms compatibility); `Source` is an open struct
so the policy can later cover `openURL` and remote images.

## Renderer contract

`pnpm gen:contract` writes, from the TS catalogs, per component: prop keys, enum string values, events,
children, bindable props (+ screen modifiers and tokens) as Swift for the test target. Each built-in renderer is
registered with a hand-declared `ComponentContract` (its `acceptsChildren` also drives the `ChildPolicy`);
`ContractTests` assert declared == generated for both registries, and (DEBUG only: a task-local hook in `Props`)
render every component of each registry with that catalog's sample props and record the keys only that component
reads (its child is not recorded), to catch unread or undeclared props per registry. The shared chart model's
BarChart-only reads for line/area/pie charts are pinned exactly as a compatibility exception.
`InteractionContractTests` (macOS) drive each component with events or bindable props through its real control
(AppKit views, or SwiftUI accessibility nodes with `AXEnhancedUserInterface`) and require every declared event to
dispatch and every bindable prop to write its `$bindState` path.

## Render limits

`FormSession.renderLimits` (`RenderLimits`: `maxDepth` 16 levels, `maxElements` 10,000 instances counted
depth-first from the root, hidden elements included, an element once per place it appears; `maxNestedFrames` 8) is
the single source of the limits. They are traversal ceilings, normalized on every write (`maxDepth`/`maxElements`
≥ 1, `maxNestedFrames` ≥ 0). An unreleased M1 build had a `.jsonRenderLimits(_:)` environment modifier; it is
replaced by `FormSession(renderLimits:)` / `session.renderLimits`, so rendering, validation and `watch` share them.

The limits bound traversal, not layout time: deeply nested alternating `HStack`/`VStack` still lays out slowly on
the iOS 26.2 simulator (roughly doubling per level), while iOS 27.0 and macOS stay roughly linear. That is not
treated as a priority; `fixtures/benchmarks/alternating-stacks.json` and the opt-in `LayoutDepthBenchmark`
(`JSONRENDER_BENCHMARK=1`) measure it if it becomes one.

`RenderPlan` (built eagerly by the session per spec, limits, `ChildPolicy` and the state arrays its repeats
expand) is the only traversal of the element graph: an iterative pre-order walk that stops at `maxElements`
instances or `maxElements` child references that render nothing (repeated, missing or cyclic keys). It follows an
element's `children` only when its component renders them (`ChildPolicy`, from the registry: built-ins by contract
`acceptsChildren`, host components as registered with `acceptsChildren:`, default `true`, unregistered types never).
Each `JSONRenderView` commits its registry's policy to the session from `onChange(initial:)`/`onAppear` (never during
`body`) through a registration object it holds in `@State`, and withdraws it in `onDisappear` (deinit is the
backstop; it can run during a view update, so it withdraws on the next main-actor turn). A registration is identified by
a `PolicyRegistrationID` from a counter, never by its address, so a late withdrawal can't withdraw a newer view's policy. Reachability is exact per registry: the walk carries, per instance, the committed policies that reach it
(all of them at the root); a child is reached by those of its parent's policies that render the parent's type, and an
instance is planned when at least one policy reaches it along its whole path. So with two views whose registries
disagree (`X` a leaf in one, `Y` a leaf in the other), `X → Y → field` plans no field. Commit and withdrawal both
re-plan and reconcile (validation, values, watchers, container chains) before they return; a withdrawal leaves what
only that view reached out at once, except that the last view leaving keeps the membership, so values survive a view
being shown again. Before any view commits the session uses the built-in childless types. A component renders its
children only where its registry does and the plan has a node for its path, so nothing renders that the plan does not
cover; a registry overridden below the root changes renderers, not planning.

The plan lists each instance's planned children and marks instances whose children were cut off. The session keeps
one `@Observable` `PlanNode` per container instance path; `ElementChildren` renders its node's children (plus a
placeholder when cut), so a container re-renders only when its own planned children change. Reading the plan
observes nothing. `ElementView` is `Equatable` on plain inputs (key, parent path, item, item scope, item filter), so
a container whose list changed re-renders only rows whose inputs changed. The walk also indexes instances by key,
field instances, the elements watching each pointer (each element once, so the index grows with pointers per element,
not pointers × rows), the watchers of each element and the repeat sources. Watcher dispatch compares the watched
pointers, then looks only at the watchers of elements watching a changed one, working out each element's triggered
bindings once.

```mermaid
flowchart LR
  S[spec + RenderLimits + ChildPolicy + repeated arrays] --> P[RenderPlan]
  P --> N[PlanNode per container: ElementChildren]
  P --> V[fields per instance: validateAll, submit, reconcile]
  P --> W[watchers per element and item]
  P --> L[LocalValueStore and validation eviction]
  M[MountResolver: visibility + item filters of instances and ancestors] --> V
  M --> W
```

The session never recurses through the raw graph. A state change compares only the plan's watched pointers and
resolves visibility (`MountResolver`, memoized per call) only for the field and watcher instances involved and their
ancestors, so its cost follows the fields and watchers, not the spec. Assigning `spec` compares digests only (a 128-bit
`Spec.digest` of the document, computed once when the spec is made: two 64-bit `Hasher` values accumulated independently
under their own salts, each object's members combined by a wrapping sum of salted member hashes, so nothing (not even a
per-object aggregate) is shared between the halves; modelling them as independent random functions, two different
documents collide with probability about 2^-128, and the per-process seed keeps a spec from being built to collide. A
spec decoded again from the same JSON is no change, as before repeats existed; the observation setter is hand-written because the generated one compares specs
structurally); every plan change (spec, limits, child policy, repeated array) reconciles validation, unbound values,
watchers and container chains. Same-root state merging is proportional to the state size, not bounded by the limits.

Instances have a stable identity, `InstancePath`: a scope plus one step (element key, optional `ItemIdentity`) per
level from the root. A path says where an instance renders, not which item it renders for; that is the lifetime's job
(see Identity below). Unbound input values live in the lifetime instead of view `@State`, so they survive any rebuild
of the views. A new root ends all lifetimes.

### Repeat

A `repeat` element renders once; its children become one plan instance per item (and per child key), in array
order, counted against `maxElements`; the walk never reads past the budget, and a repeat without children never
reads its items. Item identity (`ItemIdentity`): `repeat.key`'s value as JS `String(value)` for string, number and
boolean fields; the index otherwise; an occurrence count for duplicate keys (all items render; a warning is logged).
Each item's children carry an `ItemScope` (index, base path); the item value is read from the store at render time
(observed per item). A repeat element outside any repeat splits its `visible` with core `splitRepeatVisibility`:
the container part gates it, the item part filters items, evaluated like visibility (filtered items stay planned).

A state change re-plans only when it changes a planned item's identity or an expanded array's length: a write
inside item `k` (`/todos/k/...`) checks item `k`'s key only, so typing never re-plans. A `statePath` (or `$item` path)
must write every token that reads as an array index canonically (`0`, `12`): `/groups/01/rows` or `/groups/1st/rows`
names an index in an array but a member in an object, so such a repeat is not supported: it renders and declares
nothing, whatever the state (DEBUG builds log it, and the TS validator reports it as `invalid_repeat`). Source pointers
are therefore canonical by construction; written pointers are canonicalised (`JSONPointer.canonical`: `/groups/0foo`
writes `/groups/0`) before they are compared. What follows the item
(unbound values, validation, bindings, events, action, watcher and container chains) is tied to it by its instance
lifetime, below. `ElementView` re-resolves its scope from the current plan and renders nothing once its instance is
gone. Validation eligibility is plan membership, never which lazy rows exist.

### Identity

Specs are untrusted. The rule everything that can act later follows: an edit, binding write, validation mark or action
lands only on the item it was made for, and never after that item is gone. Handles are fail-closed: when the session
can't tie a handle to its item with certainty, the handle is dead.

**The token.** `InstanceLifetime` is the token. A lifetime starts the first time a planned `InstancePath` is asked for
and gets an `id` from a counter (never reused). It records the instance's lineage: per enclosing repeat item, an
`ItemAnchor` (the item's array as a logical location, the array's `repeat.key` field and the item's `ItemIdentity`) and
the position of every array item on that location (`ItemPosition`: canonical array pointer, index, key, ambiguous or
not). A logical location names arrays from the state root with each array item by identity (`groups/[g1]/rows`), so an
item-relative source keeps its identity when its parent moves, and `{ "$item": "rows" }` under `g1` and `/groups/0/rows`
while `g1` is at index 0 are the same array (one watcher per row, not two). An array item no planned repeat identifies
(`/matrix/0/cells`) is a positional step. Every handle holds a lifetime and resolves it when it is used:
`ComponentContext` (bindings of every kind, `emit`, `didFinishEditing`, `field`), `FormField`s the session issues
(`FormField.lifetime`, an id resolved in O(1); validation records of repeated fields are keyed by it), `List` row
events and the tapped-row memory, `ActionOrigin` (event, row, container and watcher chains), container chains and
`endReached` tokens. Views read `isLive`, so a view showing an ended lifetime re-renders and picks up a new one.

**When it dies.** A lifetime ends, for good, when
- its path leaves the plan (item removed, element removed or cut off by the limits, a new root);
- a re-plan gives its path another lineage: the repeat re-pointed at another array or key field, an enclosing item
  that is another item now, a changed key;
- an item on its lineage that is or ever was ambiguous during the lifetime may have moved. An item is ambiguous when its
  identity isn't backed by a unique key: identified by index (no usable key, or a positional step), a key another
  planned item of its array shares, or an array the plan only partly looked at (items past the budget could share its
  key). Ambiguity is sticky per lifetime, enclosing items included: once ambiguous, an item stays so for that lifetime
  even if its key becomes unique. Before a state change re-plans, the session compares every array on a live lifetime's
  lineage: a write inside an item or past the end moves nothing; a rewrite of the array (or an ancestor) moves every item
  once the array lost items (which one went can't be told from the values), else every item from the first that
  differs, up to the highest index a lifetime holds. Lifetimes with an ambiguous item at or after the first moved index
  end, with their items' last positions and values from the plan and state before the change;
- an item turns ambiguous in a re-plan after a change that may have moved it (a duplicate key inserted in front shifts
  the occurrence it is identified by);
- a write replaced or cleared its item's slot (`/rows/3` itself, not a pointer inside it), keyed or not, even with the
  same key: as far as the session can tell another item is there now. The exception is an in-place edit by one of the
  item's own handles (a binding to `{ "$bindItem": "" }`, an attached chain writing `{ "$item": "" }`): bindings and the
  state built-ins of an attached chain write as their lifetime (`FormSession.write(as:_:)`), and a slot write by a
  lifetime holding that slot is not a replacement. Only the commits the handle makes itself are its writes: the writer
  is recorded with their commit depth, so a commit a state observer makes while one of them is being notified (one level
  deeper) never inherits it, and an observer replacing the slot replaces the item;
- the stream won its list (Streamed lists, below);
- one `StateStore.update` batch holds more than one write that can move or replace items (a write at or above an
  array a live lifetime has an item in, or of one of its slots): the session doesn't attribute such a batch write by
  write, it ends every lifetime with an item in an array those writes touched, or inside one.

A rewritten array is compared with itself where it is now: when its enclosing items are uniquely keyed, the array is
looked up inside the item with the same key in the new state (`ItemPosition.keyField`), so moving a keyed group keeps
its keyless rows; an enclosing item that is gone or no longer unique counts as having moved every item.

```mermaid
flowchart TD
  H[handle used: binding, field, event, chain step] --> L{lifetime live?}
  L -- no --> X[nothing: no write, no dispatch, no mark; a chain halts unless its own step ended it]
  L -- yes --> P[resolve the item where the current plan has it] --> A[act on it]
  C[state change] --> M{moved an item at or before an ambiguous position?}
  M -- yes --> E[end lifetime, record last scope]
  R[re-plan] --> I{same lineage, ambiguous positions unmoved?}
  I -- no --> E
  W[slot write] --> O{by a handle of that item?}
  O -- no --> E
  S[same-root spec update] --> D{changed the seed of the item's outermost list?}
  D -- yes --> E
```

**Chains.** An `ActionOrigin` holds a lifetime and resolves `$item`/`$index` at each binding, after its confirmation and
after the previous handler returned, against where the current plan has the instance. Once the lifetime ended the origin
is detached for good, and who ended it decides what happens next:
- anything other than one of the chain's own state built-ins (the user, the host, another chain, the stream, a re-plan):
  the chain halts; nothing more of it runs, literal destinations and host actions included;
- the chain's own state built-in (its `removeState` removed its own row): params see the item's last value and index
  (from just before the change, so `[removeState, save]` saves the removed item even when another item slid into its
  index) with no base path; host actions and writes to literal paths run (`[removeState, setState /lastRemoved]`); a
  state built-in whose destination params (`statePath`; `index` for `removeState`; `clearStatePath` for `pushState`)
  are an expression rather than a literal (`$item`, `$index`, `$bindItem`, but also `$state`, `$cond`, `$template`,
  which could resolve to the slot the item left) halts the chain.

Who ended a lifetime is decided by commit. The session reconciles with every `StateStore` commit through an internal hook
that runs before any host observer (host observers follow in registration order), so an observer always sees the new plan
and lifetimes, and a binding used from it resolves its item where it is now. Each commit carries a serial number and its
nesting depth (an observer writing during a notification makes a deeper commit); a lifetime records the commit whose
reconciliation ended it. A chain's step counts as having retired its item only when a commit the step itself made (same
depth, after the step started) ended the lifetimes, never one a host observer made while the step's commit was being
notified. A chain that may not go on (retired by someone else, or a computed destination after its own removal) presents
no confirmation, so it can't replace the one another chain is waiting for; the rule is checked again once a confirmation
is answered. Watcher and container chains follow the same rule: a re-plan caused by the chain's own removal of its item
doesn't cancel it, and it goes on with the item's last data until a newer run supersedes it or a new root loads.

A `FormField` outside a repeat and outside a `Sheet` is its element's binding to a pointer: `validate(_:)` and
`fieldDidBlur(_:)` act on that pointer for any such field, even one issued before a new root (as before repeats existed).
Views guard their own callbacks with their lifetime. A field inside a repeat (a pushed screen included: it is an item of
its stack's path) or a `Sheet` is per instance, its validation record keyed by its lifetime, and fail-closed: a retained
field of a dismissed sheet or a popped screen validates and marks nothing.

An event of an ended lifetime dispatches nothing, inside a repeat or not; outside a repeat a live event runs a plain
chain with core's order (params resolve, then confirm). The host's `emit(_:from:)` runs as the element's first planned
instance (`run(_:as:)`), so it follows the same rules; an element under a repeat, a `Sheet` or a `NavigationDestination`
in the element graph with no planned instance dispatches nothing, and any other element dispatches as at `fdc07f2`,
planned or not.

**Watcher cascades.** Every commit made while a watcher chain runs (its own steps, and observers' commits during their
notification) belongs to that chain's cascade, a task-local `WatcherCascade` the chain's task carries; any other commit
(the user, the host, a stream update, an event's chain) starts a new cascade. Within a cascade each watcher (`WatcherID`)
runs at most `FormSession.watcherRunsPerCascade` (16) times; a watcher due once more is not started and a warning is
logged, leaving state as the last chain wrote it. That bounds a cascade by the plan's watchers (two watchers toggling each
other's state, or presenting and dismissing a sheet, stop after 16 runs each) without a depth or count limit that a long
chain of watchers or a wide fan-out (one change watched by every row) would hit. A watcher is identified by `WatcherID` (scope, element key and the identities of its lineage's anchors) and
runs one chain at a time. Inside a repeat its `ActionOrigin` holds the lifetimes of every placement of the watcher (the
instances with that `WatcherID`, the one it started from first) and resolves the item through the first that is still
live, so the chain survives one placement moving onto another item (an absolute `/groups/0/rows` repeat after the groups
were reordered) while another still renders it; each placement keeps its own lineage check, and the chain stops once all
of them ended.

**Streamed lists.** A same-root spec update never merges a list item by item. `RepeatDeclarations` works out, from the
element graph of every spec since the root loaded (static walk from the root, ignoring limits and policies, each element
once per enclosing repeat array), which array locations a `repeat` expands (`/groups/*/rows` for an item-relative
source). `StateMerge` first merges the new seed into the live state as before lists existed (unchanged values take the
seed, objects merge by member, arrays by index with streamed appends after the user's items, edited values keep the
user's). Then the list rule has the last word, at each outermost declared location that holds an array in live state, the
old seed or the new seed (a declared location that is an object or absent in all three, such as a `repeat` over `/panel`,
is not a list, and the lists declared inside it, `/panel/rows`, are decided on their own; nested repeated arrays go with
their outermost repeated ancestor), comparing the old seed with the new seed there:

- unchanged: the result there is exactly the live value (edits, action-driven inserts, removals, reorders), absent
  included: a list the user deleted is not brought back by an update that leaves its seed alone;
- changed in any way (any value at any depth, appearing, disappearing, another type, its container gone or of another
  type): stream wins, the result there is exactly the streamed value, with containers created or removed as the new
  seed has them, and every lifetime with an item in it (or in an array inside it) ends before the new state is written,
  with its items' last positions. Unbound drafts, validation records, bindings and running chains of those items die
  with them.

A declared location inside an array no repeat expands (`/matrix/0/cells`) is only known by position, and position never
proves that an item is the same one. So when such a list changed, or an unchanged one can't be put back exactly where
the live state has it (a streamed item was appended among the user's), the stream wins the whole outermost undeclared
array around it: the result there is the new seed's, and its lifetimes end. When the walk can't work the declarations
out (more than 200,000 visits, or a `statePath` of more than 64 tokens), every outermost array either seed has counts as a changed list, even when the seeds are
equal: stream wins. A repeat whose source the walk can't place (not a string or `{ "$item": string }`, item-relative
outside any repeat, or a non-canonical index token) renders nothing and declares nothing. What users see: editing a
list while the model streams a change to that list resets the unsaved edits in that list; everything else is kept.

```mermaid
flowchart TD
  U[same-root spec, new seed] --> M[merge as before: objects by member, arrays by index]
  M --> R{each outermost declared list}
  R --> C{old seed == new seed there?}
  C -- yes --> A{undeclared array around it, and live can't be put back exactly?}
  A -- no --> K[result there = live value, absent included]
  A -- yes --> W
  C -- no --> W[result = new seed there, or over the whole outermost undeclared array around it; end every lifetime in it]
```

Cost: the lineage is computed after the plan walk, memoized per array and item, so it is linear in planned items. A
re-plan revalidates each live lifetime once (its anchors compared, O(depth)). A state change compares items of a rewritten
array only up to the highest index a lifetime holds. Declarations are worked out once per spec assignment of a spec with
`repeat` elements; specs without any skip it. The ordinary merge is linear in the state documents; the list rule walks the
declaration trie and the documents together, one token per step, and writes its decisions in one more pass over the same
trie nodes (outermost claims fall out of it), so it grows with declarations plus documents, never their product
(`RoundFiveTests` counts the steps for 64,000 sibling lists and for many lists under one long prefix).

A write touches only what it can affect, except validation. `PointerIndex` files values under JSON Pointers, with tokens
`getByPath` reads as array indices filed as that index (`/a/01`, `/a/1foo` → `#1`) and `-` matching any token, and
returns the values at, above or below a written pointer (over-approximating, never missing one). It indexes the store's
observed slots (plus the whole of every array a write grew: padding with `null`s changes slots the write doesn't name),
the arrays live lifetimes hold and the plan's repeat sources; differential tests check it against full scans
(`PointerIndexTests`). Validation has no index: every state change re-runs every visible field that shows a result
(and `validateOn: change` fields whose value changed), so cross-field checks and fields that were hidden while what they
read changed are always current. A keystroke in a row therefore costs the same with 1,000 or 4,000 rows for state,
lifetimes and repeat sources (`KeystrokeScalingTests` counts that write path), and grows with the visible fields for
validation.

Collections: a `List` filters hidden rows itself and gives every row exactly one view (and wraps rows in the
row modifier for tap/selection/swipe), so SwiftUI creates rows lazily; lazy stacks and `LazyVGrid` are lazy through
the registry's `AnyView` path. A `List` resolves its `selection` to at most one visible row (`FormSession.selectedListRow`):
exact JSON equality first, JS string conversion only when nothing matches exactly; among several, the row the user
tapped (`ListSelectionMemory`), else the first in list order. `List` rows are identified by their full `InstancePath` (a `List` flattens its sections'
rows, so equal steps in two sections must not collide). `endReached` follows the container's last *visible* repeat
item row (hidden and filtered rows never appear; a trailing loading/footer row doesn't count; in a `List`, the last
visible item row of its last `Section` with one). `EndReachedTrigger` fires when that row appears, or becomes the end
while on screen (it observes the end row's lifetime id, so another lifetime at the same place is a new end); its condition includes whether the collection is complete (`FormSession.collectionIsComplete`: the
container's node and, in a `List`, every `Section`'s node, a trailing one included, are uncut). That condition is
observed, so a limit change that completes the list re-arms a last row that stays on screen. The trigger hands the session
the end row's lifetime as of the render that made it the end; the session runs nothing for an ended lifetime or for a row
that is not the container's end now (`FormSession.endRow(of:)`, mirroring the views, so a late callback from a removed or
superseded row is dropped). It runs the chain once per distinct end row lifetime (another item in the same place, or a
row in another section, is another end), row count and container lifetime, never while the collection is incomplete or
a container between it and the row is cut, and supersedes a running chain (`ContainerChain`, stopped when the
container's lifetime ends or the root changes).

### Navigation (M3)

Owner decision: multi-screen UI lives in one session and one spec, with navigation as state. Where the user is lives at
spec-declared pointers: a `NavigationStack`'s `path` (an array of `{ id, route, params? }` entries), a `TabView`'s
`selection`, a `Sheet`'s `isPresented` (or `item`), a sidebar `List`'s `selection`. Navigation therefore streams, binds,
resets and is observed like any state, and the navigation built-ins are validated writes to it (`FormSession+Navigation`).
Component type names and helpers: `Navigation/NavigationElements.swift`.

```mermaid
flowchart LR
  A[push, pop, popToRoot, selectTab, present, dismiss] --> S
  B[system back, tab tap, swipe to dismiss] --> S
  H[host writes, streamed state] --> S
  S[state: path, selection, isPresented] --> P[RenderPlan]
  P --> E[stack: one destination instance per entry, keyed by id]
  P --> T[TabView: every Tab planned]
  P --> C[Sheet: children planned only while presented]
  E --> L[InstanceLifetime per instance]
  T --> L
  C --> L
```

**Stacks reuse the repeat machinery.** The walk expands a stack like a keyed `repeat` over its path (`RepeatSource.Kind
.navigationStack`, `RepeatConfig(key: "id")`): its root content (children that are not `NavigationDestination`s) first,
then per entry the `NavigationDestination` child whose `route` matches (none for an unknown route: the entry keeps its
place and renders a placeholder). Routes are indexed once per stack (`NavigationElements.destinationsByRoute`). The
destination instance's step carries the entry's `ItemIdentity` and its `ItemScope` is the entry, so `$item` reads it
(`{ "$item": "params/id" }`, `${params/id}`), its lineage has an `ItemAnchor` for the entry, and every identity rule above
applies unchanged: two pushes of one route are two instances with their own lifetimes; popping removes the entry, so its
path leaves the plan and its lifetimes end (unbound values, validation records, chains); duplicate or missing ids are
ambiguous and fail closed. An entry's identity is its `id` and its `route`: the source records each planned entry's route
(`RepeatSource.routes`), so a route changed in place (a write inside the entry, of its slot or of the whole path) re-plans,
the old destination's path leaves the plan and its lifetimes end, and the new one is planned; a `params` edit keeps the
screen. Every entry is charged against `maxElements` before anything is worked out for it (its identity, its route): one
unit for its destination instance, or for its placeholder (`RenderPlan.placeholders`), so a path of unknown routes stops
at the budget like any other. `InstancePath.Scope` stays `.main`: an item step per entry already gives per-route-entry
identity and eviction, so a parallel scope mechanism (the M2 note's suggestion) was not needed.

**Presentation is plan membership.** A `Sheet`'s children are planned only while it is presented (`RenderPlan
.Presentation`, re-planned by `changeAffectsRepeats` when a presentation pointer flips). Dismissing (a write, `dismiss`,
the system) removes them from the plan, so their lifetimes end. `lifetime(at:)` hands out ended lifetimes for unplanned
paths under a `Sheet` (as for unplanned repeat paths), so a view rendering dismissed content once more can't start one;
fields under a `Sheet` are per instance (Identity above). Chains from inside a sheet, events, watchers and container
chains alike, act through an `ActionOrigin` (its `locate` tells "planned outside any repeat" from "not planned"), so they
halt when something else dismisses the sheet, and the own-step rule applies to `[dismiss, save]`.

**Retention is explicit and plan-driven.** Every `Tab` of a `TabView` and every column of a `NavigationSplitView` is a
plain child and stays planned whatever is selected; views disappearing never end lifetimes. Watchers in tabs that are not
shown run. Child-policy registrations are per `JSONRenderView`, unchanged: a tab's view going away withdraws nothing.

**The shown tab.** One function, `FormSession.tabs(of:in:mounts:)`, decides which tabs of a `TabView` show (its `Tab`
children that mount) and which one is shown: the one whose value equals the selection (bound, unbound or literal;
compared as JS strings), else the first visible one. The tab view renders those tabs and that selection, writes back only
a visible tab's value, and `submit` validates the same tab.

**Actions.** One resolver (`navigationTarget`) finds what an action acts on: `push`/`pop`/`popToRoot` the stack named by
`stack`, else the one nearest the instance that started the chain (the planned instance sharing the deepest ancestor with
it; an enclosing one first), else the first planned one; `selectTab` likewise with `tabView`; `present` the sheet named by
`sheet`; `dismiss` the sheet named by `sheet` (a name no planned `Sheet` has is a `NavigationError`, never a fallback),
else the sheet the trigger is in, else the pushed screen it is on (popped with everything above it). `push` refuses an
unknown route, a duplicate `id` and a path of 64 entries (`NavigationElements.maxPathLength`), and generates a UUID id.
`pop`'s `count` must be a whole number of at least 1 that converts to an `Int` (`Int(exactly:)`); anything else
(fractional, zero, negative, `1e100`, infinite, not a number) is refused before conversion, and a count past the path pops
it all. `selectTab` refuses a tab no `Tab` has (an unbound `selection` is the tab view's lifetime value). Dismissal has one
write path, for `dismiss` and the system alike (`dismissal(of:)`): every binding that keeps the sheet presented is cleared
in one commit (`isPresented` to `false`, `item` to `null`); a sheet a value it doesn't bind keeps presented can't be
dismissed. Writes go through the chain's origin (`write(as:)`), so a pop of the chain's own screen is its own step. A
chain whose trigger instance is gone may only act on named targets, and destination params that are expressions are
refused once detached (A7). Refusals throw `NavigationError` (onError runs, or the chain halts). The trigger instance is
threaded through every chain (`ActionDispatcher.run(trigger:)`): events, list rows, watchers, container chains; the host's
`perform` has none.

A host handler registered under a navigation action's name takes precedence. Its params carry the resolved target as
`$target`, the target instance's lifetime id as a string, and its element key (`stack`, `tabView`, `sheet`) for reading;
`FormSession.navigate(_:params:)` with that token acts on exactly that instance while its lifetime lives (after the
handler awaited, from the second of two stacks of one element) and throws once it ended. A spec's own `$target` is
dropped before dispatch.

**Submit scope** (`FormSession+Scopes`). The scope is the planned instance of `params.scope` nearest the trigger (any
element, a `Form` included), else the nearest navigation boundary enclosing the trigger (`navigationBoundary(of:)`: a
`Sheet`, a `NavigationDestination`, a `Tab`, or a column of a `NavigationSplitView`), else the whole plan. A `Form` is no
boundary, so a spec without navigation validates every visible field, exactly as at `fdc07f2` (a plain-form trace with a
submit inside a `Form` beside a required field pins it). Validated: mounted field instances inside the scope, minus those
under a `Sheet`/`NavigationDestination` nested below it, minus those in a `Tab` that is not its `TabView`'s shown tab
(anywhere on the path). Two forms on one screen that submit separately each name their `scope`. `validateAll()` is
unchanged (every visible field).

**Streaming.** A stack's path is declared by `RepeatDeclarations` like a repeated array (`$bindState`, or `$bindItem`
inside a repeat), so the list rule applies: an unchanged seed path keeps the user's screens, a changed one wins and ends
their lifetimes. Tab selection and sheet flags are scalars and merge like values. Partial specs render: unknown routes,
links to routes not streamed yet (refused), tabs without content.

**Rendering.** `NavigationStack(path:)` binds to the planned entries (`navigationPath(of:)`: one `InstancePath.Step` per
entry the plan covers, built from the plan, so the SwiftUI path never holds an entry past the budget). The setter only
ever shortens state, and only for a back made on the screen shown: SwiftUI applies a late back callback to the path it has
by then (after the stream replaced `[a, b]` with `[c, d]`, the pop of `b` arrives as `[c]`), so the write-back is applied
when the new path is a shorter prefix of the current one and the screen on top of the current one has appeared (each
`RouteView` reports it: per destination lifetime, per entry for placeholders); otherwise nothing is written and
`navigationRefusals` makes the stack read the session's path again. `Sheet` and `ToolbarItem` children are attachments
(`AttachedChildren`): left out of in-place layout, `List` rows and `endReached`; sheets hang off the parent's background,
toolbar items go in the parent's `.toolbar` (a `NavigationStack` and a `Sheet` put theirs inside the navigation they
create). Presentation content resets `jsonRenderInsideForm`/list-row environment. The session's alerts and confirmations
are presented by the topmost place showing it (`SessionDialogs`: the `JSONRenderView` and each presented sheet register
while shown, the last presents), because a view presenting a sheet can't present an alert: before, a confirmation from a
sheet's button dismissed the sheet to show the alert, and the action never ran. A sidebar `List` (environment
`jsonRenderInSidebar`) uses `List(selection:)` with rows tagged by their `InstancePath` (sections' rows and direct rows
alike); a native selection looks the path up among the list's planned rows (`listRow(at:of:)`), writes that row's value,
remembers it as the tapped row (rows sharing a value stay apart) and dispatches `press`. Tags are never parsed.

**Platform notes.** On macOS 26 synthesizing input on the toolbar tab bar (an accessibility press or a mouse event) makes
the test process exit silently a little later, so tests drive the macOS tab bar only through state. The iOS SwiftPM test
bundle runs in a bare `xctest` process (no `UIApplication`, no scene): UIKit starts a presentation there but never
finishes it, a plain SwiftUI sheet included, so hosted iOS tests put a presented controller's view in the window
themselves to check its content, and real input (presenting, typing, confirming, swiping a sheet away, the tab bar, a link
and the back button, a sidebar on a compact width, a toolbar menu, a full-screen cover) is covered by
`ios/FormDemoUITests/NavigationUITests` on the demo app, launched with a screen spec in `JSONRENDER_SCREEN_FIXTURE`.
SwiftUI's `TabView` uses `UITab`s on iOS 27 and view controllers on iOS 26.1; the hosted tab test drives either through the
tab bar controller's delegate. On macOS, a path change made while a stack's pop transition runs is dropped by SwiftUI
until the next change (state is right; the view catches up on the next path change).

### Notes for the next milestone

- `FormSession` now runs whole apps; a neutral alias `JSONRenderSession` exists. Renaming is a source-breaking change left
  for later.
- Deferred: `searchable`, an `onAppear`-style lifecycle event, value-typed `NavigationLink`s (SwiftUI-managed pushes),
  `columnVisibility` binding for the split view, a lookup expression for detail screens (screens show params or a
  `repeat` filtered on a selection id today).
- The demo app renders screen specs with the screen registry; it does not yet showcase the app fixtures. It has one
  test-only entry point: with `JSONRENDER_SCREEN_FIXTURE` set it shows only that spec (`ScreenFixtureView`), which a
  showcase could reuse.
- The macOS pop-transition quirk above may deserve a workaround once the showcase drives stacks from a stream.

## Actions

Bindings: `on: { <event>: { action, params?, confirm? } | [ ... ] }`; params are expression-resolved.

| Action | Params | Behavior |
|---|---|---|
| `setState` | `statePath`, `value` | runtime built-in |
| `pushState` | `statePath`, `value` | runtime built-in (append to array) |
| `removeState` | `statePath`, `index` | runtime built-in |
| `resetForm` | `statePath`?, `value`? | restore initial `spec.state` (or set value at path); clears validation |
| `submit` | `data` (any; usually `{"$state":"/form"}`), `scope`? (screen) | validate the visible fields with checks in the action's scope (Navigation above; without navigation: all of them); if any fail → mark touched, show errors, stop. Else invoke host handler `submit` with resolved params |
| `showAlert` | `title`, `message` | runtime built-in (SwiftUI alert) |
| `openURL` | `url` | runtime built-in |
| `push` / `pop` / `popToRoot` | `route`, `params`?, `stack`?, `id`? / `count`? (whole number ≥ 1), `stack`? / `stack`? | screen: write a stack's path (overridable) |
| `selectTab` | `tab`, `tabView`? | screen: write a tab view's selection (overridable) |
| `present` / `dismiss` | `sheet`, `item`? / `sheet`? | screen: write a sheet's `isPresented` / `item`; `dismiss` clears both, or pops the pushed screen it is on (overridable) |

Hosts may register additional custom action handlers by name (Swift closure). `confirm: {title, message}`
shows a confirmation dialog before dispatching. Unknown actions → logged, no crash.

## JS bridge API (`globalThis.JSONRenderBridge`)

Object arguments may be plain JS values or JSON strings (`compilerPush`'s chunk is raw stream text). Return
values are plain JSON-serialisable values. The Swift SDK calls everything through `invoke`, which takes a
JSON array of arguments and returns a JSON string `{"result": …}` or `{"error": {"message", "stack"}}`.
`catalog` selects `"swiftui"` (forms, the default), `"pdf"`, `"swiftui-screen"` (screens), or a catalog the bundle
added with `installBridge`; an unknown name throws `Unknown catalog: <name> (expected swiftui | pdf | swiftui-screen | …)`,
listing the available names.

```
version(): string
systemPrompt(options?: { catalog?, customRules?: string[], mode?: "standalone" | "inline" }): string
buildUserPrompt(input: { prompt: string, currentSpec?: Spec|null, state?: object|null, maxPromptLength?: number }): string
catalogManifest(options?: { catalog? }): { components: string[], actions: string[] }
jsonSchema(options?: { catalog?, strict?: boolean }): object
validateSpec(spec, options?: { catalog? }): { valid: boolean, issues: {severity, message, path?, code?}[] }
autoFixSpec(spec, options?: { catalog? }): Spec
createCompiler(initial?: Spec): number                    // returns handle
compilerPush(handle, chunk: string): { spec: Spec, newPatches: Patch[] }
compilerFinish(handle): Spec                               // flushes trailing line, frees handle
compilerDispose(handle): void                              // frees an abandoned compiler without flushing; no-op for unknown handles
invoke(method: string, argsJSON?: string): string          // {"result"} or {"error"} envelope; "Unknown bridge method" for bad names
```

The API object is built by `installBridge(options?: { catalogs?: Record<string, Catalog> })`, exported from
`@json-render/swift/bridge` (`src/bridge.ts`) with the types `Catalog`, `CatalogName`, `CatalogOptions` and
`InstallBridgeOptions`. It merges `catalogs` after the built-ins, installs `globalThis.JSONRenderBridge` and
returns the API. A custom name equal to a built-in (`swiftui`, `pdf`, `swiftui-screen`) or a value that is not a catalog throws.
Importing the module installs nothing; the shipped bundle's entry `src/bridge-entry.ts` calls `installBridge()`.
An app with its own catalogs bundles its own entry the same way and loads it with
`JSONRenderBridge(script:sourceURL:)`; on the Swift side `JSONRenderBridge.Catalog` is an open
`RawRepresentable` struct, so the app declares `static let database: Self = "database"`. It keeps the former
enum's API (`allCases` = the built-ins, a failable `init?(rawValue:)` that never fails); only exhaustive
`switch`es need a `default`. The PDF form-field checks in `validateSpec` run for the built-in `pdf` catalog
only (a `Symbol.for` marker on `pdfCatalog`), never because a catalog has a `FieldSet` component.

`buildUserPrompt` and the stream compiler are catalog-agnostic. `validateSpec` runs core `validateSpec`, the
catalog grammar and per-component prop / action param schemas; issue `code`s are listed in
`packages/swift/src/validate.ts`.

Bundle: esbuild IIFE of `src/bridge-entry.ts`, `platform: neutral`, target `safari18`, `define: { "process.env.NODE_ENV": "\"production\"" }`,
bundles zod. Must load in a bare `JSContext` (no `fetch`, `structuredClone`, `TextEncoder`, `setTimeout`).
TS package's vitest suite must include a test that evaluates the built IIFE in a bare `node:vm` context
with no globals to prove this. `pnpm test` first runs `pnpm check:bridge`, which rebuilds the bundle and
`fixtures/bridge/test-catalog-bridge.js` into a temporary directory and fails if the checked-in copies differ.

## Swift SDK (`JSONRenderSwiftUI`) — required capabilities

- `Spec` / `Element` / `JSONValue` Codable models (`JSONValue` = null|bool|number|string|array|object).
- `JSONRenderBridge` — wraps `JSContext`, loads bundled JS from `Bundle.module`, exposes typed async-safe API
  (system prompt, user prompt, stream compiler, validateSpec). Confine JSC to one actor/queue.
- `StateStore` — `@Observable`, JSON Pointer get/set, fine-grained enough that typing in one field does not
  rebuild unrelated heavy work. Seeded from `spec.state`; reseeded when the root key changes (like RN AppRenderer),
  preserving user-entered values across streaming patches.
- Native expression resolver, visibility evaluator, validation engine (core parity, parity-fixture tested).
- `ActionDispatcher` — built-ins + host-registered handlers; `submit` flow per table above. Watcher cascades are bounded
  (Identity: Watcher cascades).
- `JSONRenderView(session:)` SwiftUI view + component registry; host may override/add components by type name.
  Partially streamed specs must render without crashing (missing children keys are skipped).
- Errors displayed inline under fields (red caption) once touched/validated.
- Unit tests (Swift Testing) incl. parity fixtures; `xcodebuild test` on an iOS 26 simulator must pass.

## Demo app (`ios/FormDemo`)

Inspired by `examples/react-native` (prompt bar, streaming, UI/JSON/JSONL tabs) and `examples/no-ai`
(registration form validation UX). Calls the OpenAI Responses API directly with streaming (SSE),
system prompt from the bridge, user prompt via `buildUserPrompt` (follow-up prompts refine the current form).
API key entered in Settings (stored in Keychain) or from `OPENAI_API_KEY` scheme env var; model configurable.
Offline example specs from `fixtures/specs` available without a key. Submitted data shown in a sheet.
