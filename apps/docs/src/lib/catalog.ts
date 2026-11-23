/**
 * Reads the SwiftUI catalog straight from packages/swift/src at build time, so the
 * component, action and check tables can never drift from the catalog the LLM sees.
 */
import {
  actionDefinitions,
  bindableProps,
  builtInCheckTypes,
  checkTypeDescriptions,
  componentDefinitions,
} from "../../../../packages/swift/src/catalog";
import { pdfComponentDefinitions } from "../../../../packages/swift/src/pdf";
import { screenBindableProps, screenComponentDefinitions } from "../../../../packages/swift/src/screen-catalog";
import {
  alignmentTokens,
  colorTokens,
  cornerRadiusTokens,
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

export interface ComponentInfo {
  name: string;
  description: string;
  props: PropRow[];
  events: string[];
  acceptsChildren: boolean;
  /** Props the native runtime binds two-way with `$bindState` (SwiftUI catalogs only). */
  bindable: string[];
  example?: unknown;
}

function componentInfos(
  definitions: Record<string, unknown>,
  omit: ReadonlySet<string> = new Set(),
  bindable: Partial<Record<string, string[]>> = {},
): ComponentInfo[] {
  return Object.entries(definitions).map(([name, def]) => {
    const d = def as {
      props: unknown;
      description: string;
      events?: string[];
      slots?: string[];
      example?: unknown;
    };
    return {
      name,
      description: d.description,
      props: rows(d.props).filter((p) => !omit.has(p.name)),
      events: d.events ?? [],
      acceptsChildren: (d.slots?.length ?? 0) > 0,
      bindable: bindable[name] ?? [],
      example: d.example,
    };
  });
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

/** The SwiftUI forms catalog (packages/swift/src/catalog.ts). */
export const components = componentInfos(componentDefinitions, new Set(), bindableProps);

/**
 * The screen catalog's own components (packages/swift/src/screen-catalog.ts), without the style
 * modifier props every component shares and without the forms and chart components it reuses.
 */
export const screenComponents = componentInfos(
  screenComponentDefinitions as Record<string, unknown>,
  new Set(styleModifierNames),
  screenBindableProps,
).filter(
  (c) =>
    !["Form", "Section", "TextField", "SecureField", "Toggle", "Picker", "DatePicker", "Stepper", "Slider", "BarChart", "LineChart", "AreaChart", "PieChart"].includes(c.name),
);

/** Every component name in the screen catalog, in catalog order. */
export const screenComponentNames = Object.keys(screenComponentDefinitions);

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
};

/** The 14 PDF document components (packages/swift/src/pdf.ts). */
export const pdfComponents = componentInfos(pdfComponentDefinitions as Record<string, unknown>);

/** The PDF fillable form-field components (packages/swift/src/pdf-forms.ts). */
export const pdfFormComponents = componentInfos(pdfFormComponentDefinitions as Record<string, unknown>);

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

export type CatalogId = "swiftui" | "swiftui-screen" | "pdf";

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

const base = "/json-render-swift";
const chartNames = Object.keys(chartComponentDefinitions);
const formsOwn = Object.keys(componentDefinitions).filter((n) => !chartNames.includes(n));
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
    { label: "Display", names: ["Text", "Markdown", "Label", "Icon", "Image", "Badge", "ProgressView", "LabeledContent"] },
    { label: "Actions", names: ["Button"] },
    { label: "Forms (shared with the forms catalog)", names: ["Form", "Section", "TextField", "SecureField", "Toggle", "Picker", "DatePicker", "Stepper", "Slider"] },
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

function definitionsOf(catalog: CatalogId): Record<string, unknown> {
  switch (catalog) {
    case "swiftui":
      return componentDefinitions;
    case "swiftui-screen":
      return screenComponentDefinitions as Record<string, unknown>;
    case "pdf":
      return { ...pdfComponentDefinitions, ...pdfFormComponentDefinitions, ...chartComponentDefinitions };
  }
}

/** Where a component's reference entry lives. */
function hrefOf(catalog: CatalogId, name: string): string {
  const anchor = name.toLowerCase();
  if (chartNames.includes(name)) return `${base}/catalog/#${anchor}`;
  if (catalog === "swiftui") return `${base}/catalog/#${anchor}`;
  if (catalog === "swiftui-screen") {
    // The screen catalog reuses the forms inputs, Form and Section unchanged.
    const sharedWithForms = formsOwn.includes(name) && !screenComponents.some((c) => c.name === name);
    return sharedWithForms ? `${base}/catalog/#${anchor}` : `${base}/screens/components/#${anchor}`;
  }
  if (name in pdfFormComponentDefinitions) return `${base}/pdf/forms/#${anchor}`;
  return `${base}/pdf/catalog/#${anchor}`;
}

/** Every component of a catalog, in groups. Throws when the groups and the catalog disagree. */
export function catalogOverview(catalog: CatalogId): OverviewGroup[] {
  const definitions = definitionsOf(catalog);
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
      const d = definitions[name] as { description: string; events?: string[]; slots?: string[] };
      return {
        name,
        summary: firstSentence(d.description),
        href: hrefOf(catalog, name),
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
