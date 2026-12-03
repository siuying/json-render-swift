/**
 * Reads the catalogs straight from packages/swift/src at build time, so the component,
 * action and check tables can never drift from the catalogs the LLM sees.
 */
import {
  actionDefinitions,
  bindableProps,
  builtInCheckTypes,
  checkTypeDescriptions,
} from "../../../../packages/swift/src/catalog";
import { catalog as formsCatalog, pdfCatalog, screenCatalog } from "../../../../packages/swift/src/index";
import { screenBindableProps } from "../../../../packages/swift/src/screen-catalog";
import {
  alignmentTokens,
  borderWidthTokens,
  colorTokens,
  cornerRadiusTokens,
  shadowTokens,
  spacingTokens,
  styleModifierDescriptions,
  styleModifierNames,
  styleModifierProps,
} from "../../../../packages/swift/src/screen-style";
import { pdfFormComponentDefinitions } from "../../../../packages/swift/src/pdf-forms";
import {
  navigationComponentDefinitions,
  screenActionDefinitions,
} from "../../../../packages/swift/src/screen-navigation";
import { chartComponentDefinitions } from "../../../../packages/swift/src/charts";

type ZodLike = { _zod: { def: Record<string, unknown> & { type: string } } };

export interface PropRow {
  name: string;
  type: string;
  required: boolean;
  /** Accepts `null` (the PDF catalog props are nullable rather than optional). */
  nullable: boolean;
  values?: string[];
}

function unwrap(schema: ZodLike): ZodLike {
  let current = schema;
  while (["optional", "nullable"].includes(current._zod.def.type)) {
    current = current._zod.def.innerType as ZodLike;
  }
  return current;
}

/** A compact TypeScript-like rendering of a Zod schema. */
export function formatType(schema: ZodLike): string {
  const s = unwrap(schema);
  const def = s._zod.def;
  switch (def.type) {
    case "enum":
      return Object.values(def.entries as Record<string, string>)
        .map((v) => JSON.stringify(v))
        .join(" | ");
    case "literal":
      return (def.values as unknown[]).map((v) => JSON.stringify(v)).join(" | ");
    case "union":
      return (def.options as ZodLike[]).map(formatType).join(" | ");
    case "array": {
      const inner = formatType(def.element as ZodLike);
      return inner.includes("|") ? `(${inner})[]` : `${inner}[]`;
    }
    case "object": {
      const shape = (s as unknown as { shape: Record<string, ZodLike> }).shape;
      const fields = Object.entries(shape).map(
        ([k, v]) => `${k}${isOptional(v) ? "?" : ""}: ${formatType(v)}`,
      );
      return fields.length ? `{ ${fields.join("; ")} }` : "{}";
    }
    case "unknown":
    case "any":
      return "any";
    default:
      return def.type;
  }
}

/** Whether the schema (through optional/nullable wrappers) accepts null. */
export function isNullable(schema: ZodLike): boolean {
  return (schema as unknown as { safeParse(v: unknown): { success: boolean } }).safeParse(null)
    .success;
}

export function isOptional(schema: ZodLike): boolean {
  return (schema as unknown as { safeParse(v: unknown): { success: boolean } }).safeParse(
    undefined,
  ).success;
}

function rows(schema: unknown): PropRow[] {
  const shape = (schema as { shape?: Record<string, ZodLike> } | undefined)?.shape ?? {};
  return Object.entries(shape).map(([name, value]) => {
    const inner = unwrap(value);
    const values =
      inner._zod.def.type === "enum"
        ? Object.values(inner._zod.def.entries as Record<string, string>)
        : undefined;
    let type = formatType(value);
    if (name === "checks") type = "Check[]";
    if (name === "enabled") type = "VisibilityCondition";
    // The validator treats an omitted nullable prop as null, so nullable props are optional.
    const nullable = isNullable(value);
    return { name, type, required: !isOptional(value) && !nullable, nullable, values };
  });
}

// -----------------------------------------------------------------------------
// Components: read from each catalog as packages/swift exports it (`catalog`,
// `screenCatalog`, `pdfCatalog`), so every table shows that catalog's effective
// definitions. A component the screen or PDF catalog shares with the forms catalog is
// documented once, in the forms reference, and the build fails unless its table there is
// exactly what that catalog's own definition would show.
// -----------------------------------------------------------------------------

export type CatalogId = "swiftui" | "swiftui-screen" | "pdf";

/** A set of reference entries: one per catalog, and the PDF form fields on their own page. */
export type TableId = "swiftui" | "swiftui-screen" | "pdf" | "pdf-forms";

export const catalogIds: CatalogId[] = ["swiftui", "swiftui-screen", "pdf"];

export const catalogLabels: Record<CatalogId, string> = { swiftui: "forms", "swiftui-screen": "screen", pdf: "PDF" };

/** The catalog whose components a table shows. */
export const tableCatalog: Record<TableId, CatalogId> = {
  swiftui: "swiftui",
  "swiftui-screen": "swiftui-screen",
  pdf: "pdf",
  "pdf-forms": "pdf",
};

interface Definition {
  props: unknown;
  description: string;
  events?: string[];
  slots?: string[];
  example?: unknown;
}

/** Each catalog's component definitions, as the catalog holds them. */
const effectiveDefinitions: Record<CatalogId, Record<string, Definition>> = {
  swiftui: formsCatalog.data.components as Record<string, Definition>,
  "swiftui-screen": screenCatalog.data.components as Record<string, Definition>,
  pdf: pdfCatalog.data.components as Record<string, Definition>,
};

/**
 * The expressions that bind a bindable prop two-way, by catalog: `{ "$bindState": "/path" }`,
 * and in the screen catalog also `{ "$bindItem": "field" }`, which binds a field of the item a
 * `repeat` renders the element for (only the screen catalog has `repeat`; outside a repeat item
 * `$bindItem` binds nothing). PDF documents are static.
 */
const bindingExpressions: Record<CatalogId, string[]> = {
  swiftui: ["$bindState"],
  "swiftui-screen": ["$bindState", "$bindItem"],
  pdf: [],
};

const bindableByCatalog: Record<CatalogId, Partial<Record<string, string[]>>> = {
  swiftui: bindableProps,
  "swiftui-screen": screenBindableProps,
  pdf: {},
};

export interface ComponentInfo {
  name: string;
  catalog: CatalogId;
  description: string;
  /** Props, without the screen style modifiers (documented once, on the styling page). */
  props: PropRow[];
  events: string[];
  acceptsChildren: boolean;
  /** Two-way bindable props, each with the expressions that bind it in this catalog. */
  twoWay: Record<string, string[]>;
  example?: unknown;
}

function componentInfo(catalog: CatalogId, name: string): ComponentInfo {
  const d = effectiveDefinitions[catalog][name];
  if (!d) throw new Error(`The ${catalog} catalog has no component ${name}`);
  let props = rows(d.props);
  if (catalog === "swiftui-screen") {
    const missing = styleModifierNames.filter((m) => !props.some((p) => p.name === m));
    if (missing.length > 0) throw new Error(`Screen component ${name} lacks the style modifiers ${missing.join(", ")}`);
    props = props.filter((p) => !(styleModifierNames as readonly string[]).includes(p.name));
  }
  const bindable = bindableByCatalog[catalog][name] ?? [];
  const unknown = bindable.filter((prop) => !props.some((p) => p.name === prop));
  if (unknown.length > 0) throw new Error(`${catalog} ${name}: bindable ${unknown.join(", ")} not among its props`);
  return {
    name,
    catalog,
    description: d.description,
    props,
    events: d.events ?? [],
    acceptsChildren: (d.slots?.length ?? 0) > 0,
    twoWay: Object.fromEntries(bindable.map((prop) => [prop, bindingExpressions[catalog]])),
    example: d.example,
  };
}

/** Every component of each catalog, in catalog order. */
export const catalogComponents: Record<CatalogId, ComponentInfo[]> = {
  swiftui: Object.keys(effectiveDefinitions.swiftui).map((name) => componentInfo("swiftui", name)),
  "swiftui-screen": Object.keys(effectiveDefinitions["swiftui-screen"]).map((name) => componentInfo("swiftui-screen", name)),
  pdf: Object.keys(effectiveDefinitions.pdf).map((name) => componentInfo("pdf", name)),
};

const chartNames = Object.keys(chartComponentDefinitions);

/**
 * Components the screen and PDF catalogs share with the forms catalog. Their reference entry is
 * the forms one (catalog.mdx), which lists every catalog that shares it.
 */
export const sharedWithForms: Record<Exclude<CatalogId, "swiftui">, readonly string[]> = {
  "swiftui-screen": ["Form", "Section", "TextField", "SecureField", "Toggle", "DatePicker", "Stepper", "Slider", ...chartNames],
  pdf: chartNames,
};

/** The site base path; links built here carry it, as links in MDX do. */
export const docsBase = "/json-render-swift";
const base = docsBase;
const tablePages: Record<TableId, string> = {
  swiftui: `${base}/catalog/`,
  "swiftui-screen": `${base}/screens/components/`,
  pdf: `${base}/pdf/catalog/`,
  "pdf-forms": `${base}/pdf/forms/`,
};

/** Where a catalog documents a component: the table holding its reference entry, and the link to it. */
export function referenceOf(catalog: CatalogId, name: string): { table: TableId; href: string } {
  let table: TableId;
  if (catalog !== "swiftui" && sharedWithForms[catalog].includes(name)) table = "swiftui";
  else if (catalog === "pdf" && name in pdfFormComponentDefinitions) table = "pdf-forms";
  else table = catalog;
  return { table, href: `${tablePages[table]}#${name.toLowerCase()}` };
}

/** What a reference table shows of a component, apart from its events and binding expressions (shown per catalog). */
function tableContent(c: ComponentInfo): string {
  return JSON.stringify({
    props: c.props.map(({ name, type, required, values }) => ({ name, type, required, values })),
    twoWay: Object.keys(c.twoWay).sort(),
    acceptsChildren: c.acceptsChildren,
    example: c.example,
  });
}

export interface TableEntry {
  /** The component as the table's catalog defines it. */
  component: ComponentInfo;
  /** Every catalog this entry documents the component for (the table's first), each as it defines it. */
  catalogs: ComponentInfo[];
}

/**
 * The reference entry of `name` in `table`, or undefined when that table doesn't document it.
 * Throws when a catalog that shares the entry defines the component differently.
 */
export function tableEntry(table: TableId, name: string): TableEntry | undefined {
  const own = tableCatalog[table];
  const component = catalogComponents[own].find((c) => c.name === name);
  if (!component || referenceOf(own, name).table !== table) return undefined;
  const sharing = catalogIds
    .filter((catalog) => catalog !== own && referenceOf(catalog, name).table === table)
    .map((catalog) => componentInfo(catalog, name));
  for (const other of sharing) {
    if (tableContent(other) !== tableContent(component)) {
      throw new Error(
        `${name}: the ${other.catalog} catalog shares the ${table} reference entry but defines it differently; give it its own entry or make the definitions agree.\n${other.catalog}: ${tableContent(other)}\n${own}: ${tableContent(component)}`,
      );
    }
  }
  return { component, catalogs: [component, ...sharing] };
}

/** The expressions that bind `prop` two-way in any catalog of an entry, `$bindState` first. */
export function twoWayExpressions(entry: TableEntry, prop: string): string[] {
  return [...new Set(entry.catalogs.flatMap((c) => c.twoWay[prop] ?? []))];
}

/** An entry's events, grouped by the catalogs that emit the same ones (one group when all agree). */
export function eventsByCatalog(entry: TableEntry): { catalogs: CatalogId[]; events: string[] }[] {
  const groups: { catalogs: CatalogId[]; events: string[] }[] = [];
  for (const c of entry.catalogs) {
    const group = groups.find((g) => g.events.join() === c.events.join());
    if (group) group.catalogs.push(c.catalog);
    else groups.push({ catalogs: [c.catalog], events: c.events });
  }
  return groups;
}

/** The components a table documents, in catalog order. */
export function tableComponents(table: TableId): ComponentInfo[] {
  return catalogComponents[tableCatalog[table]].filter((c) => referenceOf(tableCatalog[table], c.name).table === table);
}

// Every component of every catalog has a reference entry whose content matches its definition:
// importing this module (the docs build) fails otherwise.
for (const catalog of catalogIds) {
  for (const { name } of catalogComponents[catalog]) {
    if (!tableEntry(referenceOf(catalog, name).table, name)) throw new Error(`No reference entry for ${catalog} ${name}`);
  }
}

/** Compact JSON on one line, with a space after each colon and comma. */
function inline(value: unknown): string {
  return JSON.stringify(value)
    .replace(/":/g, '": ')
    .replace(/,(?=["{\[\d-tfn])/g, ", ")
    .replace(/^\{/, "{ ")
    .replace(/\}$/, " }");
}

/**
 * The example element a component's reference entry shows (ComponentTable), built from the
 * catalog definition's `example` props; packages/swift/test/docs-examples.test.ts checks it.
 */
export function exampleElementCode(component: Pick<ComponentInfo, "name" | "example">): string | undefined {
  if (component.example === undefined) return undefined;
  return `{ "type": ${JSON.stringify(component.name)}, "props": ${inline(component.example)}, "children": [] }`;
}

/** The screen style modifiers with their types and descriptions. */
export const styleModifiers = rows({ shape: styleModifierProps }).map((row) => ({
  ...row,
  description: styleModifierDescriptions[row.name as keyof typeof styleModifierDescriptions],
}));

export const styleTokens = {
  spacing: [...spacingTokens],
  cornerRadius: [...cornerRadiusTokens],
  color: [...colorTokens],
  alignment: [...alignmentTokens],
  borderWidth: [...borderWidthTokens],
  shadow: [...shadowTokens],
};

export interface ActionInfo {
  name: string;
  description: string;
  params: PropRow[];
}

export const actions: ActionInfo[] = Object.entries(actionDefinitions).map(([name, def]) => ({
  name,
  description: def.description,
  params: rows(def.params),
}));

/** The actions only the screen catalog has (navigation), and its scoped `submit`. */
export const screenActions: ActionInfo[] = Object.entries(screenActionDefinitions)
  .filter(([name]) => !(name in actionDefinitions) || name === "submit")
  .map(([name, def]) => ({
    name,
    description: def.description,
    params: rows(def.params),
  }));

export const checkTypes = builtInCheckTypes.map((type) => ({
  type,
  description: checkTypeDescriptions[type],
}));

// -----------------------------------------------------------------------------
// Catalog overview: every component of every catalog, grouped, with a link to its
// reference entry. A component missing from the groups (or a group naming a component
// the catalog doesn't have) fails the docs build, so the overview can't drift.
// -----------------------------------------------------------------------------

export interface OverviewEntry {
  name: string;
  summary: string;
  href: string;
  events: string[];
  acceptsChildren: boolean;
}

export interface OverviewGroup {
  label: string;
  entries: OverviewEntry[];
}

/** The first sentence of a catalog description. */
export function firstSentence(text: string): string {
  const match = /^(.+?[.!?])(\s|$)/s.exec(text.trim());
  return (match?.[1] ?? text).trim();
}

const navigationNames = Object.keys(navigationComponentDefinitions);

const groupSpec: Record<CatalogId, { label: string; names: string[] }[]> = {
  swiftui: [
    { label: "Structure and layout", names: ["Form", "Section", "VStack", "HStack", "Divider"] },
    { label: "Display", names: ["Text", "LabeledContent"] },
    { label: "Inputs", names: ["TextField", "SecureField", "Toggle", "Picker", "DatePicker", "Stepper", "Slider"] },
    { label: "Actions", names: ["Button"] },
    { label: "Charts", names: chartNames },
  ],
  "swiftui-screen": [
    { label: "App structure and navigation", names: navigationNames },
    { label: "Layout", names: ["ScrollView", "VStack", "HStack", "ZStack", "Grid", "GridRow", "Spacer", "Card", "DisclosureGroup", "Divider"] },
    { label: "Collections", names: ["List", "LazyVStack", "LazyHStack", "LazyVGrid"] },
    { label: "Display", names: ["Text", "Markdown", "Link", "Label", "Icon", "Image", "Badge", "ProgressView", "WebView", "Map", "LabeledContent"] },
    { label: "Actions", names: ["Button", "ShareLink", "ContextMenu", "SwipeActions"] },
    { label: "Pickers and segmented controls", names: ["Picker"] },
    { label: "Forms (shared with the forms catalog)", names: ["Form", "Section", "TextField", "SecureField", "Toggle", "DatePicker", "Stepper", "Slider"] },
    { label: "Charts (shared with the forms catalog)", names: chartNames },
  ],
  pdf: [
    { label: "Document structure", names: ["Document", "Page"] },
    { label: "Layout", names: ["View", "Row", "Column", "Divider", "Spacer"] },
    { label: "Content", names: ["Heading", "Text", "Image", "Link", "Table", "List", "PageNumber"] },
    { label: "Fillable form fields", names: Object.keys(pdfFormComponentDefinitions) },
    { label: "Charts", names: chartNames },
  ],
};

/** Every component of a catalog, in groups. Throws when the groups and the catalog disagree. */
export function catalogOverview(catalog: CatalogId): OverviewGroup[] {
  const definitions = effectiveDefinitions[catalog];
  const grouped = groupSpec[catalog].flatMap((g) => g.names);
  const unknown = grouped.filter((n) => !(n in definitions));
  const missing = Object.keys(definitions).filter((n) => !grouped.includes(n));
  const repeated = grouped.filter((n, i) => grouped.indexOf(n) !== i);
  if (unknown.length || missing.length || repeated.length) {
    throw new Error(
      `catalogOverview(${catalog}): ungrouped ${missing.join(", ") || "none"}; unknown ${unknown.join(", ") || "none"}; repeated ${repeated.join(", ") || "none"}`,
    );
  }
  return groupSpec[catalog].map((group) => ({
    label: group.label,
    entries: group.names.map((name) => {
      const d = definitions[name]!;
      return {
        name,
        summary: firstSentence(d.description),
        href: referenceOf(catalog, name).href,
        events: d.events ?? [],
        acceptsChildren: (d.slots?.length ?? 0) > 0,
      };
    }),
  }));
}

/** Every action a SwiftUI catalog has, with where it is documented. */
export function actionOverview(): { name: string; summary: string; href: string; catalogs: string }[] {
  const all = { ...actionDefinitions, ...screenActionDefinitions } as Record<string, { description: string }>;
  return Object.entries(all).map(([name, def]) => {
    const navigation = !(name in actionDefinitions);
    return {
      name,
      summary: firstSentence(def.description),
      href: navigation ? `${base}/actions/#navigation-actions` : `${base}/actions/#${name.toLowerCase()}`,
      catalogs: navigation ? "screen" : "forms, screen",
    };
  });
}
