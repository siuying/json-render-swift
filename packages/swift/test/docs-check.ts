/**
 * The checker behind docs-examples.test.ts: every JSON example the docs site shows must parse,
 * be of a recognised kind, and be valid for its catalog. The rules:
 *
 * Sources. Fenced ```json blocks in apps/docs/src/content/docs; the example element each
 * `<ComponentTable name=…>` generates (exampleElementCode); the file, or the excerpt of it, each
 * `<RepoFile>` embeds (repoFileView); and JSON literals in ```swift blocks (`swiftJsonLiterals`).
 *
 * Parsing. A block is one JSON document, or the members of an object without its braces
 * (`"key": value, …`), or one JSON document per non-empty line. Anything else fails, `skip`
 * blocks included.
 *
 * Kinds. Each value is classified by `classify` into exactly one kind, or fails; nothing is
 * "just data" unless an example is explicitly marked `kind=data`. A document (or a line) is:
 * `spec` (has `root`), `elements` (has `elements`: an excerpt of a spec), `patch` (has `op`),
 * `binding` (has `action`), `element` (`type` with element fields), `check` (`type` and
 * `message`), `path-entry` (`id` and `route`), `state` (only `state`), or an elements map (every
 * member an object with `type`). Members of an object are: an elements map, `state`, element
 * fields (`props`, `on`, `visible`, …), binding fields (`onSuccess`, `confirm`, …), an event map
 * (every member an action binding), or else props, which must all be props of one component.
 *
 * Validation. Each kind becomes a spec validated with `validateSpecForCatalog` for the page's
 * catalog: an element, props or field excerpt is mounted on the first catalog component that has
 * those props (or events), with the component's example props filling the rest; a binding goes on
 * the first component that emits `press`; a check in the `checks` of the first component with
 * checks. Structure is checked strictly first (`structureIssues`): `root` a string, `elements` an
 * object of objects, `type` a string, `children` an array of strings, no unknown spec or element
 * fields, bindings with a string `action`, object `params` and `confirm`, and `onSuccess` /
 * `onError` as a binding or `{ "set": {…} }`. An excerpt may leave out `children` (read as `[]`).
 * Errors always fail. Warnings fail too (unknown props, events, actions or check types; the host
 * actions and validators the docs use are listed below), unless the example is marked `warnings`
 * because its page explains them: a warning in an example is either a mistake or a point the
 * page makes.
 *
 * JSONL. Patch lines are applied one by one with core's stream compiler (as the bridge does), and
 * each must take effect: a line core would skip (not an object, no `op` or `path`), an unknown op,
 * a path that isn't a JSON Pointer, a missing `value` or `from`, a `replace`/`remove`/`move` of
 * nothing, a failed `test`, or a write core drops (an index past the end of an array) fails. A
 * stream starts at `/root` on an empty spec; an edit stream (any other first patch) must declare
 * the spec it edits with `base=<repo path>`. The result is validated as a whole spec when it is
 * complete, else as an excerpt rooted at `root`.
 *
 * Excerpts and navigation. An excerpt is mounted in a spec with a stub for each child key it
 * names but doesn't show; elements no shown element lists go in the first stub. Navigation issues
 * are checked: every stack, route, tab, tab view and sheet an excerpt names must resolve within
 * the excerpt, so a named-navigation error fails. The only navigation issues an excerpt may have
 * are about what it doesn't show: issues located at a stub, and the container warnings of a
 * `NavigationDestination` or `Tab` whose parent isn't shown. An excerpt that names targets it
 * doesn't show is marked `context=<repo path>`: its navigation is then checked with the elements
 * of that spec around it (the excerpt's own elements replace the context's ones by key). A
 * `<RepoFile>` excerpt's context is always the file it is cut from.
 *
 * Swift fences. A string literal whose content starts with `{` or `[` (a raw `#"…"#` or a
 * multi-line `"""…"""` without interpolation) is a JSON literal: it must parse. Passed to
 * `Spec(jsonString:)` it is a `spec`; passed in `withArguments:` (bridge calls) it is `data`;
 * otherwise it is classified like a fenced block. Swift dictionary literals (`JSONValue`) are
 * Swift, not JSON, and aren't checked here.
 *
 * Directives. `{/* spec-check: … *\/}` on the line before a fence, or an entry in the test's
 * annotation table, holds space-separated options: `catalog=swiftui|swiftui-screen|pdf`
 * (default: `pdf/**` pages PDF, `screens/**` screen, others forms), `kind=<kind>`, `type=<component>`
 * (for `kind=props`), `base=<repo path>`, `context=<repo path>`, `warnings`, and `skip` (parsed
 * and structure-checked, but not validated against a catalog, e.g. for a host component).
 * Parenthesised text is a comment.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createSpecStreamCompiler, parseSpecStreamLine } from "@json-render/core";
import { catalog, pdfCatalog, screenCatalog, validateSpecForCatalog } from "../src/index";
import { navigationIssues } from "../src/navigation-validate";
import { navigationComponentDefinitions, navigationPathEntry } from "../src/screen-navigation";
import type { SwiftUISpecIssue } from "../src/validate";
import { repoDir } from "./helpers";

export type CatalogName = "swiftui" | "swiftui-screen" | "pdf";

export const catalogs = {
  swiftui: catalog,
  "swiftui-screen": screenCatalog,
  pdf: pdfCatalog,
} as const;

/** Host actions the docs use in examples; a real app registers them. */
export const hostActions = [
  "log",
  "checkAvailability",
  "refreshInbox",
  "loadOrders",
  "save",
  "saveDraft",
  "contactSupport",
  "loadMore",
  "refresh",
  "signOut",
  "archive",
  "follow",
  "like",
  "share",
  "delete",
  "addToCart",
  "checkout",
  "track",
];

/** Host validators the docs use in examples; a real app registers them. */
export const hostValidators = ["postalCode", "postcodeUK"];

const KINDS = [
  "spec",
  "snapshot",
  "elements",
  "element",
  "patch",
  "binding",
  "check",
  "path-entry",
  "state",
  "element-fields",
  "binding-fields",
  "on",
  "props",
  "data",
] as const;
export type Kind = (typeof KINDS)[number];

export interface Directive {
  skip: boolean;
  warnings: boolean;
  catalog?: CatalogName;
  kind?: Kind;
  type?: string;
  base?: string;
  context?: string;
}

export const noDirective: Directive = { skip: false, warnings: false };

/** Parses `skip`, `warnings`, `catalog=…`, `kind=…`, `type=…`, `base=…`, `context=…`; `(…)` is a comment. */
export function parseDirective(text: string): Directive {
  const directive: Directive = { skip: false, warnings: false };
  for (const token of text.replace(/\([^)]*\)/g, " ").split(/\s+/).filter(Boolean)) {
    const [name, value] = token.split("=", 2) as [string, string | undefined];
    if (name === "skip" && value === undefined) directive.skip = true;
    else if (name === "warnings" && value === undefined) directive.warnings = true;
    else if (name === "catalog" && value && value in catalogs) directive.catalog = value as CatalogName;
    else if (name === "kind" && value && (KINDS as readonly string[]).includes(value)) directive.kind = value as Kind;
    else if (name === "type" && value) directive.type = value;
    else if (name === "base" && value) directive.base = value;
    else if (name === "context" && value) directive.context = value;
    else throw new Error(`unknown spec-check option "${token}"`);
  }
  return directive;
}

/** One example to check. */
export interface Example {
  /** Where it is, for messages (`file:line`). */
  source: string;
  code: string;
  catalog: CatalogName;
  directive: Directive;
}

/** Reads a repository file (`base=` and `context=` paths); tests pass their own. */
export type RepoReader = (path: string) => string;

export const readRepoFile: RepoReader = (path) => readFileSync(join(repoDir, path), "utf8");

type Record_ = Record<string, unknown>;
const isRecord = (v: unknown): v is Record_ => typeof v === "object" && v !== null && !Array.isArray(v);

// =============================================================================
// Parsing
// =============================================================================

export type Form = "document" | "members";

export interface Parsed {
  /** One value, or one per line. */
  values: { value: unknown; form: Form }[];
}

/** A JSON document, or the members of an object without its braces. */
function parseOne(code: string): { value: unknown; form: Form } {
  try {
    return { value: JSON.parse(code), form: "document" };
  } catch (error) {
    try {
      return { value: JSON.parse(`{${code}}`), form: "members" };
    } catch {
      throw error;
    }
  }
}

/** One JSON document or object members, or else one of those per non-empty line. */
export function parseCode(code: string): Parsed {
  try {
    return { values: [parseOne(code)] };
  } catch (error) {
    const lines = code.split("\n").filter((line) => line.trim() !== "");
    if (lines.length < 2) throw new Error(`not JSON: ${(error as Error).message}`);
    return {
      values: lines.map((line, index) => {
        try {
          return parseOne(line);
        } catch (lineError) {
          throw new Error(`not JSON (line ${index + 1}: ${(lineError as Error).message})`);
        }
      }),
    };
  }
}

// =============================================================================
// Kinds
// =============================================================================

const SPEC_FIELDS = ["root", "elements", "state"];
const ELEMENT_FIELDS = ["type", "props", "children", "visible", "on", "watch", "repeat"];
const BINDING_FIELDS = ["action", "params", "confirm", "onSuccess", "onError", "preventDefault"];
const CHECK_FIELDS = ["type", "args", "message"];
const PATH_ENTRY_FIELDS = ["id", "route", "params"];

const keysOf = (v: Record_) => Object.keys(v);
const within = (keys: string[], allowed: string[]) => keys.every((k) => allowed.includes(k));
const isBindingLike = (v: unknown): boolean =>
  (isRecord(v) && "action" in v) || (Array.isArray(v) && v.length > 0 && v.every((b) => isRecord(b) && "action" in b));
const isElementsMap = (v: Record_) =>
  keysOf(v).length > 0 && Object.values(v).every((e) => isRecord(e) && "type" in e);

/** The kind of one value, or a message saying why it has none. */
export function classify(value: unknown, form: Form, forced?: Kind): Kind | { error: string } {
  if (forced) return forced;
  if (!isRecord(value)) {
    return { error: `a ${Array.isArray(value) ? "JSON array" : typeof value} is not an example kind; mark it kind=data if it is meant as plain data` };
  }
  const keys = keysOf(value);
  if (form !== "members") {
    if ("root" in value) return "spec";
    if ("elements" in value) return "elements";
    if ("op" in value) return "patch";
    if ("action" in value) return "binding";
    if (typeof value.type === "string" && keys.some((k) => ELEMENT_FIELDS.includes(k) && k !== "type")) return "element";
    if ("type" in value && "message" in value) return "check";
    if ("id" in value && "route" in value) return "path-entry";
    if (keys.length === 1 && keys[0] === "state") return "state";
    if (isElementsMap(value)) return "elements";
    return { error: `no example kind has the fields ${keys.join(", ") || "(none)"}; mark it kind=data if it is meant as plain data` };
  }
  if (isElementsMap(value)) return "elements";
  if (keys.length === 1 && keys[0] === "state") return "state";
  if (keys.length > 0 && within(keys, SPEC_FIELDS)) return "elements";
  if (keys.length > 0 && within(keys, ELEMENT_FIELDS)) return "element-fields";
  if (keys.length > 0 && within(keys, BINDING_FIELDS)) return "binding-fields";
  if (keys.length > 0 && Object.values(value).every(isBindingLike)) return "on";
  if (keys.length > 0) return "props";
  return { error: "an empty excerpt is not an example" };
}

// =============================================================================
// Structure
// =============================================================================

function bindingIssues(binding: unknown, path: string, issues: string[]): void {
  if (Array.isArray(binding)) {
    binding.forEach((b, i) => bindingIssues(b, `${path}/${i}`, issues));
    return;
  }
  if (!isRecord(binding)) {
    issues.push(`${path}: an action binding must be an object`);
    return;
  }
  for (const key of keysOf(binding)) {
    if (!BINDING_FIELDS.includes(key)) issues.push(`${path}: unknown binding field "${key}"`);
  }
  if (typeof binding.action !== "string" || binding.action === "") issues.push(`${path}/action: must be an action name (a string)`);
  if ("params" in binding && !isRecord(binding.params)) issues.push(`${path}/params: must be an object`);
  if ("confirm" in binding && !isRecord(binding.confirm)) issues.push(`${path}/confirm: must be an object`);
  if ("preventDefault" in binding && typeof binding.preventDefault !== "boolean") issues.push(`${path}/preventDefault: must be a boolean`);
  for (const field of ["onSuccess", "onError"]) {
    if (!(field in binding)) continue;
    const followUp = binding[field];
    if (isRecord(followUp) && "set" in followUp) {
      if (keysOf(followUp).length !== 1 || !isRecord(followUp.set)) issues.push(`${path}/${field}: must be { "set": { pointer: value } } or an action binding`);
    } else {
      bindingIssues(followUp, `${path}/${field}`, issues);
    }
  }
}

/** Strict shape of one element; `excerpt` lets `children` be left out. */
export function elementIssues(key: string, element: unknown, excerpt: boolean): string[] {
  const path = `/elements/${key}`;
  const issues: string[] = [];
  if (!isRecord(element)) return [`${path}: an element must be an object`];
  for (const field of keysOf(element)) {
    if (!ELEMENT_FIELDS.includes(field)) issues.push(`${path}: unknown element field "${field}"`);
  }
  if (typeof element.type !== "string" || element.type === "") issues.push(`${path}/type: must be a component name (a string)`);
  if ("props" in element && !isRecord(element.props)) issues.push(`${path}/props: must be an object`);
  if (!("props" in element) && !excerpt) issues.push(`${path}/props: missing`);
  if ("children" in element) {
    if (!Array.isArray(element.children) || !element.children.every((c) => typeof c === "string")) {
      issues.push(`${path}/children: must be an array of element keys (strings)`);
    }
  } else if (!excerpt) {
    issues.push(`${path}/children: missing`);
  }
  for (const field of ["on", "watch"] as const) {
    if (!(field in element)) continue;
    const map = element[field];
    if (!isRecord(map)) {
      issues.push(`${path}/${field}: must be an object`);
      continue;
    }
    for (const [name, binding] of Object.entries(map)) bindingIssues(binding, `${path}/${field}/${name}`, issues);
  }
  if ("repeat" in element) {
    const repeat = element.repeat;
    if (!isRecord(repeat) || !(typeof repeat.statePath === "string" || (isRecord(repeat.statePath) && typeof repeat.statePath.$item === "string"))) {
      issues.push(`${path}/repeat: must be { "statePath": "/path" | { "$item": "field" }, "key"?: "field" }`);
    }
  }
  return issues;
}

/** Strict shape of a whole spec (or, with `excerpt`, of the elements an excerpt shows). */
export function structureIssues(spec: unknown, excerpt = false): string[] {
  if (!isRecord(spec)) return ["a spec must be an object"];
  const issues: string[] = [];
  for (const key of keysOf(spec)) if (!SPEC_FIELDS.includes(key)) issues.push(`unknown spec field "${key}"`);
  if (!excerpt && (typeof spec.root !== "string" || spec.root === "")) issues.push("/root: must be an element key (a string)");
  if (!isRecord(spec.elements)) {
    issues.push("/elements: must be an object of elements");
  } else {
    for (const [key, element] of Object.entries(spec.elements)) issues.push(...elementIssues(key, element, excerpt));
  }
  if ("state" in spec && !isRecord(spec.state)) issues.push("/state: must be an object");
  return issues;
}

// =============================================================================
// Excerpts
// =============================================================================

/** A placeholder for a child key an excerpt names but doesn't show; it holds `children`. */
function stub(catalogName: CatalogName, children: string[]): Record_ {
  if (children.length > 0) return { type: catalogName === "pdf" ? "View" : "VStack", props: {}, children };
  return catalogName === "pdf"
    ? { type: "Text", props: { text: "stub" }, children: [] }
    : { type: "Text", props: { content: "stub" }, children: [] };
}

/** Seeds `[]` at every literal repeat path an excerpt reads but doesn't seed. */
function seedRepeats(elements: Record_, state: Record_): Record_ {
  const seeded = structuredClone(state);
  for (const element of Object.values(elements)) {
    const path = isRecord(element) && isRecord(element.repeat) ? element.repeat.statePath : undefined;
    if (typeof path !== "string" || !path.startsWith("/")) continue;
    const segments = path.slice(1).split("/");
    let node: Record_ = seeded;
    for (const [index, segment] of segments.entries()) {
      if (index === segments.length - 1) {
        if (!(segment in node)) node[segment] = [];
      } else {
        if (!isRecord(node[segment])) node[segment] = {};
        node = node[segment] as Record_;
      }
    }
  }
  return seeded;
}

interface Mounted {
  spec: Record_;
  /** The keys of the elements the excerpt shows. */
  shown: Set<string>;
  /** The shown elements as written (`children` defaulted to `[]`), before mounting. */
  own: Record_;
  stubs: Set<string>;
}

/**
 * A spec rooted at `root` (default: the first element no other element lists as a child), with
 * `"children": []` where an excerpt leaves it out, its repeat arrays seeded, and stubs for child
 * keys it doesn't show. The first stub holds the excerpt's other unlisted elements (the elements
 * between them were left out), so they stay in their parent's scope.
 */
function mount(shownElements: Record_, catalogName: CatalogName, state?: unknown, fixedRoot?: string): Mounted {
  const elements: Record_ = Object.fromEntries(
    Object.entries(shownElements).map(([key, element]) => [
      key,
      isRecord(element) && !("children" in element) ? { ...element, children: [] } : element,
    ]),
  );
  const referenced = new Set<string>();
  const missing: string[] = [];
  for (const element of Object.values(elements)) {
    if (!isRecord(element) || !Array.isArray(element.children)) continue;
    for (const child of element.children) {
      if (typeof child !== "string") continue;
      referenced.add(child);
      if (!(child in elements) && !missing.includes(child)) missing.push(child);
    }
  }
  const unlisted = Object.keys(elements).filter((key) => !referenced.has(key));
  let root = fixedRoot ?? unlisted[0] ?? Object.keys(elements)[0] ?? "";
  if (fixedRoot !== undefined && !(fixedRoot in elements) && !missing.includes(fixedRoot)) missing.unshift(fixedRoot);
  const orphans = unlisted.filter((key) => key !== root);
  const all: Record_ = { ...elements };
  missing.forEach((key, index) => {
    all[key] = stub(catalogName, index === 0 ? orphans : []);
  });
  if (missing.length === 0 && orphans.length > 0) {
    const rootElement = all[root] as Record_;
    all[root] = { ...rootElement, children: [...(rootElement.children as string[]), ...orphans] };
  }
  if (root === "") root = "stub";
  if (!(root in all)) all[root] = stub(catalogName, []);
  return {
    spec: { root, elements: all, state: seedRepeats(elements, isRecord(state) ? state : {}) },
    shown: new Set(Object.keys(shownElements)),
    own: elements,
    stubs: new Set(Object.keys(all).filter((key) => !(key in shownElements))),
  };
}

const CONTAINER_TYPES: Record<string, string> = { NavigationDestination: "NavigationStack", Tab: "TabView" };

/** The element key an issue is located at (`/elements/<key>…`). */
function issueElement(issue: SwiftUISpecIssue): string | undefined {
  return /^\/elements\/([^/]+)/.exec(issue.path ?? "")?.[1]?.replace(/~1/g, "/").replace(/~0/g, "~");
}

/**
 * The issues of an excerpt. Without a context: the mounted spec's, with navigation checked by
 * the excerpt rule (issues at stubs, and container warnings of a destination or tab whose parent
 * isn't shown, are about what the excerpt leaves out). With a context: the issues at the shown
 * elements of the context spec with the shown elements put in (replacing those with their keys).
 */
function excerptIssues(mounted: Mounted, catalogName: CatalogName, context: Record_ | undefined): SwiftUISpecIssue[] {
  const selected = catalogs[catalogName];
  const own = mounted.spec.elements as Record_;
  const options = { hostActions, hostValidators };
  if (context) {
    const elements: Record_ = { ...(isRecord(context.elements) ? context.elements : {}) };
    for (const key of mounted.shown) elements[key] = mounted.own[key];
    const spec = { ...context, elements };
    return validateSpecForCatalog(selected, spec, options).issues.filter((issue) => {
      const key = issueElement(issue);
      return key !== undefined && mounted.shown.has(key);
    });
  }
  const issues = validateSpecForCatalog(selected, mounted.spec, options).issues.filter((issue) => issue.code !== "navigation");
  if (!selected.componentNames.includes("NavigationStack")) return issues;
  const parentOf = (key: string) =>
    Object.entries(own).find(([, e]) => isRecord(e) && Array.isArray(e.children) && e.children.includes(key))?.[0];
  for (const issue of navigationIssues({ elements: own })) {
    const key = issueElement(issue);
    if (key === undefined || !mounted.shown.has(key)) continue; // about a stub
    const container = CONTAINER_TYPES[String((own[key] as Record_).type)];
    if (container && issue.path === `/elements/${key}`) {
      const parent = parentOf(key);
      if (parent === undefined || !mounted.shown.has(parent)) continue; // its container isn't shown
    }
    issues.push(issue);
  }
  return issues;
}

// =============================================================================
// Kind checks
// =============================================================================

interface ComponentDef {
  props?: { shape?: Record<string, unknown> };
  events?: string[];
  example?: Record_;
}

/**
 * The components of a catalog in the order excerpts are mounted on: `Button` first (the usual
 * host of a binding), the app-structure components last (their example props name routes and
 * tabs, which would bring navigation issues of their own), the rest in catalog order.
 */
function components(catalogName: CatalogName): [string, ComponentDef][] {
  const all = Object.entries((catalogs[catalogName].data as { components: Record<string, ComponentDef> }).components);
  const navigation = new Set(Object.keys(navigationComponentDefinitions));
  const rank = ([name]: [string, ComponentDef]) => (name === "Button" ? 0 : navigation.has(name) ? 2 : 1);
  return [...all].sort((a, b) => rank(a) - rank(b));
}

/** The first component (in mounting order) that has every prop in `props`. */
function componentWithProps(catalogName: CatalogName, props: string[]): string | undefined {
  return components(catalogName).find(([, def]) => props.every((p) => Object.hasOwn(def.props?.shape ?? {}, p)))?.[0];
}

/** The first component (in mounting order) that emits every event in `events`. */
function componentWithEvents(catalogName: CatalogName, events: string[]): string | undefined {
  return components(catalogName).find(([, def]) => events.every((e) => def.events?.includes(e)))?.[0];
}

function exampleProps(catalogName: CatalogName, type: string): Record_ {
  const def = components(catalogName).find(([name]) => name === type)?.[1];
  return isRecord(def?.example) ? structuredClone(def.example) : {};
}

/** An element of `type` with the excerpt's fields; its props default to the component's example. */
function hostElement(catalogName: CatalogName, type: string, fields: Record_): Record_ {
  return { type, props: exampleProps(catalogName, type), children: [], ...fields };
}

const formatIssue = (issue: SwiftUISpecIssue) => `${issue.severity} ${issue.code ?? ""}: ${issue.message}`;

/** Failures of one value of a known kind (not patches: see `checkPatches`). */
function checkValue(value: unknown, kind: Kind, example: Example, read: RepoReader): string[] {
  const { catalog: catalogName, directive } = example;
  const context = directive.context ? (JSON.parse(read(directive.context)) as Record_) : undefined;
  const failures: string[] = [];
  let mounted: Mounted | undefined;
  let whole: Record_ | undefined;
  const fail = (message: string) => failures.push(`${kind}: ${message}`);
  const v = value as Record_;

  switch (kind) {
    case "data":
      return [];
    case "spec":
      failures.push(...structureIssues(value).map((m) => `spec: ${m}`));
      whole = v;
      break;
    case "snapshot":
      if (!isRecord(value)) return ["snapshot: a spec must be an object"];
      return checkSnapshot(v, catalogName, directive, false).map((m) => `snapshot: ${m}`);
    case "elements": {
      if (!isRecord(value)) return ["elements: must be an object"];
      const map = "elements" in v ? v.elements : v;
      if ("elements" in v) {
        for (const key of keysOf(v)) if (!["elements", "state"].includes(key)) fail(`unknown field "${key}" next to "elements"`);
      }
      if (!isRecord(map)) return [...failures, "elements: /elements must be an object of elements"];
      failures.push(...structureIssues({ elements: map, ...("state" in v ? { state: v.state } : {}) }, true).map((m) => `elements: ${m}`));
      mounted = mount(map, catalogName, v.state);
      break;
    }
    case "element":
      failures.push(...elementIssues("example", value, true).map((m) => `element: ${m}`));
      mounted = mount({ example: value }, catalogName);
      break;
    case "state":
      if (!isRecord(v.state)) return ["state: the state root must be an object"];
      mounted = mount({ stub: stub(catalogName, []) }, catalogName, v.state);
      break;
    case "element-fields": {
      let type = typeof v.type === "string" ? v.type : undefined;
      if (!type && isRecord(v.props)) {
        type = componentWithProps(catalogName, keysOf(v.props));
        if (!type) return [`element-fields: no ${catalogName} component has the props ${keysOf(v.props).join(", ")}`];
      }
      if (!type && isRecord(v.on)) {
        type = componentWithEvents(catalogName, keysOf(v.on));
        if (!type) return [`element-fields: no ${catalogName} component emits ${keysOf(v.on).join(", ")}`];
      }
      // Fields that need no particular component (`visible`, `repeat`, `watch`) go on a Text.
      type ??= "Text";
      const element = hostElement(catalogName, type, v);
      failures.push(...elementIssues("example", element, true).map((m) => `element-fields: ${m}`));
      mounted = mount({ example: element }, catalogName);
      break;
    }
    case "props": {
      if (!isRecord(value)) return ["props: must be an object"];
      const type = directive.type ?? componentWithProps(catalogName, keysOf(v));
      if (!type) return [`props: no ${catalogName} component has the props ${keysOf(v).join(", ")}`];
      mounted = mount({ example: hostElement(catalogName, type, { props: { ...exampleProps(catalogName, type), ...v } }) }, catalogName);
      break;
    }
    case "check": {
      for (const key of keysOf(v)) if (!CHECK_FIELDS.includes(key)) fail(`unknown check field "${key}"`);
      const type = componentWithProps(catalogName, ["checks"]);
      if (!type) return [`check: the ${catalogName} catalog has no component with checks`];
      mounted = mount({ example: hostElement(catalogName, type, { props: { ...exampleProps(catalogName, type), checks: [value] } }) }, catalogName);
      break;
    }
    case "binding":
    case "binding-fields":
    case "on": {
      const on: Record_ =
        kind === "on" ? v : { press: kind === "binding" ? value : { action: "save", ...v } };
      const issues: string[] = [];
      for (const [event, binding] of Object.entries(on)) bindingIssues(binding, `/on/${event}`, issues);
      failures.push(...issues.map((m) => `${kind}: ${m}`));
      const type = componentWithEvents(catalogName, keysOf(on));
      if (!type) return [...failures, `${kind}: no ${catalogName} component emits ${keysOf(on).join(", ")} (does this catalog have actions?)`];
      mounted = mount({ example: hostElement(catalogName, type, { on }) }, catalogName);
      break;
    }
    case "path-entry": {
      for (const key of keysOf(v)) if (!PATH_ENTRY_FIELDS.includes(key)) fail(`unknown path entry field "${key}"`);
      const parsed = navigationPathEntry.safeParse(value);
      if (!parsed.success) failures.push(...parsed.error.issues.map((i) => `path-entry: /${i.path.join("/")}: ${i.message}`));
      return failures;
    }
    case "patch":
      throw new Error("patches are checked by checkPatches");
  }

  if (directive.skip) return failures;
  const issues = whole
    ? validateSpecForCatalog(catalogs[catalogName], whole, { hostActions, hostValidators }).issues
    : excerptIssues(mounted!, catalogName, context);
  for (const issue of issues) {
    if (issue.severity === "error" || !directive.warnings) failures.push(`${kind}: ${formatIssue(issue)}`);
  }
  return failures;
}

// =============================================================================
// Patches
// =============================================================================

const OPS = ["add", "remove", "replace", "move", "copy", "test"];

function deepEqual(a: unknown, b: unknown): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

/** A JSON Pointer's reference tokens, unescaped. */
function pointerTokens(path: string): string[] {
  return path === "" ? [] : path.slice(1).split("/").map((t) => t.replace(/~1/g, "/").replace(/~0/g, "~"));
}

/** An array index token as RFC 6901 writes it: no sign, no leading zero, nothing after the digits. */
const ARRAY_INDEX = /^(0|[1-9][0-9]*)$/;

/**
 * The value at `path`, read by the actual type of each parent: an array item only by a canonical
 * index token (`0x` and `01` name no item), an object member by its exact key (`-` included).
 */
function lookup(doc: unknown, path: string): { found: boolean; value?: unknown } {
  let current = doc;
  for (const token of pointerTokens(path)) {
    if (Array.isArray(current)) {
      if (!ARRAY_INDEX.test(token) || Number(token) >= current.length) return { found: false };
      current = current[Number(token)];
    } else if (isRecord(current) && Object.hasOwn(current, token)) {
      current = current[token];
    } else {
      return { found: false };
    }
  }
  return { found: true, value: current };
}

/**
 * Why `path` names no location `op` can write in `doc`, if it doesn't: a token below an array
 * that isn't a canonical index (`-` only as the last token of an `add`, `copy` or `move`
 * destination, an append). Below an object any token is a key, `-` included.
 */
function arrayTokenIssue(doc: unknown, path: string, op: string): string | undefined {
  const tokens = pointerTokens(path);
  let current = doc;
  for (const [index, token] of tokens.entries()) {
    const last = index === tokens.length - 1;
    if (Array.isArray(current)) {
      if (last && token === "-" && ["add", "copy", "move"].includes(op)) return undefined;
      if (!ARRAY_INDEX.test(token)) return `"${token}" in ${path} is not an array index (the parent is an array)`;
      current = current[Number(token)];
    } else if (isRecord(current)) {
      current = current[token];
    } else {
      return undefined;
    }
  }
  return undefined;
}

/** The value at `path` after a write there (`-` below an array reads its last item). */
function written(doc: unknown, path: string): unknown {
  const tokens = pointerTokens(path);
  if (tokens.at(-1) === "-") {
    const parent = lookup(doc, path.slice(0, -2)).value;
    if (Array.isArray(parent)) return parent[parent.length - 1];
  }
  return lookup(doc, path).value;
}

/** Applies patch lines with core's stream compiler; returns the result and each line's diagnostics. */
export function applyPatches(lines: unknown[], base: Record_ = {}): { spec: Record_; diagnostics: string[] } {
  const compiler = createSpecStreamCompiler<Record_>(structuredClone(base));
  const diagnostics: string[] = [];
  lines.forEach((patch, index) => {
    const at = `line ${index + 1}`;
    const text = JSON.stringify(patch);
    if (!isRecord(patch)) return diagnostics.push(`${at}: not a JSON object, core skips it`);
    if (parseSpecStreamLine(text) === null) return diagnostics.push(`${at}: core skips it (a patch needs "op" and "path")`);
    const { op, path, from } = patch;
    if (typeof op !== "string" || !OPS.includes(op)) return diagnostics.push(`${at}: unknown op ${JSON.stringify(op)} (core ignores it)`);
    if (typeof path !== "string" || (path !== "" && !path.startsWith("/"))) return diagnostics.push(`${at}: path ${JSON.stringify(path)} is not a JSON Pointer`);
    if (["add", "replace", "test"].includes(op) && !("value" in patch)) return diagnostics.push(`${at}: ${op} needs a value`);
    if (["move", "copy"].includes(op) && (typeof from !== "string" || !from.startsWith("/"))) return diagnostics.push(`${at}: ${op} needs a "from" pointer`);
    const before = structuredClone(compiler.getResult());
    const tokenIssue = arrayTokenIssue(before, path, op) ?? (["move", "copy"].includes(op) ? arrayTokenIssue(before, from as string, "from") : undefined);
    if (tokenIssue) return diagnostics.push(`${at}: ${op}: ${tokenIssue}`);
    if (["replace", "remove"].includes(op) && !lookup(before, path).found) return diagnostics.push(`${at}: ${op} of ${path}, which doesn't exist`);
    if (["move", "copy"].includes(op) && !lookup(before, from as string).found) return diagnostics.push(`${at}: ${op} from ${String(from)}, which doesn't exist`);
    const expected = op === "move" || op === "copy" ? lookup(before, from as string).value : patch.value;
    try {
      compiler.push(`${text}\n`);
    } catch (error) {
      return diagnostics.push(`${at}: ${(error as Error).message}`);
    }
    const after = compiler.getResult();
    if (op === "remove") {
      if (deepEqual(before, after)) diagnostics.push(`${at}: remove of ${path} changed nothing`);
    } else if (op !== "test" && !deepEqual(written(after, path), expected)) {
      diagnostics.push(`${at}: core dropped the ${op} at ${path} (no such array index, or a reserved key)`);
    }
    return undefined;
  });
  return { spec: compiler.getResult(), diagnostics };
}

function checkPatches(lines: unknown[], example: Example, read: RepoReader): string[] {
  const { directive, catalog: catalogName } = example;
  const first = lines[0] as Record_;
  const base = directive.base ? (JSON.parse(read(directive.base)) as Record_) : undefined;
  if (!base && !(first.op === "add" && first.path === "/root")) {
    return ["patch: a stream starts with /root; an edit stream must declare the spec it edits with base=<repo path>"];
  }
  const { spec, diagnostics } = applyPatches(lines, base);
  const failures = diagnostics.map((d) => `patch ${d}`);
  failures.push(...checkSnapshot(spec, catalogName, directive, Boolean(base)).map((m) => `patch result: ${m}`));
  return failures;
}

/** Whether every child key and the root of a spec are present. */
function isComplete(spec: Record_): boolean {
  const elements = isRecord(spec.elements) ? spec.elements : {};
  return (
    typeof spec.root === "string" &&
    Object.hasOwn(elements, spec.root) &&
    Object.values(elements).every(
      (e) => !isRecord(e) || !Array.isArray(e.children) || e.children.every((c) => typeof c !== "string" || Object.hasOwn(elements, c)),
    )
  );
}

/**
 * A spec as it may be mid-stream (a JSONL result, a `Spec(jsonString:)` literal): its elements
 * are checked strictly; it is validated as a whole spec when complete (or `whole`), else as an
 * excerpt rooted at `root`, so children and a root that haven't arrived yet are stubs.
 */
function checkSnapshot(spec: Record_, catalogName: CatalogName, directive: Directive, whole: boolean): string[] {
  const failures = structureIssues(spec);
  if (failures.length > 0 || directive.skip) return failures;
  const issues =
    whole || isComplete(spec)
      ? validateSpecForCatalog(catalogs[catalogName], spec, { hostActions, hostValidators }).issues
      : excerptIssues(mount(spec.elements as Record_, catalogName, spec.state, spec.root as string), catalogName, undefined);
  for (const issue of issues) {
    if (issue.severity === "error" || !directive.warnings) failures.push(formatIssue(issue));
  }
  return failures;
}

// =============================================================================
// Examples
// =============================================================================

/** Everything wrong with an example (empty when it passes). */
export function checkExample(example: Example, read: RepoReader = readRepoFile): string[] {
  let parsed: Parsed;
  try {
    parsed = parseCode(example.code);
  } catch (error) {
    return [(error as Error).message];
  }
  const failures: string[] = [];
  const several = parsed.values.length > 1;
  const kinds = parsed.values.map(({ value, form }) => classify(value, form, example.directive.kind));
  kinds.forEach((kind, index) => {
    if (typeof kind === "object") failures.push(several ? `line ${index + 1}: ${kind.error}` : kind.error);
  });
  if (failures.length > 0) return failures;
  const patches = kinds.filter((kind) => kind === "patch").length;
  if (patches > 0) {
    if (patches !== kinds.length) return ["a block mixes JSON patches with other kinds"];
    if (parsed.values.some(({ form }) => form === "members")) return ["a patch line must be a JSON object"];
    return checkPatches(parsed.values.map(({ value }) => value), example, read);
  }
  parsed.values.forEach(({ value }, index) => {
    const prefix = several ? `line ${index + 1}: ` : "";
    failures.push(...checkValue(value, kinds[index] as Kind, example, read).map((m) => prefix + m));
  });
  return failures;
}

/** Which catalog a repository spec file belongs to, by its directory. */
export function fileCatalog(path: string): CatalogName | undefined {
  if (path.startsWith("fixtures/specs/")) return "swiftui";
  if (path.startsWith("fixtures/screens/")) return "swiftui-screen";
  if (path.startsWith("fixtures/pdf/")) return "pdf";
  return undefined;
}

/**
 * A repository file `<RepoFile>` embeds: the whole file must pass (a `.json` file as a spec, a
 * `.jsonl` file as a complete stream), and an excerpt of it is checked with the file as its context.
 */
export function checkRepoFile(
  source: string,
  path: string,
  raw: string,
  view: { code: string; excerpt: boolean },
  read: RepoReader = readRepoFile,
): string[] {
  const catalogName = fileCatalog(path);
  if (path.endsWith(".txt")) return [];
  if (!catalogName) return [`${path}: not a spec file the check knows the catalog of`];
  const directive: Directive = { ...noDirective, kind: path.endsWith(".jsonl") ? undefined : "spec" };
  const failures = checkExample({ source, code: raw.trimEnd(), catalog: catalogName, directive }, read).map((m) => `${path}: ${m}`);
  if (path.endsWith(".jsonl")) {
    const { spec } = applyPatches(parseCode(raw.trimEnd()).values.map(({ value }) => value));
    const elements = isRecord(spec.elements) ? spec.elements : {};
    const missing = Object.values(elements).flatMap((e) => (isRecord(e) && Array.isArray(e.children) ? e.children.filter((c) => !(c in elements)) : []));
    if (missing.length > 0) failures.push(`${path}: the stream doesn't build a complete spec (missing ${missing.join(", ")})`);
  }
  if (view.excerpt && failures.length === 0) {
    if (path.endsWith(".jsonl")) {
      // The first lines of the stream (then "…"): each one is a line of the file, checked above.
      for (const line of view.code.split("\n").filter((l) => l !== "…")) {
        if (!raw.split("\n").includes(line)) failures.push(`${path}: shown line is not in the file: ${line}`);
      }
    } else {
      const contextRead: RepoReader = (p) => (p === path ? raw : read(p));
      failures.push(
        ...checkExample({ source, code: view.code, catalog: catalogName, directive: { ...noDirective, context: path } }, contextRead).map(
          (m) => `${path} (excerpt): ${m}`,
        ),
      );
    }
  }
  return failures;
}

// =============================================================================
// Swift fences
// =============================================================================

export interface SwiftJsonLiteral {
  /** 1-based line of the literal within the fence. */
  line: number;
  code: string;
  directive: Directive;
}

/** The content of an ordinary (escaped) Swift string literal, its escapes resolved. */
function unescapeSwift(content: string): string {
  const simple: Record<string, string> = { "0": "\0", "\\": "\\", t: "\t", n: "\n", r: "\r", '"': '"', "'": "'" };
  return content.replace(/\\(u\{([0-9a-fA-F]{1,8})\}|.)/g, (all, escape: string, hex?: string) =>
    hex !== undefined ? String.fromCodePoint(Number.parseInt(hex, 16)) : (simple[escape] ?? all),
  );
}

/**
 * Whether the content of a non-raw Swift string literal interpolates: an unescaped `\(`. Escape
 * sequences are scanned in order, so an escaped backslash (`\\`) followed by `(` stays literal.
 */
function interpolates(content: string): boolean {
  for (let index = 0; index < content.length; index++) {
    if (content[index] !== "\\") continue;
    if (content[index + 1] === "(") return true;
    index++; // the escaped character
  }
  return false;
}

/**
 * JSON literals in Swift code: string literals whose content starts with `{` or `[` — raw
 * `#"…"#` strings, multi-line `"""…"""` strings (raw or without interpolation), and ordinary
 * one-line `"…"` strings without interpolation (escapes resolved) that are passed to one of the
 * calls below or hold an escaped quote. A literal passed to
 * `Spec(jsonString:)` is a spec, one in `withArguments:` bridge-call data; any other is
 * classified like a fenced block.
 */
export function swiftJsonLiterals(code: string): SwiftJsonLiteral[] {
  const literals: SwiftJsonLiteral[] = [];
  const lineAt = (index: number) => code.slice(0, index).split("\n").length;
  const add = (content: string, start: number, raw: boolean, escaped = false) => {
    if (!/^\s*[[{]/.test(content)) return;
    if (!raw && interpolates(content)) return; // interpolated: not a literal
    const json = raw ? content : escaped ? unescapeSwift(content) : content.replace(/\\(["\\])/g, "$1");
    // The code before the literal on its line decides what it is passed to.
    const before = code.slice(code.lastIndexOf("\n", start - 1) + 1, start);
    let kind: Kind | undefined;
    if (/Spec\(\s*jsonString:\s*$/.test(before)) kind = "snapshot";
    else if (/withArguments:/.test(before)) kind = "data";
    // An ordinary string passed elsewhere is JSON only when it quotes something (`"[DONE]"` isn't).
    if (escaped && !kind && !content.includes('\\"')) return;
    literals.push({ line: lineAt(start), code: json.trim(), directive: { ...noDirective, kind } });
  };
  const multi = /(#?)"""\n([\s\S]*?)\n[ \t]*"""\1/g;
  const taken: [number, number][] = [];
  for (let m = multi.exec(code); m; m = multi.exec(code)) {
    add(m[2] ?? "", m.index, m[1] === "#");
    taken.push([m.index, m.index + m[0].length]);
  }
  const single = /#"(.*?)"#/g;
  for (let m = single.exec(code); m; m = single.exec(code)) {
    if (taken.some(([s, e]) => m!.index >= s && m!.index < e)) continue;
    add(m[1] ?? "", m.index, true);
    taken.push([m.index, m.index + m[0].length]);
  }
  // Ordinary strings, in the code left once the raw and multi-line literals are blanked out (same
  // length, so offsets and lines stay put).
  let rest = code;
  for (const [s, e] of taken) rest = rest.slice(0, s) + rest.slice(s, e).replace(/[^\n]/g, " ") + rest.slice(e);
  const escaped = /"((?:[^"\\\n]|\\.)*)"/g;
  for (let m = escaped.exec(rest); m; m = escaped.exec(rest)) add(m[1] ?? "", m.index, false, true);
  return literals;
}

// =============================================================================
// MDX scanning
// =============================================================================

export interface Fence {
  line: number;
  lang: string;
  code: string;
  /** The `{/* spec-check: … *\/}` comment on the line before the fence, if any. */
  directive: string | undefined;
}

/** The fenced code blocks of an MDX page (``` or longer, possibly indented). */
export function fences(text: string): Fence[] {
  const lines = text.split("\n");
  const found: Fence[] = [];
  for (let i = 0; i < lines.length; i++) {
    const open = /^(\s*)(`{3,})([\w-]*)/.exec(lines[i] ?? "");
    if (!open) continue;
    const indent = open[1] ?? "";
    const fence = open[2] ?? "```";
    const body: string[] = [];
    let j = i + 1;
    for (; j < lines.length; j++) {
      const line = lines[j] ?? "";
      if (line.trim() === fence) break;
      body.push(line.startsWith(indent) ? line.slice(indent.length) : line);
    }
    let previous = i - 1;
    while (previous >= 0 && (lines[previous] ?? "").trim() === "") previous--;
    const directive = /\{\/\*\s*spec-check:\s*(.*?)\s*\*\/\}/.exec(lines[previous] ?? "")?.[1];
    found.push({ line: i + 1, lang: open[3] ?? "", code: body.join("\n"), directive });
    i = j;
  }
  return found;
}

export interface Tag {
  line: number;
  attributes: Record<string, string | number | boolean | string[]>;
}

/** Self-closing `<Name … />` tags of an MDX page, with string, number, boolean and string-array attributes. */
export function tags(text: string, name: string): Tag[] {
  const found: Tag[] = [];
  const pattern = new RegExp(`<${name}\\b([^>]*?)/>`, "g");
  for (let m = pattern.exec(text); m; m = pattern.exec(text)) {
    const attributes: Tag["attributes"] = {};
    const attr = /(\w+)(?:=(?:"([^"]*)"|\{([^}]*)\}))?/g;
    for (let a = attr.exec(m[1] ?? ""); a; a = attr.exec(m[1] ?? "")) {
      const [, key, string, expression] = a;
      if (!key) continue;
      if (string !== undefined) attributes[key] = string;
      else if (expression !== undefined) attributes[key] = JSON.parse(expression) as string[] | number | boolean;
      else attributes[key] = true;
    }
    found.push({ line: text.slice(0, m.index).split("\n").length, attributes });
  }
  return found;
}
