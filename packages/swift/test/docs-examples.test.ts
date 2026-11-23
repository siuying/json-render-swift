/**
 * Every JSON example on the docs site must parse, be of a recognised kind and be valid for its
 * catalog: fenced ```json blocks, the example elements `<ComponentTable>` generates, the files
 * (and excerpts) `<RepoFile>` embeds, and JSON literals in ```swift blocks. The rules (kinds,
 * excerpts and navigation, JSONL patches, warnings, Swift literals, directives) are in
 * test/docs-check.ts; test/docs-check.test.ts pins them with synthetic examples.
 *
 * The catalog follows the page: `pdf/**` uses the PDF catalog, `screens/**` the screen catalog,
 * every other page the forms catalog. A `{/* spec-check: … *\/}` comment on the line before a
 * fence, or an entry in `annotations` below, sets options for one example.
 */
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";
import {
  components as formComponents,
  exampleElementCode,
  pdfComponents,
  pdfFormComponents,
  screenComponents,
} from "../../../apps/docs/src/lib/catalog";
import { repoFileView } from "../../../apps/docs/src/lib/repo-file";
import {
  type CatalogName,
  checkExample,
  checkRepoFile,
  type Directive,
  type Example,
  fences,
  noDirective,
  parseDirective,
  readRepoFile,
  swiftJsonLiterals,
  tags,
} from "./docs-check";
import { repoDir } from "./helpers";

const docsDir = join(repoDir, "apps", "docs", "src", "content", "docs");

/**
 * Options for fenced examples, kept here rather than as MDX comments: `contains` is a snippet of
 * the block (exactly one block of the page must contain it).
 */
const annotations: { file: string; contains: string; directive: string }[] = [
  { file: "demo/index.mdx", contains: '"instructions"', directive: "kind=data (an OpenAI request body)" },
  { file: "demo/index.mdx", contains: '"max_tokens"', directive: "kind=data (an Anthropic request body)" },
  { file: "guides/openai.mdx", contains: '"instructions"', directive: "kind=data (an OpenAI request body)" },
  { file: "pdf/fillable-quick-start.mdx", contains: '"contact.name"', directive: "kind=data (filled form values by field name)" },
  { file: "pdf/forms.mdx", contains: '"hasPets"', directive: "kind=props type=Checkbox" },
  { file: "specs.mdx", contains: '"/elements/profile/children/-"', directive: "base=fixtures/specs/registration.json" },
  { file: "screens/navigation.mdx", contains: '"action": "push"', directive: "context=fixtures/screens/drilldown.json" },
];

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
  if (file.startsWith("pdf/")) return "pdf";
  if (file.startsWith("screens/")) return "swiftui-screen";
  return "swiftui";
}

const pages = mdxFiles(docsDir).map((path) => ({ file: relative(docsDir, path), text: readFileSync(path, "utf8") }));

/** The directive of a fence: its MDX comment or its annotation (not both). */
function fenceDirective(file: string, code: string, comment: string | undefined): Directive {
  const annotated = annotations.filter((a) => a.file === file && code.includes(a.contains));
  if (annotated.length > 1) throw new Error(`several annotations match one block of ${file}`);
  if (annotated.length === 1 && comment !== undefined) throw new Error(`a block of ${file} has both an annotation and a spec-check comment`);
  const text = annotated[0]?.directive ?? comment;
  return text === undefined ? noDirective : parseDirective(text);
}

const fencedExamples: Example[] = pages.flatMap(({ file, text }) =>
  fences(text)
    .filter((fence) => fence.lang === "json")
    .map((fence) => {
      const directive = fenceDirective(file, fence.code, fence.directive);
      return { source: `${file}:${fence.line}`, code: fence.code, catalog: directive.catalog ?? pageCatalog(file), directive };
    }),
);

const swiftExamples: Example[] = pages.flatMap(({ file, text }) =>
  fences(text)
    .filter((fence) => fence.lang === "swift")
    .flatMap((fence) =>
      swiftJsonLiterals(fence.code).map((literal) => {
        const comment = fence.directive === undefined ? noDirective : parseDirective(fence.directive);
        return {
          source: `${file}:${fence.line + literal.line} (Swift)`,
          code: literal.code,
          catalog: comment.catalog ?? pageCatalog(file),
          directive: literal.directive,
        };
      }),
    ),
);

const tableComponents = {
  swiftui: formComponents,
  "swiftui-screen": screenComponents,
  pdf: pdfComponents,
  "pdf-forms": pdfFormComponents,
} as const;
const tableCatalog: Record<keyof typeof tableComponents, CatalogName> = {
  swiftui: "swiftui",
  "swiftui-screen": "swiftui-screen",
  pdf: "pdf",
  "pdf-forms": "pdf",
};

/**
 * The generated examples of the app-structure components name each other (a NavigationLink's
 * route is the one the NavigationDestination example declares), so they are checked in a context
 * assembled from the catalog's own examples: each one replaces its counterpart below, and any
 * other example is added next to them. A navigation name no example declares still fails.
 */
const navigationExampleKeys: Record<string, string> = {
  NavigationStack: "stack",
  NavigationDestination: "destination",
  TabView: "tabs",
  Tab: "tab",
};
const navigationExampleContext = "(the screen catalog's app-structure examples)";
function navigationContext(): string {
  const props = (name: string) => screenComponents.find((c) => c.name === name)?.example ?? {};
  return JSON.stringify({
    root: "app",
    elements: {
      app: { type: "VStack", props: {}, children: ["stack", "tabs"] },
      stack: { type: "NavigationStack", props: props("NavigationStack"), children: ["destination"] },
      destination: { type: "NavigationDestination", props: props("NavigationDestination"), children: [] },
      tabs: { type: "TabView", props: props("TabView"), children: ["tab"] },
      tab: { type: "Tab", props: props("Tab"), children: [] },
    },
  });
}
const readWithExamples = (path: string) => (path === navigationExampleContext ? navigationContext() : readRepoFile(path));

const componentTableExamples: Example[] = pages.flatMap(({ file, text }) =>
  tags(text, "ComponentTable").flatMap((tag): Example[] => {
    const { name, example } = tag.attributes;
    if (typeof name !== "string" || example === false) return [];
    const table = (tag.attributes.catalog ?? "swiftui") as keyof typeof tableComponents;
    const component = tableComponents[table].find((c) => c.name === name);
    if (!component) throw new Error(`${file}:${tag.line}: ComponentTable has no ${table} component ${name}`);
    const code = exampleElementCode(component);
    if (code === undefined) return [];
    const source = `${file}:${tag.line} (ComponentTable ${table} ${name})`;
    if (table !== "swiftui-screen") {
      return [{ source, code, catalog: tableCatalog[table], directive: { ...noDirective, kind: "element" } }];
    }
    const key = navigationExampleKeys[name] ?? "example";
    return [
      {
        source,
        code: `{ "elements": { ${JSON.stringify(key)}: ${code} } }`,
        catalog: tableCatalog[table],
        directive: { ...noDirective, kind: "elements", context: navigationExampleContext },
      },
    ];
  }),
);

const repoFiles = pages.flatMap(({ file, text }) =>
  tags(text, "RepoFile").map((tag) => {
    const { path, elements, stateOnly, lines } = tag.attributes;
    return {
      source: `${file}:${tag.line} (RepoFile ${String(path)})`,
      path: String(path),
      options: {
        elements: Array.isArray(elements) ? elements : undefined,
        stateOnly: stateOnly === true,
        lines: typeof lines === "number" ? lines : undefined,
      },
    };
  }),
);

describe("docs JSON examples", () => {
  it("finds the examples", () => {
    expect(fencedExamples.length).toBeGreaterThan(100);
    expect(componentTableExamples.length).toBeGreaterThan(60);
    expect(repoFiles.length).toBeGreaterThan(80);
    expect(swiftExamples.length).toBeGreaterThan(3);
  });

  it("every annotation matches exactly one block", () => {
    for (const annotation of annotations) {
      const page = pages.find((p) => p.file === annotation.file);
      const matches = page ? fences(page.text).filter((f) => f.lang === "json" && f.code.includes(annotation.contains)) : [];
      expect(matches.length, `${annotation.file}: ${annotation.contains}`).toBe(1);
    }
  });

  for (const example of [...fencedExamples, ...componentTableExamples, ...swiftExamples]) {
    it(`${example.source} (${example.catalog})`, () => {
      expect(checkExample(example, readWithExamples), example.source).toEqual([]);
    });
  }

  for (const embed of repoFiles) {
    it(embed.source, () => {
      const raw = readRepoFile(embed.path);
      const view = repoFileView(embed.path, raw, embed.options);
      expect(checkRepoFile(embed.source, embed.path, raw, view), embed.source).toEqual([]);
    });
  }
});
