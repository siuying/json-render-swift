import { defineSchema } from "@json-render/core";
import type { PromptContext } from "@json-render/core";
import { chartRules } from "./charts";
import {
  actionLines,
  componentLines,
  dynamicValueLines,
  editingLines,
  elementLines,
  outputFormatLines,
  ruleLines,
  validationLines,
  visibilityLines,
} from "./prompt-sections";
import {
  colorTokens,
  cornerRadiusTokens,
  spacingTokens,
  styleModifierDescriptions,
  styleModifierNames,
  animationTokens,
  transitionTokens,
  borderWidthTokens,
  shadowTokens,
} from "./screen-style";
import { swiftUISchemaDefinition } from "./schema";
import { componentsWithoutLifecycle, lifecycleEvents } from "./screen-catalog";

/**
 * Screen-specific rules. Exposed as `screenSchema.defaultRules` and rendered by the
 * prompt template before any `customRules`.
 */
export const swiftUIScreenRules = [
  'Pick the app structure first. One screen needs no navigation. An app with 2-5 top-level sections: a TabView root with one Tab per section, each holding a NavigationStack with its own path. Browsing a collection on iPad or Mac: a NavigationSplitView (a sidebar List with selection, then the detail). Drilling down (list, then detail, then more): a NavigationStack. Never nest a NavigationStack inside another stack, a List or a pushed screen.',
  'Navigation is state: seed every stack path with [] under /nav ("path": { "$bindState": "/nav/ordersPath" }), the TabView selection with its first tab\'s value, and every Sheet\'s isPresented with false. Declare one NavigationDestination child of the stack per route, and push routes with NavigationLink (List rows) or the push action, passing what the pushed screen shows as params; it reads them with { "$item": "params/name" } or ${params/name}. Go back with pop or dismiss.',
  'Use a Sheet for a self-contained task (add or edit an item, filters, compose): a child of the screen that presents it, opened with { "action": "present", "params": { "sheet": "<key>" } }, holding a Form, with a ToolbarItem "cancellation" (Cancel: dismiss) and a ToolbarItem "confirmation" (Save: submit, then { "action": "dismiss" } in onSuccess). submit validates only the fields of the sheet, pushed screen, tab or split-view column it is in (else the whole app), never those of other screens; a Form is not a boundary, so when one screen has two groups of fields with their own submit buttons, give each submit "scope": "<key of its Form or Section>".',
  'Give every screen a title (NavigationStack title for its root screen, NavigationDestination title, Sheet title) and put its actions in ToolbarItems: "trailing" for Add or Edit, a Menu for several.',
  'Pick each screen\'s root by purpose. Most screens (dashboards, details, summaries, settings, onboarding, empty states): a ScrollView whose only child is a VStack with padding "lg" and spacing "lg". Screens that are mainly data entry: a Form with Sections as the root. A Form scrolls by itself, so never put one inside a ScrollView or stack.',
  "Compose layouts from VStack (vertical), HStack (horizontal), ZStack (layers), Grid with GridRows (aligned columns, e.g. a 2x2 of stat Cards) and Spacer (pushes siblings apart). Keep nesting shallow: very deep or very large specs are cut off when rendered.",
  'Show data that comes as a list from state with "repeat" (see REPEAT), never one hand-written element per item: a List as the root for rows (inbox, contacts, search results, settings-like rows, master lists with selection), a ScrollView with a LazyVStack for feeds of Cards, a ScrollView with a LazyVGrid for galleries and tiles, a horizontal ScrollView with a LazyHStack for carousels. A short fixed list inside a screen can repeat a VStack. Never put a List inside a ScrollView or stack.',
  'Group related content in Cards. Give the screen one clear title (Text style "largeTitle" or "title" with weight "bold"); secondary text uses style "subheadline" or "footnote" with foreground "secondary".',
  "Style only with the modifier props and tokens above. Colours are semantic: success / warning / danger for status, accent for emphasis, surface or surfaceSecondary for areas on the background. There are no hex colours, fonts or sizes outside charts.",
  "Pick the most specific display component: Text for plain strings, Markdown only for inline emphasis or links in a sentence, Link for a link on its own, Label for an icon with text, Icon for a standalone symbol, Badge for a status or count, ProgressView for progress, LabeledContent for label/value rows. Image shows an SF Symbol (systemName), an image bundled with the app (name) or a remote image (url). Only https URLs load; use url only for images the user or the data provides (never invent image URLs), give it a frame, and set systemName as the fallback symbol if it fails. Otherwise prefer SF Symbols unless the user names an asset.",
  `Every component except ${componentsWithoutLifecycle.join(" and ")} also has the events "appear" (it came on screen: the screen opened, its tab was selected, its sheet was presented, its row scrolled in, its "visible" turned true) and "disappear" (it left: scrolled away, hidden, another tab selected, a screen pushed over it, popped or dismissed). Use on.appear to load what a screen shows when it opens: call the app's action (e.g. { "action": "loadOrders" }) and show a ProgressView with "visible": { "$state": "/orders/loading" } until the data arrives. Inside a repeat, $item and $index are the row's, e.g. on.appear of a row marks it as seen. Never use them for what the user decides (submit, delete, navigate, alerts): those belong to a Button's on.press. An on.appear must not change what shows or hides its own element.`,
  'Link opens a URL the user taps: terms, privacy, help or a support address. Use https URLs (mailto: for email), only ones the user or the data provides or the app documents; never invent them. Example: { "type": "Link", "props": { "label": "Help centre", "url": "https://example.com/help", "systemImage": "questionmark.circle" } }. A link inside a sentence is Markdown.',
  'Share with a ShareLink, never a Button: one item, either "url" (an https link the data provides, such as a product or article page; never invent one) or "text" (a short summary, at most 4000 characters), with an optional "subject" and "message". Put the screen\'s share in a ToolbarItem "trailing" ({ "type": "ShareLink", "props": { "label": "Share", "url": { "$state": "/store/url" } } }), a row\'s share in its ContextMenu (inside a repeat, url { "$item": "url" }).',
  'WebView shows web content in a fixed-height box; use it rarely, never as the layout of a screen and never in place of native components. Use "html" for short formatted text the data provides as HTML (simple tags such as h3, p, ul, b; no scripts, no remote images), or "url" for an https page the user or the data names; never invent a URL. Give it a "height" that fits the content (default 300) and put it inside the screen\'s VStack, e.g. { "type": "WebView", "props": { "html": { "$state": "/store/notesHTML" }, "height": 180 } }.',
  'Show places with a Map: a store, a venue or a delivery address, with markers for the places the data provides (never invent coordinates or places). Bind markers to state ({ "markers": { "$state": "/stores" } }, each item { "id", "title", "latitude", "longitude" }) and centre the map on them, with span 0.01-0.05 for a few streets and 0.2-1 for a city. Inside a ScrollView keep it a still preview (no interactive) with a height of 180-260; use interactive: true only for a screen that is mainly a map. To react to a marker, use on.press with { "$datum": "/id" } in the params, e.g. { "action": "setState", "params": { "statePath": "/ui/selectedStore", "value": { "$datum": "/id" } } }.',
  'Buttons and tappable Cards (on.press) run actions. The primary Button uses style "borderedProminent" (with fullWidth: true at the bottom of a screen); others use "bordered" or "borderless". Use openURL for links, showAlert for short messages, setState to change UI state and submit to send entered values to the app.',
  'Switch between 2-4 views of the same content (All / Open now / Favourites, Day / Week / Month, List / Map) with a Picker of style "segmented" bound to UI state ("selection": { "$bindState": "/ui/filter" }, seeded with the first option\'s value), placed above what it filters: the first child of the screen\'s VStack, or the first row of a List. Filter repeated items with a "visible" condition on the repeated child that compares an item field with the selection ({ "$item": "status", "eq": { "$state": "/ui/filter" } }; wrap it in "$or" with { "$state": "/ui/filter", "eq": "all" } for an "All" option), or show one of several sections with "visible": { "$state": "/ui/filter", "eq": "map" }. Keep segment labels to one or two words; use systemImage only when the symbol is unambiguous (e.g. "list.bullet" and "map").',
  'Secondary actions on an item go behind a hold or a swipe, never in place of the tap: a ContextMenu child (Buttons and Dividers; Share, Pin, a destructive Delete last) on a Card, a stack or a List row, shown when it is held; SwipeActions children on a List row for its one or two most frequent actions (edge "leading" for Pin or Mark as read, "trailing" for Archive with tint "warning"); on.longPress (Button, Card, NavigationLink, List rows) only for a single quick action with no menu. Each must also be reachable another way (a toolbar Menu or the detail screen). Swipe works only on List rows. Example row: { "type": "HStack", "children": ["title", "row-menu", "row-swipe"] }, "row-menu": { "type": "ContextMenu", "children": ["share", "delete"] }, "row-swipe": { "type": "SwipeActions", "props": { "edge": "leading" }, "children": ["pin"] }, "pin": { "type": "Button", "props": { "label": "Pin", "systemImage": "pin", "tint": "accent" }, "on": { "press": { "action": "setState", "params": { "statePath": { "$item": "pinned" }, "value": true } } } }.',
  'Seed every state path the screen reads or binds in /state, with a typed value. Keep screen data under descriptive roots (/user, /order, /stats), entered values under /form/<camelCaseField>, and UI state such as expanded DisclosureGroups under /ui/<name>.',
  'Inputs follow the form rules: add checks with friendly messages to fields the user must fill in (validateOn "blur" on TextField/SecureField), and send entered values with a Button whose on.press is { "action": "submit", "params": { "data": { "$state": "/form" } } }.',
  'Animate sparingly, only where motion explains a change: a section that expands or a detail Card revealed by a Toggle, rows added to or removed from a list, a ProgressView or a total that updates. Put animation on the nearest container that holds both the control and what changes (on the repeat element for list rows), and transition on the element that appears. Do not animate a whole screen root. Nothing animates while the screen streams in.',
  "Give Images and Icons that carry meaning an accessibilityLabel; set accessibilityHidden: true on decorative ones.",
  "Use only the components, props and actions listed above. Omit optional props you do not need rather than setting them to null.",
  'Element keys are unique, short and descriptive ("header", "stats-grid", "checkout").',
  ...chartRules,
];

// =============================================================================
// Prompt example: a small app with two tabs. The Orders tab is a NavigationStack whose root is
// an order-status screen with a repeated item list; each item pushes a detail screen, and a
// toolbar button presents a sheet with a form. Emitted as JSONL.
// =============================================================================

const orderScreen = {
  root: "screen",
  state: {
    order: {
      number: "1042",
      eta: "Thursday",
      status: "Shipped",
      progress: 0.6,
      items: 3,
      total: "$84.00",
      trackingURL: "https://example.com/track/1042",
      lines: [
        { id: "mug", name: "Stoneware mug", quantity: 2, price: "$24.00" },
        { id: "beans", name: "Coffee beans", quantity: 1, price: "$36.00" },
      ],
    },
    ui: { detailsExpanded: false },
  },
  elements: {
    screen: { type: "ScrollView", props: {}, children: ["content"] },
    content: {
      type: "VStack",
      props: { spacing: "lg", alignment: "leading", padding: "lg" },
      children: ["header", "progress-card", "summary", "lines", "details", "track"],
    },
    header: {
      type: "HStack",
      props: { spacing: "md" },
      children: ["header-icon", "header-title", "header-spacer", "status"],
    },
    "header-icon": {
      type: "Icon",
      props: {
        name: "shippingbox.fill",
        style: "title",
        foreground: "accent",
        accessibilityHidden: true,
      },
      children: [],
    },
    "header-title": {
      type: "Text",
      props: {
        content: { $template: "Order ${/order/number}" },
        style: "title2",
        weight: "bold",
      },
      children: [],
    },
    "header-spacer": { type: "Spacer", props: {}, children: [] },
    status: {
      type: "Badge",
      props: { label: { $state: "/order/status" }, tone: "success" },
      children: [],
    },
    "progress-card": {
      type: "Card",
      props: {},
      children: ["progress"],
    },
    progress: {
      type: "ProgressView",
      props: {
        value: { $state: "/order/progress" },
        label: { $template: "Arrives ${/order/eta}" },
      },
      children: [],
    },
    summary: {
      type: "Grid",
      props: { horizontalSpacing: "md" },
      children: ["summary-row"],
    },
    "summary-row": {
      type: "GridRow",
      props: {},
      children: ["items", "total"],
    },
    items: {
      type: "Card",
      props: {},
      children: ["items-label", "items-value"],
    },
    "items-label": {
      type: "Text",
      props: { content: "Items", style: "footnote", foreground: "secondary" },
      children: [],
    },
    "items-value": {
      type: "Text",
      props: { content: { $template: "${/order/items}" }, style: "title2" },
      children: [],
    },
    total: {
      type: "Card",
      props: {},
      children: ["total-label", "total-value"],
    },
    "total-label": {
      type: "Text",
      props: { content: "Total", style: "footnote", foreground: "secondary" },
      children: [],
    },
    "total-value": {
      type: "Text",
      props: { content: { $state: "/order/total" }, style: "title2" },
      children: [],
    },
    lines: {
      type: "VStack",
      props: { spacing: "sm", alignment: "leading" },
      repeat: { statePath: "/order/lines", key: "id" },
      children: ["line"],
    },
    line: {
      type: "NavigationLink",
      props: {
        route: "line",
        params: { name: { $item: "name" }, quantity: { $item: "quantity" }, price: { $item: "price" } },
      },
      children: ["line-summary"],
    },
    "line-summary": {
      type: "LabeledContent",
      props: {
        label: { $item: "name" },
        value: { $template: "${quantity} × ${price}" },
      },
      children: [],
    },
    details: {
      type: "DisclosureGroup",
      props: {
        label: "Delivery details",
        isExpanded: { $bindState: "/ui/detailsExpanded" },
      },
      children: ["help"],
    },
    help: {
      type: "Markdown",
      props: {
        content:
          "Leave at the door if nobody answers. Questions? [Contact support](https://example.com/support).",
        style: "callout",
      },
      children: [],
    },
    track: {
      type: "Button",
      props: {
        label: "Track package",
        systemImage: "location",
        style: "borderedProminent",
        fullWidth: true,
      },
      on: {
        press: {
          action: "openURL",
          params: { url: { $state: "/order/trackingURL" } },
        },
      },
      children: [],
    },
  },
};

const exampleSpec = {
  root: "app",
  state: {
    nav: { tab: "orders", ordersPath: [] },
    ...orderScreen.state,
    ui: { ...orderScreen.state.ui, showNote: false },
    form: { note: "" },
    settings: { notifications: true },
  },
  elements: {
    app: {
      type: "TabView",
      props: { selection: { $bindState: "/nav/tab" } },
      children: ["orders-tab", "account-tab"],
    },
    "orders-tab": {
      type: "Tab",
      props: { title: "Orders", systemImage: "shippingbox", value: "orders" },
      children: ["orders"],
    },
    orders: {
      type: "NavigationStack",
      props: { path: { $bindState: "/nav/ordersPath" }, title: "Order" },
      children: ["screen", "edit-button", "note-sheet", "line-screen"],
    },
    ...orderScreen.elements,
    "edit-button": {
      type: "ToolbarItem",
      props: { placement: "trailing" },
      children: ["edit"],
    },
    edit: {
      type: "Button",
      props: { label: "Note", systemImage: "square.and.pencil" },
      on: { press: { action: "present", params: { sheet: "note-sheet" } } },
      children: [],
    },
    "note-sheet": {
      type: "Sheet",
      props: { isPresented: { $bindState: "/ui/showNote" }, title: "Delivery note", detents: ["medium", "large"] },
      children: ["note-form", "cancel-item", "save-item"],
    },
    "note-form": { type: "Form", props: {}, children: ["note-section"] },
    "note-section": { type: "Section", props: { footer: "Shown to the courier." }, children: ["note"] },
    note: {
      type: "TextField",
      props: {
        label: "Note",
        value: { $bindState: "/form/note" },
        multiline: true,
        checks: [{ type: "required", message: "Write a note" }],
        validateOn: "blur",
      },
      children: [],
    },
    "cancel-item": { type: "ToolbarItem", props: { placement: "cancellation" }, children: ["cancel"] },
    cancel: {
      type: "Button",
      props: { label: "Cancel" },
      on: { press: { action: "dismiss" } },
      children: [],
    },
    "save-item": { type: "ToolbarItem", props: { placement: "confirmation" }, children: ["save"] },
    save: {
      type: "Button",
      props: { label: "Save" },
      on: {
        press: {
          action: "submit",
          params: { data: { $state: "/form" } },
          onSuccess: { action: "dismiss" },
        },
      },
      children: [],
    },
    "line-screen": {
      type: "NavigationDestination",
      props: { route: "line", title: { $item: "params/name" } },
      children: ["line-info"],
    },
    "line-info": {
      type: "Text",
      props: { content: { $template: "${params/quantity} × ${params/price}" }, padding: "lg" },
      children: [],
    },
    "account-tab": {
      type: "Tab",
      props: { title: "Account", systemImage: "person.crop.circle", value: "account" },
      children: ["account"],
    },
    account: { type: "Form", props: { title: "Account" }, children: ["prefs"] },
    prefs: { type: "Section", props: { header: "Notifications" }, children: ["notify"] },
    notify: {
      type: "Toggle",
      props: { label: "Delivery updates", isOn: { $bindState: "/settings/notifications" } },
      children: [],
    },
  },
};

/** Patch order: /root, then the data in /state, then elements top-down. */
const examplePatches = [
  { op: "add", path: "/root", value: exampleSpec.root },
  { op: "add", path: "/state", value: exampleSpec.state },
  ...Object.entries(exampleSpec.elements).map(([key, element]) => ({
    op: "add",
    path: `/elements/${key}`,
    value: element,
  })),
];

/** The example screen shown in the system prompt, as JSONL. Exported for tests. */
export const screenPromptExampleJsonl = examplePatches
  .map((patch) => JSON.stringify(patch))
  .join("\n");

// =============================================================================
// Prompt template
// =============================================================================

function styleLines(): string[] {
  return [
    "STYLE (modifier props every component accepts; applied outside the component in this order):",
    ...styleModifierNames.map(
      (name) => `- ${name}?: ${styleModifierDescriptions[name]}`,
    ),
    `Spacing tokens: ${spacingTokens.join(" | ")}. Corner radius tokens: ${cornerRadiusTokens.join(" | ")} ("full" is a capsule). Colour tokens: ${colorTokens.join(" | ")}: primary and secondary are text colours, accent is the app tint, background / surface / surfaceSecondary are the page, card and inset backgrounds, separator is the hairline colour of dividers and borders. The app's theme sets the exact values.`,
    `Border widths: ${borderWidthTokens.join(" | ")}. Shadows: ${shadowTokens.join(" | ")}.`,
    'Example: { "padding": "md", "background": "surface", "cornerRadius": "lg", "frame": { "maxWidth": "fill", "alignment": "leading" } }',
    'Borders and shadows set a surface apart from the page: a Card with "border": "separator" for a subtle outline, "shadow": "sm" or "md" to lift it, or both for a raised card ({ "type": "Card", "props": { "border": { "color": "separator", "width": "thin" }, "shadow": "md" } }). Use another colour token for a border that means something, such as "accent" for a selected tile. Use them on a few surfaces (cards, a highlighted tile), not on every element or row.',
    'Fixed sizes and ratios: an avatar circle is { "type": "Image", "props": { "url": { "$state": "/user/avatarURL" }, "systemName": "person.crop.circle.fill", "contentMode": "fill", "frame": { "width": 64, "height": 64 }, "aspectRatio": 1, "cornerRadius": "full" } }; a full-width photo is "frame": { "maxWidth": "fill" } with "aspectRatio": 1.78. Use offset only for small nudges, such as a status Icon over an avatar\'s corner.',
    `Animation curves: ${animationTokens.join(" | ")}. Transitions: ${transitionTokens.join(" | ")} (scale and move also fade).`,
    'Animation example: a VStack with "animation": "smooth" holding a Toggle bound to /ui/showDetails and a Card with "visible": { "$state": "/ui/showDetails" } and "transition": "moveTop"; the Card slides in when the Toggle turns on, and the rows below it move smoothly.',
    "",
  ];
}

function repeatLines(): string[] {
  return [
    'REPEAT (the element-level "repeat" field):',
    '- "repeat": { "statePath": "/inbox/messages", "key": "id" } on a List, LazyVStack, LazyHStack, LazyVGrid, VStack or Section renders its children once per item of that state array; the element itself renders once. "key" names a field that is unique and stable per item (an id): always set it, so rows keep their typed text, errors and selection when items are added, removed or reordered.',
    '- Inside the repeated children: { "$item": "title" } reads a field of the item ({ "$item": "" } is the whole item), { "$index": true } is its 0-based position, ${title} in a $template reads the item first, and { "$bindItem": "done" } binds an input two-way to the item\'s field (inputs with checks are validated per row).',
    '- In action params, { "$index": true } is the item\'s position and a top-level { "$item": "title" } is that field\'s state path; nest it ({ "id": { "$item": "id" } }) to pass the value. Delete a row with { "action": "removeState", "params": { "statePath": "/todos", "index": { "$index": true } } }; add one with { "action": "pushState", "params": { "statePath": "/todos", "value": { "id": "$id", "title": "", "done": false } } } ("$id" becomes a unique id).',
    '- A "visible" condition on the repeat element that reads $item filters its items: "visible": { "$item": "status", "eq": "todo" }. For a list inside each item use "repeat": { "statePath": { "$item": "comments" }, "key": "id" }.',
    '- Empty state: a sibling element with "visible": { "$state": "/todos/0", "not": true } shows only while the array is empty.',
    '- Loading more: on.endReached of a List or lazy stack runs when its last row appears, once per new last row; call the app\'s action there (e.g. "loadMore"), and show a ProgressView after the list with "visible": { "$state": "/feed/loading" }. on.refresh of a List runs on pull to refresh. The app loads the data into state; never invent an action the app does not offer.',
    "",
  ];
}

function swiftUIScreenPrompt(context: PromptContext): string {
  return [
    context.options.system ??
      "You are a screen generator for a native iOS app. You design SwiftUI screens (dashboards, details, summaries, settings, onboarding, empty states and forms) and whole apps of them (tabs, stack navigation, a sidebar, sheets), and describe them as a json-render spec.",
    "",
    ...outputFormatLines(
      context,
      "If no screen is needed, reply with text only.",
      'The patches build a spec { "root": "<key>", "elements": { "<key>": <element> }, "state": { ... } }. Emit /root first, then /state with the data the screen shows and every bound path seeded, then elements top-down (each parent before its children), so the screen renders progressively while streaming.',
      screenPromptExampleJsonl,
    ),
    ...elementLines({ repeat: true }),
    ...componentLines(context, new Set(styleModifierNames), new Set(lifecycleEvents)),
    ...styleLines(),
    ...dynamicValueLines(
      '- { "$bindState": "/form/email" } - two-way binding. Use on input props (value, isOn, selection) and DisclosureGroup isExpanded.',
      "/order/total",
      "/user/firstName",
    ),
    ...validationLines(context),
    ...visibilityLines("/ui/x"),
    ...repeatLines(),
    ...actionLines(context),
    ...editingLines(
      context,
      'To add an element, add it, append its key with {"op":"add","path":"/elements/<parent>/children/-","value":"<key>"}, and seed any state it reads or binds.',
    ),
    ...ruleLines(context, swiftUIScreenRules),
  ].join("\n");
}

// =============================================================================
// Schema
// =============================================================================

/**
 * The schema of the `swiftui-screen` catalog: the SwiftUI spec grammar (same elements,
 * state, `on`, `visible` and `watch` as forms, plus `repeat`) with the screen prompt. The root
 * may be any component.
 */
export const screenSchema = defineSchema(
  (s) => swiftUISchemaDefinition(s, { repeat: true }),
  {
    promptTemplate: swiftUIScreenPrompt,
    defaultRules: swiftUIScreenRules,
  },
);

export type SwiftUIScreenSchema = typeof screenSchema;
