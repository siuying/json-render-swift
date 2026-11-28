/**
 * The docs component reference (apps/docs/src/lib/catalog.ts, rendered by ComponentTable and
 * CatalogOverview) against the catalogs this package exports: every component of every catalog
 * has exactly one reference entry, the entry's rows, events, children and two-way bindings are
 * that catalog's, and every link to an entry lands on a heading followed by that entry's table.
 */
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";
import {
  type CatalogId,
  catalogIds,
  catalogOverview,
  referenceOf,
  type TableId,
  tableComponents,
  tableEntry,
  twoWayExpressions,
} from "../../../apps/docs/src/lib/catalog";
import { bindableProps, catalog, pdfCatalog, screenBindableProps, screenCatalog, styleModifierNames } from "../src/index";
import { tags } from "./docs-check";
import { repoDir } from "./helpers";

type Schema = { safeParse(value: unknown): { success: boolean } };
type Definition = { props: { shape: Record<string, Schema> }; events?: string[]; slots?: string[] };

const exported = { swiftui: catalog, "swiftui-screen": screenCatalog, pdf: pdfCatalog } as const;
const definitions = (id: CatalogId) => (exported[id].data as { components: Record<string, Definition> }).components;

/** Whether a catalog's spec grammar declares `repeat` (where `$bindItem` has an item to bind). */
function declaresRepeat(id: CatalogId): boolean {
  const spec = exported[id].schema.definition.spec as { inner?: { elements?: { inner?: { inner?: Record<string, unknown> } } } };
  return "repeat" in (spec.inner?.elements?.inner?.inner ?? {});
}

const bindable: Record<CatalogId, Partial<Record<string, string[]>>> = {
  swiftui: bindableProps,
  "swiftui-screen": screenBindableProps,
  pdf: {},
};

const docsDir = join(repoDir, "apps", "docs", "src", "content", "docs");
function mdxFiles(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return mdxFiles(path);
    return name.endsWith(".mdx") ? [path] : [];
  });
}
const pages = new Map(mdxFiles(docsDir).map((path) => [relative(docsDir, path), readFileSync(path, "utf8")]));

/** The MDX page of a docs URL (`/json-render-swift/catalog/` → `catalog.mdx`). */
function pageOf(href: string): string {
  const path = href.replace(/^\/json-render-swift\//, "").replace(/#.*$/, "").replace(/\/$/, "");
  return pages.has(`${path}.mdx`) ? `${path}.mdx` : `${path}/index.mdx`;
}

/** The `<ComponentTable>` under the heading with this anchor on a page (up to the next heading). */
function tableUnderHeading(page: string, anchor: string): { name?: unknown; catalog?: unknown } | undefined {
  const text = pages.get(page) ?? "";
  const lines = text.split("\n");
  const start = lines.findIndex((line) => /^#{2,4} /.test(line) && line.replace(/^#+ /, "").trim().toLowerCase() === anchor);
  if (start < 0) return undefined;
  const end = lines.findIndex((line, i) => i > start && /^#{1,4} /.test(line));
  const section = lines.slice(start + 1, end < 0 ? undefined : end).join("\n");
  return tags(section, "ComponentTable")[0]?.attributes;
}

describe("docs component reference", () => {
  for (const id of catalogIds) {
    for (const [name, def] of Object.entries(definitions(id))) {
      it(`${id} ${name}: its reference entry shows this catalog's definition`, () => {
        const { table } = referenceOf(id, name);
        const entry = tableEntry(table, name);
        expect(entry, `${id} ${name} has no ${table} entry`).toBeDefined();
        const shown = entry!.catalogs.find((c) => c.catalog === id);
        expect(shown, `the ${table} entry of ${name} doesn't list the ${id} catalog`).toBeDefined();

        const props = Object.keys(def.props.shape).filter((p) => id !== "swiftui-screen" || !(styleModifierNames as readonly string[]).includes(p));
        expect(entry!.component.props.map((p) => p.name)).toEqual(props);
        for (const row of entry!.component.props) {
          const schema = def.props.shape[row.name]!;
          // Required: neither omitted nor null is accepted.
          expect(row.required, `${name}.${row.name} required`).toBe(!schema.safeParse(undefined).success && !schema.safeParse(null).success);
        }
        expect(shown!.events).toEqual(def.events ?? []);
        expect(entry!.component.acceptsChildren).toBe((def.slots?.length ?? 0) > 0);

        for (const prop of props) {
          const expressions = twoWayExpressions(entry!, prop);
          if (bindable[id][name]?.includes(prop)) {
            expect(expressions).toContain("$bindState");
            if (declaresRepeat(id)) expect(expressions, `${id} ${name}.${prop}`).toContain("$bindItem");
          } else if (!entry!.catalogs.some((c) => bindable[c.catalog][name]?.includes(prop))) {
            expect(expressions, `${name}.${prop} is not bindable`).toEqual([]);
          }
        }
        // $bindItem only where a catalog sharing the entry has repeat and binds the prop.
        if (Object.values(entry!.catalogs).every((c) => !declaresRepeat(c.catalog) || !bindable[c.catalog][name]?.length)) {
          expect(props.flatMap((p) => twoWayExpressions(entry!, p))).not.toContain("$bindItem");
        }
      });

      it(`${id} ${name}: the link to its entry lands on that entry`, () => {
        const { table, href } = referenceOf(id, name);
        const attributes = tableUnderHeading(pageOf(href), href.split("#")[1]!);
        expect(attributes, `${href}: no heading followed by a ComponentTable`).toBeDefined();
        expect(attributes!.name).toBe(name);
        expect((attributes!.catalog as TableId | undefined) ?? "swiftui").toBe(table);
      });
    }

    it(`${id}: the overview lists every component once, linking to its entry`, () => {
      const entries = catalogOverview(id).flatMap((group) => group.entries);
      expect(entries.map((e) => e.name).sort()).toEqual(Object.keys(definitions(id)).sort());
      for (const entry of entries) expect(entry.href).toBe(referenceOf(id, entry.name).href);
    });
  }

  it("the summary tables together list each catalog's components that have their own entries", () => {
    for (const table of ["swiftui", "swiftui-screen", "pdf", "pdf-forms"] as const) {
      for (const c of tableComponents(table)) expect(referenceOf(c.catalog, c.name).table).toBe(table);
    }
    expect(tableComponents("swiftui-screen").map((c) => c.name)).not.toContain("TextField");
    expect(tableComponents("pdf").map((c) => c.name)).not.toContain("BarChart");
  });

  it("every ComponentTable in the docs names an entry of its reference", () => {
    for (const [page, text] of pages) {
      for (const tag of tags(text, "ComponentTable")) {
        const { name, catalog: table = "swiftui" } = tag.attributes;
        if (typeof name !== "string") continue;
        expect(tableEntry(table as TableId, name), `${page}:${tag.line} ${String(table)} ${name}`).toBeDefined();
      }
    }
  });
});
