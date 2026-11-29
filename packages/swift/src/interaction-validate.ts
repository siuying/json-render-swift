// =============================================================================
// Checks for long press, context menus and swipe actions (`swiftui-screen`):
// a ContextMenu or SwipeActions element is attached to its parent instead of
// laid out, so its place in the tree is what makes it work.
//
// Errors, because the runtime never shows them:
// - SwipeActions whose parent is not a List row in every place it is listed
//   (only List rows swipe; a Section in a List is a group, not a row);
// - a ContextMenu or SwipeActions child that is not a Button (or, in a
//   ContextMenu, a Divider);
// - an attachment whose parent never renders children (e.g. a Text);
// - on.longPress on an element with a ContextMenu, or on a List whose rows
//   have one (the menu takes the press).
// Warnings: on.longPress on a button in a toolbar, Menu, ContextMenu or
// SwipeActions (shown by the system as a plain button), a second ContextMenu, or a second SwipeActions for the same edge,
// on one element (the first is used), and one no element lists as a child.
// =============================================================================

import type { SwiftUISpecIssue } from "./validate";

type Element = { type?: unknown; props?: unknown; children?: unknown; on?: unknown };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function children(element: Element): string[] {
  return Array.isArray(element.children) ? element.children.filter((c): c is string => typeof c === "string") : [];
}

/** Whether the catalog has the components these checks are about. */
export function hasInteractions(componentNames: readonly string[]): boolean {
  return componentNames.includes("ContextMenu") && componentNames.includes("SwipeActions");
}

/**
 * Issues (code `interaction`) for `spec.elements`. `rendersChildren` tells whether a component
 * type renders its children (has a slot in the catalog).
 */
export function interactionIssues(
  spec: { elements: Record<string, unknown> },
  rendersChildren: (type: string) => boolean,
): SwiftUISpecIssue[] {
  const elements = Object.fromEntries(
    Object.entries(spec.elements).filter((entry): entry is [string, Element] => isRecord(entry[1])),
  );
  const issues: SwiftUISpecIssue[] = [];
  const report = (severity: "error" | "warning", path: string, message: string) =>
    issues.push({ severity, message: `${path}: ${message}`, path, code: "interaction" });
  const typeOf = (key: string) => elements[key]?.type;
  const parents = new Map<string, string[]>();
  for (const [key, element] of Object.entries(elements)) {
    for (const child of children(element)) parents.set(child, [...(parents.get(child) ?? []), key]);
  }
  /**
   * Whether a Section lays its children out as List rows: it is a child of a List, or of such a
   * Section (the renderer treats every Section there as a group of rows).
   */
  const sectionInList = (key: string, seen = new Set<string>()): boolean => {
    if (seen.has(key)) return false;
    seen.add(key);
    return (parents.get(key) ?? []).some(
      (parent) => typeOf(parent) === "List" || (typeOf(parent) === "Section" && sectionInList(parent, seen)),
    );
  };
  /**
   * Whether `key`, listed as a child of `parent`, is a List row there: not a Section (a Section in
   * a List is a group, not a row), and its parent is a List or a Section of rows.
   */
  const isRowIn = (key: string, parent: string) =>
    typeOf(key) !== "Section" &&
    (typeOf(parent) === "List" || (typeOf(parent) === "Section" && sectionInList(parent)));

  for (const [key, element] of Object.entries(elements)) {
    const path = `/elements/${key}`;
    const type = element.type;
    if (type !== "ContextMenu" && type !== "SwipeActions") continue;

    const allowed = type === "ContextMenu" ? ["Button", "Divider"] : ["Button"];
    children(element).forEach((child, index) => {
      const childType = typeOf(child);
      if (typeof childType === "string" && !allowed.includes(childType)) {
        report(
          "error",
          `${path}/children/${index}`,
          `"${child}" is a ${childType}; ${type} children must be ${allowed.join(" or ")} elements.`,
        );
      }
    });

    const owners = parents.get(key) ?? [];
    if (owners.length === 0) {
      report("warning", path, `no element lists this ${type} as a child, so it is never shown.`);
    }
    for (const owner of owners) {
      const ownerType = typeOf(owner);
      if (typeof ownerType === "string" && !rendersChildren(ownerType)) {
        report(
          "error",
          path,
          `"${owner}" (${ownerType}) has no children, so its ${type} is never shown; wrap it in an HStack or VStack and attach the ${type} there.`,
        );
        continue;
      }
      if (type === "SwipeActions") {
        const placements = parents.get(owner) ?? [];
        const notRow = placements.filter((parent) => !isRowIn(owner, parent));
        if (placements.length === 0 || notRow.length > 0) {
          const first = notRow[0];
          const where = first === undefined ? "" : ` in "${first}" (${String(typeOf(first))})`;
          report(
            "error",
            path,
            `"${owner}"${where} is not a List row; swipe actions only work on rows of a List (the element repeated in a List or in a Section of one), and are ignored everywhere else. Use a ContextMenu there.`,
          );
        }
      }
    }
  }

  for (const [key, element] of Object.entries(elements)) {
    const path = `/elements/${key}`;
    const attached = children(element);
    if (isRecord(element.on) && element.on.longPress !== undefined) {
      const host = (parents.get(key) ?? []).find((parent) =>
        ["ToolbarItem", "Menu", "ContextMenu", "SwipeActions"].includes(typeOf(parent) as string),
      );
      if (host !== undefined) {
        report(
          "warning",
          `${path}/on/longPress`,
          `"${key}" is in a ${String(typeOf(host))}, where the system shows it as a plain button: holding it runs on.press, never on.longPress.`,
        );
      }
    }
    const menus = attached.filter((child) => typeOf(child) === "ContextMenu");
    if (menus.length > 0 && isRecord(element.on) && element.on.longPress !== undefined) {
      report(
        "error",
        `${path}/on/longPress`,
        `"${key}" has a ContextMenu, which opens on a long press; use the menu or on.longPress, not both.`,
      );
    }
    if (element.type === "List" && isRecord(element.on) && element.on.longPress !== undefined) {
      const rowsOf = (container: string, seen: Set<string>): string[] =>
        children(elements[container] ?? {}).flatMap((child) => {
          if (typeOf(child) !== "Section") return [child];
          if (seen.has(child)) return [];
          seen.add(child);
          return rowsOf(child, seen);
        });
      const rows = rowsOf(key, new Set());
      const withMenu = rows.find((row) => children(elements[row] ?? {}).some((child) => typeOf(child) === "ContextMenu"));
      if (withMenu !== undefined) {
        report(
          "error",
          `${path}/on/longPress`,
          `row "${withMenu}" has a ContextMenu, which opens on a long press; use the menu or the List's on.longPress, not both.`,
        );
      }
    }
    if (menus.length > 1) {
      report("warning", `/elements/${menus[1]}`, `"${key}" has more than one ContextMenu; only the first is shown.`);
    }
    const seen = new Set<string>();
    for (const child of attached) {
      if (typeOf(child) !== "SwipeActions") continue;
      const props = elements[child]?.props;
      const edge = isRecord(props) && props.edge === "leading" ? "leading" : "trailing";
      if (seen.has(edge)) {
        report("warning", `/elements/${child}`, `"${key}" has more than one ${edge} SwipeActions; only the first is shown.`);
      }
      seen.add(edge);
    }
  }
  return issues;
}
