// =============================================================================
// Lifecycle checks for the `swiftui-screen` catalog (`on.appear`, `on.disappear`).
//
// Warnings, because the runtime stops such loops after a few rounds (its lifecycle
// cascade budget) but the screen flickers until then:
// - an appear or disappear that writes, at a literal path, state that the element's
//   own `visible` reads (a statePath, a pushState clearStatePath, or the whole state
//   for a resetForm without statePath): showing or hiding the element sets off the
//   other event;
// - navigation and alerts from an appear or disappear (push, present, showAlert…):
//   they belong to what the user does, on a Button's on.press.
// =============================================================================

import type { SwiftUISpecIssue } from "./validate";

type Element = { type?: unknown; visible?: unknown; on?: unknown };

const LIFECYCLE_EVENTS = ["appear", "disappear"];
const WRITES = ["setState", "pushState", "removeState", "resetForm"];
const USER_ACTIONS = ["push", "pop", "popToRoot", "selectTab", "present", "dismiss", "showAlert", "openURL", "submit"];

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** The `$state` pointers a visibility condition reads. */
function readPointers(condition: unknown, found: string[] = []): string[] {
  if (Array.isArray(condition)) {
    for (const item of condition) readPointers(item, found);
  } else if (isRecord(condition)) {
    if (typeof condition.$state === "string") found.push(condition.$state);
    for (const value of Object.values(condition)) readPointers(value, found);
  }
  return found;
}

/** Whether a write at `written` can change the value at `read` (one contains the other). */
function overlaps(written: string, read: string): boolean {
  if (written === read) return true;
  const [short, long] = written.length < read.length ? [written, read] : [read, written];
  return short === "" || long.startsWith(`${short}/`);
}

/**
 * The state a built-in writes at literal paths, with the param naming each (`undefined`: the
 * whole state, an unscoped resetForm).
 */
function literalWrites(action: string, params: Record<string, unknown>): [string, string | undefined][] {
  if (!WRITES.includes(action)) return [];
  const writes: [string, string | undefined][] = [];
  if (typeof params.statePath === "string") writes.push([params.statePath, "statePath"]);
  else if (action === "resetForm" && params.statePath === undefined) writes.push(["", undefined]);
  if (action === "pushState" && typeof params.clearStatePath === "string") {
    writes.push([params.clearStatePath, "clearStatePath"]);
  }
  return writes;
}

/** The action bindings of one event, follow-ups included, with their paths. */
function bindings(value: unknown, path: string, found: { binding: Record<string, unknown>; path: string }[] = []) {
  if (Array.isArray(value)) value.forEach((v, i) => bindings(v, `${path}/${i}`, found));
  else if (isRecord(value) && typeof value.action === "string") {
    found.push({ binding: value, path });
    for (const followUp of ["onSuccess", "onError"]) bindings(value[followUp], `${path}/${followUp}`, found);
  }
  return found;
}

export function lifecycleIssues(spec: { elements: Record<string, unknown> }): SwiftUISpecIssue[] {
  const issues: SwiftUISpecIssue[] = [];
  for (const [key, value] of Object.entries(spec.elements)) {
    if (!isRecord(value)) continue;
    const element = value as Element;
    if (!isRecord(element.on)) continue;
    const reads = readPointers(element.visible);
    for (const event of LIFECYCLE_EVENTS) {
      const escaped = key.replace(/~/g, "~0").replace(/\//g, "~1");
      for (const { binding, path } of bindings(element.on[event], `/elements/${escaped}/on/${event}`)) {
        const action = binding.action as string;
        const params = isRecord(binding.params) ? binding.params : {};
        for (const [written, param] of literalWrites(action, params)) {
          const read = reads.find((pointer) => overlaps(written, pointer));
          if (read === undefined) continue;
          issues.push({
            severity: "warning",
            message: `Element "${key}" on.${event} writes ${written === "" ? "the whole state" : written}, which its own "visible" reads (${read}): showing or hiding it sets off on.appear / on.disappear again. Write state that decides other elements.`,
            path: param === undefined ? `${path}/action` : `${path}/params/${param}`,
            code: "lifecycle",
          });
          break;
        }
        if (USER_ACTIONS.includes(action)) {
          issues.push({
            severity: "warning",
            message: `Element "${key}" on.${event} runs ${action}, which should follow what the user does: put it on a Button's on.press. Use on.${event} to load or record data.`,
            path: `${path}/action`,
            code: "lifecycle",
          });
        }
      }
    }
  }
  return issues;
}
