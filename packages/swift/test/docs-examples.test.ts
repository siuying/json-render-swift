/**
 * Every fenced JSON example on the docs site (apps/docs/src/content/docs) must parse, and every
 * spec-shaped example must validate against the catalog of its page:
 *
 * - a whole spec (`root` + `elements`): validated as is;
 * - an `elements` excerpt or a single element (`type` + `props`): validated as a spec rooted at its
 *   first unreferenced element, with stubs for the child keys the excerpt doesn't show;
 * - an action binding (`action` + `params`): validated as the `press` binding of a `Button`;
 * - JSON Patch lines (`op` + `path`): compiled, and validated when they build a whole spec;
 * - anything else (state, request bodies, results): parsed only.
 *
 * The catalog follows the page: `pdf/**` uses the PDF catalog, `screens/**` the screen catalog,
 * every other page the forms catalog. An MDX comment on the line before a fence overrides it:
 * `{/* spec-check: catalog=swiftui-screen *\/}` (or `pdf`, `swiftui`), or skips the block with
 * `{/* spec-check: skip *\/}` (for deliberately invalid examples). Errors and warnings (unknown
 * props, events or actions) fail; `{/* spec-check: warnings *\/}` allows the warnings of an example
 * whose page explains them.
 */
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { createSpecStreamCompiler } from "@json-render/core";
import { describe, expect, it } from "vitest";
import { catalog, pdfCatalog, screenCatalog, validateSpecForCatalog } from "../src/index";
import { repoDir } from "./helpers";

type CatalogName = "swiftui" | "swiftui-screen" | "pdf";

const docsDir = join(repoDir, "apps", "docs", "src", "content", "docs");

const catalogs = {
  swiftui: catalog,
  "swiftui-screen": screenCatalog,
  pdf: pdfCatalog,
} as const;

/** Host actions the docs use in examples; a real app registers them. */
const hostActions = [
  "log",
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

interface Block {
  file: string;
  line: number;
  code: string;
  catalog: CatalogName;
  skip: boolean;
  allowWarnings: boolean;
}

function mdxFiles(dir: string): string[] {
  return readdirSync(dir)
    .sort()
    .flatMap((name) => {
      const path = join(dir, name);
      if (statSync(path).isDirectory()) return mdxFiles(path);
      return name.endsWith(".mdx") || name.endsWith(".md") ? [path] : [];
    });
}

function pageCatalog(file: string): CatalogName {
  const rel = relative(docsDir, file);
  if (rel.startsWith("pdf/")) return "pdf";
  if (rel.startsWith("screens/")) return "swiftui-screen";
  return "swiftui";
}

function jsonBlocks(file: string): Block[] {
  const lines = readFileSync(file, "utf8").split("\n");
  const blocks: Block[] = [];
  for (let i = 0; i < lines.length; i++) {
    const open = /^(\s*)(`{3,})json\b/.exec(lines[i] ?? "");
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
    const directive = /\{\/\*\s*spec-check:\s*(.*?)\s*\*\/\}/.exec(lines[previous] ?? "")?.[1] ?? "";
    const override = /catalog=([\w-]+)/.exec(directive)?.[1] as CatalogName | undefined;
    if (override && !(override in catalogs)) throw new Error(`${file}:${i + 1}: unknown catalog ${override}`);
    blocks.push({
      file: relative(docsDir, file),
      line: i + 1,
      code: body.join("\n"),
      catalog: override ?? pageCatalog(file),
      skip: /\bskip\b/.test(directive),
      allowWarnings: /\bwarnings\b/.test(directive),
    });
    i = j;
  }
  return blocks;
}

/**
 * The JSON values of a block: one document, one per non-empty line, or the members of an object
 * excerpt (`"key": value, …` without the braces).
 */
function parseValues(code: string): unknown[] {
  try {
    return [JSON.parse(code)];
  } catch {
    try {
      return [JSON.parse(`{${code}}`)];
    } catch {
      return code
        .split("\n")
        .filter((line) => line.trim() !== "")
        .map((line) => {
          try {
            return JSON.parse(line);
          } catch {
            return JSON.parse(`{${line}}`);
          }
        });
    }
  }
}

type Record_ = Record<string, unknown>;
const isRecord = (v: unknown): v is Record_ => typeof v === "object" && v !== null && !Array.isArray(v);

/** A placeholder for a child key an excerpt names but doesn't show; it holds `children`. */
function stub(catalogName: CatalogName, children: string[]): Record_ {
  if (children.length > 0) {
    return { type: catalogName === "pdf" ? "View" : "VStack", props: {}, children };
  }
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

/**
 * A spec rooted at the first element no other element lists as a child, with `"children": []`
 * where an excerpt leaves it out, its repeat arrays seeded, and stubs for child keys it doesn't
 * show. The first stub holds the excerpt's other unlisted elements (the elements between them were
 * left out of the excerpt), so they stay in their parent's scope.
 */
function specFromElements(elements: Record_, catalogName: CatalogName, state?: unknown): Record_ {
  elements = Object.fromEntries(
    Object.entries(elements).map(([key, element]) => [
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
  const root = unlisted[0] ?? Object.keys(elements)[0] ?? "";
  const orphans = unlisted.slice(1);
  const all: Record_ = { ...elements };
  missing.forEach((key, index) => {
    all[key] = stub(catalogName, index === 0 ? orphans : []);
  });
  if (missing.length === 0 && orphans.length > 0) {
    all[root] = { ...(all[root] as Record_), children: [...((all[root] as Record_).children as string[]), ...orphans] };
  }
  return { root, elements: all, state: seedRepeats(elements, isRecord(state) ? state : {}) };
}

type Check = { kind: string; spec?: Record_; patchLines?: string[] };

const isElement = (v: unknown): boolean =>
  isRecord(v) && typeof v.type === "string" && ("props" in v || "children" in v);
const isBinding = (v: unknown): boolean =>
  (isRecord(v) && typeof v.action === "string") || (Array.isArray(v) && v.every(isBinding));

function button(on: Record_): Record_ {
  return { type: "Button", props: { label: "Run" }, on, children: [] };
}

function classify(value: unknown, catalogName: CatalogName): Check {
  if (!isRecord(value)) return { kind: "data" };
  if ("root" in value && isRecord(value.elements)) return { kind: "spec", spec: value };
  if (isRecord(value.elements)) {
    return { kind: "elements", spec: specFromElements(value.elements, catalogName, value.state) };
  }
  if (isElement(value)) {
    return { kind: "element", spec: specFromElements({ example: value }, catalogName) };
  }
  const entries = Object.entries(value);
  // An excerpt of the elements map: "key": { "type": … }, …
  if (entries.length > 0 && entries.every(([, v]) => isElement(v))) {
    return { kind: "elements", spec: specFromElements(value, catalogName) };
  }
  if (catalogName !== "pdf") {
    // An action binding, an `on` field, or an event map ("press": …).
    if (isBinding(value)) return { kind: "action", spec: specFromElements({ button: button({ press: value }) }, catalogName) };
    if (entries.length === 1 && isRecord(value.on)) {
      return { kind: "on", spec: specFromElements({ button: button(value.on) }, catalogName) };
    }
    if (entries.length > 0 && entries.every(([key, v]) => !key.startsWith("on") && isBinding(v))) {
      return { kind: "on", spec: specFromElements({ button: button(value) }, catalogName) };
    }
  }
  // A `visible` field.
  if (entries.length === 1 && "visible" in value) {
    const text = catalogName === "pdf" ? { text: "Shown" } : { content: "Shown" };
    return {
      kind: "visible",
      spec: specFromElements({ text: { type: "Text", props: text, visible: value.visible, children: [] } }, catalogName),
    };
  }
  if (typeof value.op === "string" && typeof value.path === "string") return { kind: "patch" };
  return { kind: "data" };
}

const blocks = mdxFiles(docsDir).flatMap(jsonBlocks);

describe("docs JSON examples", () => {
  it("finds the examples", () => {
    expect(blocks.length).toBeGreaterThan(100);
  });

  for (const block of blocks) {
    const name = `${block.file}:${block.line}`;
    it.skipIf(block.skip)(`${name} (${block.catalog})`, () => {
      let values: unknown[];
      try {
        values = parseValues(block.code);
      } catch (error) {
        throw new Error(`${name}: not JSON (${(error as Error).message}). Mark it {/* spec-check: skip */} if intended.`);
      }
      const patches = values.filter((v) => classify(v, block.catalog).kind === "patch");
      const checks = values.map((v) => classify(v, block.catalog)).filter((c) => c.spec);
      if (patches.length > 0) {
        const compiler = createSpecStreamCompiler<Record_>();
        compiler.push(`${patches.map((p) => JSON.stringify(p)).join("\n")}\n`);
        const spec = compiler.getResult();
        if (typeof spec.root === "string" && spec.root !== "" && isRecord(spec.elements)) {
          checks.push({ kind: "stream", spec });
        }
      }
      for (const check of checks) {
        const result = validateSpecForCatalog(catalogs[block.catalog], check.spec, { hostActions });
        const failing = result.issues.filter((issue) => {
          // A partial stream or an excerpt may name children it doesn't show, and an excerpt is
          // mounted without the navigation container around it.
          if (check.kind !== "spec" && (issue.code === "missing_child" || issue.code === "navigation")) return false;
          return issue.severity === "error" || !block.allowWarnings;
        });
        expect(
          failing.map((issue) => `${issue.code ?? ""} ${issue.message}`),
          `${name} (${check.kind}, ${block.catalog})`,
        ).toEqual([]);
      }
    });
  }
});
