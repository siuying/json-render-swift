// =============================================================================
// Navigation checks for catalogs with the app-structure components
// (`swiftui-screen`): structure the runtime would ignore, and routes, tabs and
// sheets that actions name but the spec doesn't declare. The runtime renders
// such specs safely and refuses the navigation with a diagnostic. A target named
// by a literal key (`stack`, `tabView`) is checked against that element only, as
// the runtime resolves it; otherwise against the whole spec.
//
// Two are errors, because the navigation can never work: a push or link that
// names a literal stack and a literal route that stack doesn't declare, and a
// selectTab that names a literal TabView and a literal tab it doesn't have. The
// rest are warnings: the target may still stream in, or another stack may
// declare the route.
// =============================================================================

import type { SwiftUISpecIssue } from "./validate";

type Element = { type?: unknown; props?: unknown; children?: unknown; on?: unknown; watch?: unknown };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function children(element: Element): string[] {
  return Array.isArray(element.children) ? element.children.filter((c): c is string => typeof c === "string") : [];
}

function props(element: Element): Record<string, unknown> {
  return isRecord(element.props) ? element.props : {};
}

function isBinding(value: unknown): boolean {
  return isRecord(value) && (typeof value.$bindState === "string" || typeof value.$bindItem === "string");
}

/** Every action binding of an element (`on` and `watch`, follow-ups included), with its path. */
function bindings(key: string, element: Element): { binding: Record<string, unknown>; path: string }[] {
  const found: { binding: Record<string, unknown>; path: string }[] = [];
  const visit = (value: unknown, path: string) => {
    if (Array.isArray(value)) value.forEach((v, i) => visit(v, `${path}/${i}`));
    else if (isRecord(value) && typeof value.action === "string") {
      found.push({ binding: value, path });
      for (const followUp of ["onSuccess", "onError"]) visit(value[followUp], `${path}/${followUp}`);
    }
  };
  for (const field of ["on", "watch"] as const) {
    const map = element[field];
    if (!isRecord(map)) continue;
    for (const [name, value] of Object.entries(map)) {
      visit(value, `/elements/${key}/${field}/${name.replace(/~/g, "~0").replace(/\//g, "~1")}`);
    }
  }
  return found;
}

/** Whether the catalog has the navigation components these checks are about. */
export function hasNavigation(componentNames: readonly string[]): boolean {
  return componentNames.includes("NavigationStack");
}

/** Navigation issues (code `navigation`) for `spec.elements`: warnings, and the two errors above. */
export function navigationIssues(spec: { elements: Record<string, unknown> }): SwiftUISpecIssue[] {
  const elements = Object.fromEntries(
    Object.entries(spec.elements).filter((entry): entry is [string, Element] => isRecord(entry[1])),
  );
  const issues: SwiftUISpecIssue[] = [];
  const warn = (path: string, message: string) => issues.push({ severity: "warning", message: `${path}: ${message}`, path, code: "navigation" });
  const fail = (path: string, message: string) => issues.push({ severity: "error", message: `${path}: ${message}`, path, code: "navigation" });
  const parents = new Map<string, string[]>();
  for (const [key, element] of Object.entries(elements)) {
    for (const child of children(element)) parents.set(child, [...(parents.get(child) ?? []), key]);
  }
  const typeOf = (key: string) => elements[key]?.type;
  const routes = new Set<string>();
  const tabValues = new Set<string>();
  /** Routes by NavigationStack key: its NavigationDestination children's. */
  const stackRoutes = new Map<string, Set<string>>();
  /** Tab values by TabView key: its Tab children's. */
  const tabViewValues = new Map<string, Set<string>>();
  const tabValue = (key: string) => {
    const value = props(elements[key]!).value;
    return String(typeof value === "string" || typeof value === "number" ? value : key);
  };

  for (const [key, element] of Object.entries(elements)) {
    const path = `/elements/${key}`;
    const p = props(element);
    switch (element.type) {
      case "NavigationStack": {
        if (!isBinding(p.path)) warn(`${path}/props/path`, 'bind path to a state array ({ "$bindState": "/nav/path" }, seeded []) so screens can be pushed.');
        const seen = new Set<string>();
        for (const child of children(element)) {
          const route = typeOf(child) === "NavigationDestination" ? props(elements[child]!).route : undefined;
          if (typeof route !== "string") continue;
          if (seen.has(route)) warn(`/elements/${child}/props/route`, `route "${route}" is declared twice in ${key}; the first destination is shown.`);
          seen.add(route);
          routes.add(route);
        }
        stackRoutes.set(key, seen);
        break;
      }
      case "NavigationDestination":
        if (!(parents.get(key) ?? []).some((parent) => typeOf(parent) === "NavigationStack")) {
          warn(path, "a NavigationDestination is a screen of the NavigationStack it is a child of; outside one it is never pushed.");
        }
        break;
      case "Tab":
        tabValues.add(tabValue(key));
        if (!(parents.get(key) ?? []).some((parent) => typeOf(parent) === "TabView")) {
          warn(path, "a Tab is shown only as a child of a TabView.");
        }
        break;
      case "TabView": {
        const values = new Set<string>();
        for (const child of children(element)) {
          if (typeOf(child) === "Tab") values.add(tabValue(child));
          else if (elements[child]) warn(`/elements/${child}`, `children of TabView "${key}" must be Tabs; this one is not shown.`);
        }
        tabViewValues.set(key, values);
        break;
      }
      case "Sheet":
        if (!isBinding(p.isPresented) && !isBinding(p.item)) {
          warn(path, 'bind isPresented ({ "$bindState": "/ui/showSheet" }, seeded false) or item, so present and dismiss can show and hide it.');
        }
        break;
    }
  }

  const sheets = new Set(Object.keys(elements).filter((key) => typeOf(key) === "Sheet"));

  /**
   * Checks a push of `route` (a NavigationLink's or the push action's), at `path`, onto the stack
   * named `stack` when it is a literal key, else onto any stack. `outcome` ends the messages.
   */
  const checkPush = (path: string, route: unknown, stack: unknown, outcome: string) => {
    if (typeof stack === "string") {
      const named = stackRoutes.get(stack);
      if (!named) {
        warn(`${path}/stack`, `"${stack}" is not a NavigationStack element; ${outcome}.`);
      } else if (typeof route === "string" && !named.has(route)) {
        fail(`${path}/route`, `no NavigationDestination of "${stack}" declares route "${route}"; ${outcome}.`);
      }
    } else if (typeof route === "string" && !routes.has(route)) {
      warn(`${path}/route`, `no NavigationDestination declares route "${route}"; ${outcome}.`);
    }
  };

  for (const [key, element] of Object.entries(elements)) {
    if (element.type === "NavigationLink") {
      const p = props(element);
      checkPush(`/elements/${key}/props`, p.route, p.stack, "the link does nothing");
    }
    for (const { binding, path } of bindings(key, element)) {
      const params = isRecord(binding.params) ? binding.params : {};
      switch (binding.action) {
        case "push":
          checkPush(`${path}/params`, params.route, params.stack, "the push is refused");
          break;
        case "pop":
        case "popToRoot":
          if (typeof params.stack === "string" && !stackRoutes.has(params.stack)) {
            warn(`${path}/params/stack`, `"${params.stack}" is not a NavigationStack element; ${binding.action} is refused.`);
          }
          break;
        case "selectTab": {
          const tab = typeof params.tab === "string" || typeof params.tab === "number" ? String(params.tab) : undefined;
          if (typeof params.tabView === "string") {
            const named = tabViewValues.get(params.tabView);
            if (!named) {
              warn(`${path}/params/tabView`, `"${params.tabView}" is not a TabView element; selectTab is refused.`);
            } else if (tab !== undefined && !named.has(tab)) {
              fail(`${path}/params/tab`, `no Tab of "${params.tabView}" has value ${JSON.stringify(params.tab)}; selectTab is refused.`);
            }
          } else if (tab !== undefined && !tabValues.has(tab)) {
            warn(`${path}/params/tab`, `no Tab has value ${JSON.stringify(params.tab)}; selectTab is refused.`);
          }
          break;
        }
        case "present":
        case "dismiss":
          if (typeof params.sheet === "string" && !sheets.has(params.sheet)) {
            warn(`${path}/params/sheet`, `"${params.sheet}" is not a Sheet element.`);
          }
          break;
      }
    }
  }
  return issues;
}
