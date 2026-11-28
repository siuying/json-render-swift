/**
 * Public docs describe what the package does, not how it compares with other libraries or
 * renderers. This check fails on comparison terms in:
 *
 * - the docs site content (`apps/docs/src/content`, `.md` and `.mdx`);
 * - every README.md in the repo;
 * - Swift doc comments (`///` lines and `/** … *\/` blocks) in `swift/JSONRender/Sources`.
 *
 * Internal notes are out of scope: `docs/research*.md`, `docs/reviews/` and the contracts
 * `docs/ARCHITECTURE.md`, `docs/PDF.md`, `docs/PDF-FORMS.md`.
 *
 * `@json-render/core` is the engine the package builds on and is not a comparison. Repo names
 * that contain a term (`fixtures/parity/…`, `ParityTests`) are ignored. Any other legitimate
 * mention (naming where a definition comes from) goes in `ALLOWED` with its reason; an entry
 * that no longer matches anything fails too, so the list stays exact.
 */
import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";
import { repoDir } from "./helpers";

const TERMS: { name: string; pattern: RegExp }[] = [
  { name: "react-pdf", pattern: /react-pdf/i },
  // Case-sensitive: lowercase "react" is the verb.
  { name: "React", pattern: /\bReact\b/ },
  { name: "React Native", pattern: /react[ -]native|\bRN\b/i },
  { name: "shadcn", pattern: /shadcn/i },
  // The layout engine, not the activity: named with what it is ("Yoga layout") or in a
  // comparison ("like Yoga"), so sample data such as a yoga studio passes.
  {
    name: "yoga",
    pattern:
      /\byoga(?:'s)?\s+(?:layout|engine|flexbox|algorithm|nodes?|library)\b|\b(?:like|unlike|than|as in|same as|matches|matching|mirrors?|mirroring|uses?|using|via|port of|ported from)\s+(?:the\s+)?yoga\b/i,
  },
  { name: "textkit", pattern: /\btextkit\b/i },
  // Case-sensitive: the JavaScript library, not Apple's PDFKit.
  { name: "pdfkit", pattern: /\bpdfkit\b/ },
  { name: "Flutter", pattern: /\bflutter\b/i },
  { name: "Jetpack Compose", pattern: /jetpack compose/i },
  { name: "parity", pattern: /\bparity\b/i },
  { name: "upstream", pattern: /\bupstream\b/i },
  {
    name: "comparison with another renderer",
    pattern:
      /\b(?:same as|like|unlike|matches|matching|mirrors?|mirroring|port of|ported from|compared (?:with|to))\s+(?:the\s+)?(?:web|html|dom|upstream|reference|other)\s+(?:renderers?|implementations?|librar(?:y|ies)|versions?)\b/i,
  },
  { name: "web renderer", pattern: /\b(?:web|html|dom) renderers?\b/i },
];

/** Repo names that contain a term; removed before matching. */
const NAMES = [/fixtures\/parity\b[\w./-]*/g, /\bgen-parity-fixtures\b/g, /\b\w*Parity\w*\b/g];

/** Legitimate mentions: `file` (repo-relative) and a substring of the offending line. */
const ALLOWED: { file: string; text: string; reason: string }[] = [
  {
    file: "swift/JSONRender/README.md",
    text: "`@json-render/react-pdf`'s standard catalog",
    reason: "names the package the PDF catalog's component definitions come from",
  },
  {
    file: "swift/JSONRender/README.md",
    text: "`node scripts/gen-helvetica-metrics.cjs <pdfkit>`",
    reason: "names the package whose Adobe AFM files the metrics script reads",
  },
];

interface Line {
  file: string;
  line: number;
  text: string;
}

const SKIP_DIRS = new Set([
  "node_modules",
  ".git",
  "dist",
  ".build",
  ".astro",
  ".swiftpm",
  "DerivedData",
]);

function walk(dir: string, accept: (name: string) => boolean): string[] {
  const files: string[] = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (!SKIP_DIRS.has(entry.name)) files.push(...walk(join(dir, entry.name), accept));
    } else if (accept(entry.name)) {
      files.push(join(dir, entry.name));
    }
  }
  return files;
}

function lines(path: string): Line[] {
  const file = relative(repoDir, path);
  return readFileSync(path, "utf8")
    .split("\n")
    .map((text, i) => ({ file, line: i + 1, text }));
}

/** The `///` lines and `/** … *\/` blocks of a Swift file. */
function docComments(path: string): Line[] {
  const result: Line[] = [];
  let inBlock = false;
  for (const line of lines(path)) {
    const trimmed = line.text.trim();
    if (inBlock) {
      result.push(line);
      if (trimmed.includes("*/")) inBlock = false;
    } else if (trimmed.startsWith("/**")) {
      result.push(line);
      inBlock = !trimmed.includes("*/", 3);
    } else if (trimmed.startsWith("///")) {
      result.push(line);
    }
  }
  return result;
}

/** Every line in scope. */
function wordingScope(): Line[] {
  const content = walk(join(repoDir, "apps", "docs", "src", "content"), (name) =>
    /\.mdx?$/.test(name),
  );
  const readmes = walk(repoDir, (name) => name === "README.md");
  const swift = walk(join(repoDir, "swift", "JSONRender", "Sources"), (name) =>
    name.endsWith(".swift"),
  );
  return [...content, ...readmes].flatMap(lines).concat(swift.flatMap(docComments));
}

interface Finding extends Line {
  term: string;
}

/** Comparison terms in `scope`, minus the allowed mentions. */
function findComparisons(
  scope: Line[],
  allowed = ALLOWED,
): { findings: Finding[]; unusedAllowed: typeof ALLOWED } {
  const used = new Set<number>();
  const findings: Finding[] = [];
  for (const line of scope) {
    const text = NAMES.reduce((t, name) => t.replace(name, ""), line.text);
    for (const { name, pattern } of TERMS) {
      if (!pattern.test(text)) continue;
      const allow = allowed.findIndex((a) => a.file === line.file && line.text.includes(a.text));
      if (allow >= 0) {
        used.add(allow);
        continue;
      }
      findings.push({ ...line, term: name });
    }
  }
  return { findings, unusedAllowed: allowed.filter((_, i) => !used.has(i)) };
}

describe("public docs describe features, not comparisons", () => {
  const scope = wordingScope();
  const { findings, unusedAllowed } = findComparisons(scope);

  it("covers the site content, the READMEs and the Swift doc comments", () => {
    const files = new Set(scope.map((line) => line.file));
    expect([...files].some((f) => f.startsWith("apps/docs/src/content/"))).toBe(true);
    expect(files.has("README.md")).toBe(true);
    expect(files.has("swift/JSONRender/README.md")).toBe(true);
    expect(files.has("swift/JSONRender/Sources/JSONRenderPDF/Render/PDFRenderer.swift")).toBe(true);
  });

  it("has no comparison terms outside the allow-list", () => {
    expect(
      findings.map((f) => `${f.file}:${f.line}: "${f.term}": ${f.text.trim()}`),
    ).toEqual([]);
  });

  it("uses every allow-list entry", () => {
    expect(unusedAllowed).toEqual([]);
  });

  it("catches an injected comparison", () => {
    const injected = [
      { file: "apps/docs/src/content/docs/x.mdx", line: 1, text: "Layout matches react-pdf." },
      { file: "swift/JSONRender/Sources/X.swift", line: 2, text: "/// Like yoga, rows wrap." },
      { file: "README.md", line: 3, text: "Same as the web renderer." },
      { file: "README.md", line: 4, text: "Checked by `fixtures/parity/a.json`." },
    ];
    expect(findComparisons(injected).findings.map((f) => f.term)).toEqual([
      "react-pdf",
      "yoga",
      "comparison with another renderer",
      "web renderer",
    ]);
  });

  it("lets sample content through and still catches a renderer reference", () => {
    const sample = [
      { file: "apps/docs/src/content/docs/x.mdx", line: 1, text: '"title": "Sunrise Yoga Studio", "subtitle": "Book a yoga class"' },
      { file: "apps/docs/src/content/docs/x.mdx", line: 2, text: "{ \"name\": \"Yoga\", \"sessions\": 3 }" },
    ];
    expect(findComparisons(sample).findings).toEqual([]);
    const references = [
      { file: "apps/docs/src/content/docs/x.mdx", line: 1, text: "Wrapping matches react-pdf." },
      { file: "apps/docs/src/content/docs/x.mdx", line: 2, text: "Rows are measured by the Yoga layout engine." },
      { file: "apps/docs/src/content/docs/x.mdx", line: 3, text: "Flex works as in Yoga." },
    ];
    expect(findComparisons(references).findings.map((f) => f.term)).toEqual(["react-pdf", "yoga", "yoga"]);
  });
});
