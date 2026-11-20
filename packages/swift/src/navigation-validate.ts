// =============================================================================
// Navigation checks for catalogs with the app-structure components
// (`swiftui-screen`): structure the runtime would ignore, and routes, tabs and
// sheets that actions name but the spec doesn't declare. All warnings: the
// runtime renders such specs safely and refuses the navigation with a diagnostic.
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

/** Navigation warnings (code `navigation`) for `spec.elements`. */
export function navigationIssues(spec: { elements: Record<string, unknown> }): SwiftUISpecIssue[] {
  const elements = Object.fromEntries(
    Object.entries(spec.elements).filter((entry): entry is [string, Element] => isRecord(entry[1])),
  );
  const issues: SwiftUISpecIssue[] = [];
  const warn = (path: string, message: string) => issues.push({ severity: "warning", message: `${path}: ${message}`, path, code: "navigation" });
  const parents = new Map<string, string[]>();
  for (const [key, element] of Object.entries(elements)) {
    for (const child of children(element)) parents.set(child, [...(parents.get(child) ?? []), key]);
  }
  const typeOf = (key: string) => elements[key]?.type;
  const routes = new Set<string>();
  const tabValues = new Set<string>();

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
        break;
      }
      case "NavigationDestination":
        if (!(parents.get(key) ?? []).some((parent) => typeOf(parent) === "NavigationStack")) {
          warn(path, "a NavigationDestination is a screen of the NavigationStack it is a child of; outside one it is never pushed.");
        }
        break;
      case "Tab":
        tabValues.add(String(typeof p.value === "string" || typeof p.value === "number" ? p.value : key));
        if (!(parents.get(key) ?? []).some((parent) => typeOf(parent) === "TabView")) {
          warn(path, "a Tab is shown only as a child of a TabView.");
        }
        break;
      case "TabView":
        for (const child of children(element)) {
          if (elements[child] && typeOf(child) !== "Tab") warn(`/elements/${child}`, `children of TabView "${key}" must be Tabs; this one is not shown.`);
        }
        break;
      case "Sheet":
        if (!isBinding(p.isPresented) && !isBinding(p.item)) {
          warn(path, 'bind isPresented ({ "$bindState": "/ui/showSheet" }, seeded false) or item, so present and dismiss can show and hide it.');
        }
        break;
    }
  }

  const sheets = new Set(Object.keys(elements).filter((key) => typeOf(key) === "Sheet"));
  for (const [key, element] of Object.entries(elements)) {
    if (element.type === "NavigationLink") {
      const route = props(element).route;
      if (typeof route === "string" && !routes.has(route)) {
        warn(`/elements/${key}/props/route`, `no NavigationDestination declares route "${route}"; the link does nothing.`);
      }
    }
    for (const { binding, path } of bindings(key, element)) {
      const params = isRecord(binding.params) ? binding.params : {};
      switch (binding.action) {
        case "push":
          if (typeof params.route === "string" && !routes.has(params.route)) {
            warn(`${path}/params/route`, `no NavigationDestination declares route "${params.route}"; the push is refused.`);
          }
          break;
        case "selectTab":
          if ((typeof params.tab === "string" || typeof params.tab === "number") && !tabValues.has(String(params.tab))) {
            warn(`${path}/params/tab`, `no Tab has value ${JSON.stringify(params.tab)}; selectTab is refused.`);
          }
          break;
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
