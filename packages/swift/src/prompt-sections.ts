import { buildEditInstructions } from "@json-render/core";
import type { PromptContext } from "@json-render/core";
import type { z } from "zod";
import { formatProps } from "./prompt-format";

// =============================================================================
// Prompt sections shared by the SwiftUI forms (src/schema.ts) and screen
// (src/screen-schema.ts) prompt templates. Each returns the section's lines,
// ending with a blank line.
// =============================================================================

export interface ComponentDef {
  props?: z.ZodType;
  description?: string;
  slots?: string[];
  events?: string[];
}

export interface ActionDef {
  description?: string;
}

export interface CatalogData {
  components?: Record<string, ComponentDef>;
  actions?: Record<string, ActionDef>;
  checkTypes?: Record<string, string>;
}

/** Prop type names shown instead of the formatted Zod type. */
const typeNames = { checks: "Check[]", enabled: "Condition" };

/** True for the inline / chat prompt modes (prose plus a ```spec fence). */
export function isInlineMode(context: PromptContext): boolean {
  return context.options.mode === "inline" || context.options.mode === "chat";
}

/** OUTPUT FORMAT and the JSONL example. `order` explains the patch order. */
export function outputFormatLines(
  context: PromptContext,
  noSpecReply: string,
  order: string,
  exampleJsonl: string,
): string[] {
  const inline = isInlineMode(context);
  const lines = ["OUTPUT FORMAT (JSONL, RFC 6902 JSON Patch):"];
  if (inline) {
    lines.push(
      `Reply with 1-3 sentences, then output the patch lines inside a \`\`\`spec code fence. ${noSpecReply}`,
    );
  } else {
    lines.push(
      "Output ONLY JSONL: one JSON Patch object per line. No prose, no markdown, no code fences.",
    );
  }
  lines.push(order);
  lines.push("");
  lines.push("Example:");
  if (inline) lines.push("```spec");
  lines.push(exampleJsonl);
  if (inline) lines.push("```");
  lines.push("");
  return lines;
}

/** ELEMENTS: the element shape. `repeat` adds the screens' `repeat` field. */
export function elementLines(options: { repeat?: boolean } = {}): string[] {
  const fields = options.repeat
    ? 'plus optional "visible", "on" and "repeat". "visible", "on" and "repeat" are siblings'
    : 'plus optional "visible" and "on". "visible" and "on" are siblings';
  return [
    "ELEMENTS:",
    `Each element is { "type", "props", "children": [child keys] } ${fields} of "props", never inside it. Leaf elements use "children": []. Every key listed in children must be defined as an element.`,
    "",
  ];
}

/**
 * AVAILABLE COMPONENTS, one line each. Props named in `omit` are left out of the prop lists, and
 * events named in `omitEvents` (described once elsewhere) out of the event lists.
 */
export function componentLines(
  context: PromptContext,
  omit: ReadonlySet<string> = new Set(),
  omitEvents: ReadonlySet<string> = new Set(),
): string[] {
  const components = (context.catalog as CatalogData).components ?? {};
  const lines = [`AVAILABLE COMPONENTS (${context.componentNames.length}):`];
  for (const [name, def] of Object.entries(components)) {
    const desc = def.description ? ` - ${def.description}` : "";
    const children = def.slots?.length ? " [accepts children]" : "";
    const listed = (def.events ?? []).filter((event) => !omitEvents.has(event));
    const events = listed.length ? ` [events: ${listed.join(", ")}]` : "";
    lines.push(
      `- ${name}: ${formatProps(def.props, context.formatZodType, typeNames, omit)}${desc}${children}${events}`,
    );
  }
  lines.push("");
  return lines;
}

/** DYNAMIC VALUES. `bindStateLine` explains `$bindState` and the props that take it. */
export function dynamicValueLines(bindStateLine: string, statePath: string, templatePath: string): string[] {
  return [
    "DYNAMIC VALUES (usable in any prop, action param or check arg):",
    bindStateLine,
    `- { "$state": "${statePath}" } - read a state value.`,
    `- { "$template": "Thanks, \${${templatePath}}!" } - string with \${/path} placeholders.`,
    '- { "$cond": <condition>, "$then": <value>, "$else": <value> } - choose a value using a visibility condition.',
    '- In chart on.press action params, { "$datum": "" } reads the tapped datum: {index, label, value, records, fraction?}. index is its displayed position, records preserves contributing source rows, and fraction is present for pies. Use JSON Pointers such as { "$datum": "/label" } or { "$datum": "/records/0/filter" } to select a field. $datum is supported only as a top-level param value, not nested inside objects or arrays. Without a datum payload it resolves to null.',
    `Paths are JSON Pointers ("/form/address/city"), never dot notation.`,
    "",
  ];
}

/** VALIDATION: checks, validateOn, enabled and the check types. */
export function validationLines(context: PromptContext): string[] {
  const checkTypes = (context.catalog as CatalogData).checkTypes ?? {};
  const lines = [
    "VALIDATION:",
    'Inputs accept "checks": Check[] where Check is { "type": "<check type>", "args"?: { ... }, "message": "<shown under the field>" }, and components that list "validateOn" accept "change" | "blur" | "submit" (default "submit"); Stepper and Slider have no validateOn and validate on submit only. "enabled": <visibility condition> runs the checks only while it is true. Every check runs on submit; failing checks block the submit action.',
    "Check types:",
  ];
  for (const [type, description] of Object.entries(checkTypes)) {
    lines.push(`- ${type}: ${description}`);
  }
  lines.push(
    'Example: "checks": [{ "type": "required", "message": "Zip code is required" }, { "type": "pattern", "args": { "pattern": "^[0-9]{5}$" }, "message": "Enter a 5-digit zip code" }]',
  );
  lines.push("");
  return lines;
}

/** VISIBILITY: the element-level `visible` conditions. */
export function visibilityLines(path: string): string[] {
  return [
    'VISIBILITY (the element-level "visible" field):',
    `- { "$state": "${path}" } - visible when the value is truthy; add "not": true to invert.`,
    `- { "$state": "${path}", "eq": "value" } - also "neq", and numeric "gt", "gte", "lt", "lte". One operator per condition; the compared value may be { "$state": "/path" }.`,
    '- [cond, cond] or { "$and": [...] } - all true; { "$or": [...] } - any true; true / false - always shown / hidden.',
    "",
  ];
}

/** ACTIONS: event bindings and the catalog's actions. */
export function actionLines(context: PromptContext): string[] {
  const actions = (context.catalog as CatalogData).actions ?? {};
  const lines = [
    'ACTIONS (the element-level "on" field):',
    'Map an event from the component\'s [events] to { "action": "<name>", "params": { ... } }, or to an array of such bindings run in order. Add "confirm": { "title": "...", "message": "..." } to ask before running.',
  ];
  for (const [name, def] of Object.entries(actions)) {
    lines.push(`- ${name}${def.description ? `: ${def.description}` : ""}`);
  }
  lines.push("");
  return lines;
}

/** EDITING: follow-up edits, plus core's edit-mode instructions when requested. */
export function editingLines(context: PromptContext, addElement: string): string[] {
  const lines = [
    "EDITING:",
    `When the message includes CURRENT UI STATE, output only the patches that change it; never re-emit unchanged elements. ${addElement} Use "replace" to change a prop (path /elements/<key>/props/<prop>) and "remove" to delete an element (also remove it from its parent's children).`,
    "",
  ];
  const { editModes } = context.options;
  if (editModes && editModes.length > 0) {
    lines.push(buildEditInstructions({ modes: editModes }, "json"));
  }
  return lines;
}

/** RULES: the template's rules, then the caller's custom rules, numbered. */
export function ruleLines(context: PromptContext, rules: string[]): string[] {
  const all = [...rules, ...(context.options.customRules ?? [])];
  return ["RULES:", ...all.map((rule, i) => `${i + 1}. ${rule}`)];
}

/**
 * Patch order for a prompt example: /root, then each element top-down, followed by a
 * /state patch for every state pointer its props reference that is not seeded yet (bound
 * inputs and data a component reads), so the example renders progressively while streaming.
 */
export function examplePatches(spec: {
  root: string;
  elements: Record<string, { props: Record<string, unknown> }>;
  state: Record<string, unknown>;
}): object[] {
  const seeded: string[] = [];
  const valueAt = (pointer: string): unknown =>
    pointer
      .split("/")
      .slice(1)
      .reduce<unknown>(
        (value, segment) => (value as Record<string, unknown> | undefined)?.[segment],
        spec.state,
      );
  const pointers = (value: unknown): string[] => {
    if (Array.isArray(value)) return value.flatMap(pointers);
    if (value === null || typeof value !== "object") return [];
    const record = value as Record<string, unknown>;
    const own = [record.$state, record.$bindState].filter(
      (p): p is string => typeof p === "string",
    );
    return [...own, ...Object.values(record).flatMap(pointers)];
  };
  const patches: object[] = [{ op: "add", path: "/root", value: spec.root }];
  for (const [key, element] of Object.entries(spec.elements)) {
    patches.push({ op: "add", path: `/elements/${key}`, value: element });
    for (const pointer of pointers(element.props)) {
      const overlaps = (p: string) =>
        pointer === p || pointer.startsWith(`${p}/`) || p.startsWith(`${pointer}/`);
      if (seeded.some(overlaps)) continue;
      seeded.push(pointer);
      patches.push({ op: "add", path: `/state${pointer}`, value: valueAt(pointer) });
    }
  }
  return patches;
}
