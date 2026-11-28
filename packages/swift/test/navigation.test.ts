import { describe, expect, it } from "vitest";
import {
  catalog,
  navigationBindableProps,
  navigationComponentDefinitions,
  screenActionDefinitions,
  screenCatalog,
  validateSpecForCatalog,
} from "../src/index";

const NAVIGATION_COMPONENTS = Object.keys(navigationComponentDefinitions);
const NAVIGATION_ACTIONS = ["push", "pop", "popToRoot", "selectTab", "present", "dismiss"];

function validate(elements: Record<string, unknown>, state: Record<string, unknown> = {}, root = "root") {
  return validateSpecForCatalog(screenCatalog, { root, elements, state });
}

function navigationWarnings(elements: Record<string, unknown>, state: Record<string, unknown> = {}, root = "root") {
  return validate(elements, state, root)
    .issues.filter((issue) => issue.code === "navigation")
    .map((issue) => issue.path);
}

const stack = (children: string[], props: Record<string, unknown> = { path: { $bindState: "/nav/path" } }) => ({
  type: "NavigationStack",
  props,
  children,
});

describe("navigation catalog", () => {
  it("is part of the screen catalog only", () => {
    for (const name of NAVIGATION_COMPONENTS) {
      expect(screenCatalog.componentNames).toContain(name);
      expect(catalog.componentNames).not.toContain(name);
    }
    for (const action of NAVIGATION_ACTIONS) {
      expect(screenCatalog.actionNames).toContain(action);
      expect(catalog.actionNames).not.toContain(action);
    }
  });

  it("binds navigation state two-way", () => {
    expect(navigationBindableProps).toEqual({
      NavigationStack: ["path"],
      TabView: ["selection"],
      Sheet: ["isPresented", "item"],
    });
  });

  it("validates navigation action params", () => {
    const button = (press: unknown) => ({
      root: { type: "Button", props: { label: "Go" }, on: { press }, children: [] },
    });
    expect(validate(button({ action: "push", params: { route: "detail", params: { id: 1 } } })).valid).toBe(true);
    expect(validate(button({ action: "push", params: {} })).valid).toBe(false);
    expect(validate(button({ action: "selectTab", params: { tab: 2 } })).valid).toBe(true);
    expect(validate(button({ action: "present", params: {} })).valid).toBe(false);
    expect(validate(button({ action: "submit", params: { data: {}, scope: "sheet" } })).valid).toBe(true);
    expect(Object.keys(screenActionDefinitions.submit.params.shape)).toEqual(["data", "scope"]);
  });

  it("accepts a push that names its path entry with id", () => {
    expect(
      validate({
        root: stack(["go", "detail"]),
        go: {
          type: "Button",
          props: { label: "Go" },
          on: { press: { action: "push", params: { route: "detail", id: "detail-1", stack: "root" } } },
          children: [],
        },
        detail: { type: "NavigationDestination", props: { route: "detail" }, children: [] },
      }, { nav: { path: [] } }),
    ).toEqual({ valid: true, issues: [] });
    expect(validate({
      root: { type: "Button", props: { label: "Go" }, on: { press: { action: "push", params: { route: "x", id: 7 } } }, children: [] },
    }).valid).toBe(false);
  });
});

describe("navigation warnings", () => {
  it("accepts a well-formed app", () => {
    expect(
      navigationWarnings(
        {
          tabs: { type: "TabView", props: { selection: { $bindState: "/nav/tab" } }, children: ["home-tab"] },
          "home-tab": { type: "Tab", props: { title: "Home", value: "home" }, children: ["home"] },
          home: stack(["list", "detail", "sheet"]),
          list: { type: "NavigationLink", props: { route: "detail", label: "Open" }, children: [] },
          detail: { type: "NavigationDestination", props: { route: "detail" }, children: [] },
          sheet: { type: "Sheet", props: { isPresented: { $bindState: "/ui/sheet" } }, children: [] },
          open: { type: "Button", props: { label: "Edit" }, on: { press: { action: "present", params: { sheet: "sheet" } } }, children: [] },
        },
        { nav: { tab: "home", path: [] }, ui: { sheet: false } },
        "tabs",
      ),
    ).toEqual([]);
  });

  it("reports destinations and tabs outside their containers", () => {
    expect(
      navigationWarnings({
        root: { type: "VStack", props: {}, children: ["dest", "tab"] },
        dest: { type: "NavigationDestination", props: { route: "x" }, children: [] },
        tab: { type: "Tab", props: { title: "T" }, children: [] },
      }),
    ).toEqual(["/elements/dest", "/elements/tab"]);
  });

  it("reports TabView children that are not tabs", () => {
    expect(
      navigationWarnings({
        root: { type: "TabView", props: {}, children: ["text"] },
        text: { type: "Text", props: { content: "x" }, children: [] },
      }),
    ).toEqual(["/elements/text"]);
  });

  it("reports unbound stack paths and sheets", () => {
    expect(
      navigationWarnings({
        root: stack(["sheet"], { title: "No path" }),
        sheet: { type: "Sheet", props: { isPresented: true }, children: [] },
      }),
    ).toEqual(["/elements/root/props/path", "/elements/sheet"]);
  });

  it("reports duplicate routes", () => {
    expect(
      navigationWarnings({
        root: stack(["a", "b"]),
        a: { type: "NavigationDestination", props: { route: "x" }, children: [] },
        b: { type: "NavigationDestination", props: { route: "x" }, children: [] },
      }),
    ).toEqual(["/elements/b/props/route"]);
  });

  it("reports routes, tabs and sheets that actions name but the spec doesn't declare", () => {
    expect(
      navigationWarnings({
        root: stack(["link", "go"]),
        link: { type: "NavigationLink", props: { route: "missing" }, children: [] },
        go: {
          type: "Button",
          props: { label: "Go" },
          on: {
            press: [
              { action: "push", params: { route: "nowhere" } },
              { action: "selectTab", params: { tab: "settings" } },
              { action: "present", params: { sheet: "link" }, onSuccess: { action: "dismiss", params: { sheet: "nope" } } },
            ],
          },
          children: [],
        },
      }),
    ).toEqual([
      "/elements/link/props/route",
      "/elements/go/on/press/0/params/route",
      "/elements/go/on/press/1/params/tab",
      "/elements/go/on/press/2/params/sheet",
      "/elements/go/on/press/2/onSuccess/params/sheet",
    ]);
  });

  describe("named targets", () => {
    /** Stacks "one" (route "a") and "two" (route "b") in the tabs "first" and "second" of "tabs". */
    const app = (press: unknown, link: Record<string, unknown> = { route: "a" }) => ({
      tabs: { type: "TabView", props: { selection: { $bindState: "/nav/tab" } }, children: ["first", "second"] },
      first: { type: "Tab", props: { title: "First", value: 1 }, children: ["one"] },
      second: { type: "Tab", props: { title: "Second" }, children: ["two"] },
      one: stack(["go", "link", "a"], { path: { $bindState: "/nav/one" } }),
      two: stack(["b"], { path: { $bindState: "/nav/two" } }),
      a: { type: "NavigationDestination", props: { route: "a" }, children: [] },
      b: { type: "NavigationDestination", props: { route: "b" }, children: [] },
      go: { type: "Button", props: { label: "Go" }, on: { press }, children: [] },
      link: { type: "NavigationLink", props: link, children: [] },
      other: { type: "TabView", props: {}, children: ["third"] },
      third: { type: "Tab", props: { title: "Third", value: "third" }, children: [] },
    });
    const warnings = (press: unknown, link?: Record<string, unknown>) =>
      validate(app(press, link), { nav: { tab: 1, one: [], two: [] } }, "tabs")
        .issues.filter((issue) => issue.code === "navigation")
        .map((issue) => issue.message);

    it("checks a push's route against the stack it names", () => {
      expect(warnings({ action: "push", params: { route: "a", stack: "one" } })).toEqual([]);
      expect(warnings({ action: "push", params: { route: "b", stack: "two" } })).toEqual([]);
      expect(warnings({ action: "push", params: { route: "b" } })).toEqual([]);
      expect(warnings({ action: "push", params: { route: "b", stack: { $state: "/nav/target" } } })).toEqual([]);
      expect(warnings({ action: "push", params: { route: "b", stack: "one" } })).toEqual([
        '/elements/go/on/press/params/route: no NavigationDestination of "one" declares route "b"; the push is refused.',
      ]);
    });

    it("checks a NavigationLink's route against the stack it names", () => {
      expect(warnings({ action: "pop" }, { route: "b", stack: "two" })).toEqual([]);
      expect(warnings({ action: "pop" }, { route: "a", stack: "two" })).toEqual([
        '/elements/link/props/route: no NavigationDestination of "two" declares route "a"; the link does nothing.',
      ]);
      expect(warnings({ action: "pop" }, { route: "a", stack: "first" })).toEqual([
        '/elements/link/props/stack: "first" is not a NavigationStack element; the link does nothing.',
      ]);
    });

    it("reports stack params that are not NavigationStacks", () => {
      expect(warnings({ action: "pop", params: { stack: "two" } })).toEqual([]);
      expect(
        warnings([
          { action: "push", params: { route: "a", stack: "a" } },
          { action: "pop", params: { stack: "tabs" } },
          { action: "popToRoot", params: { stack: "missing" } },
        ]),
      ).toEqual([
        '/elements/go/on/press/0/params/stack: "a" is not a NavigationStack element; the push is refused.',
        '/elements/go/on/press/1/params/stack: "tabs" is not a NavigationStack element; pop is refused.',
        '/elements/go/on/press/2/params/stack: "missing" is not a NavigationStack element; popToRoot is refused.',
      ]);
    });

    it("checks a selectTab's tab against the TabView it names", () => {
      expect(warnings({ action: "selectTab", params: { tab: "1", tabView: "tabs" } })).toEqual([]);
      expect(warnings({ action: "selectTab", params: { tab: "second", tabView: "tabs" } })).toEqual([]);
      expect(warnings({ action: "selectTab", params: { tab: "third" } })).toEqual([]);
      expect(warnings({ action: "selectTab", params: { tab: "third", tabView: "tabs" } })).toEqual([
        '/elements/go/on/press/params/tab: no Tab of "tabs" has value "third"; selectTab is refused.',
      ]);
      expect(warnings({ action: "selectTab", params: { tab: 1, tabView: "one" } })).toEqual([
        '/elements/go/on/press/params/tabView: "one" is not a TabView element; selectTab is refused.',
      ]);
    });
  });

  it("are warnings: such specs still validate", () => {
    expect(validate({ root: { type: "NavigationLink", props: { route: "x" }, children: [] } }).valid).toBe(true);
  });

  it("are errors for a literal stack without the literal route, and a literal TabView without the literal tab", () => {
    const spec = (press: unknown, link: Record<string, unknown> = { route: "a" }) =>
      validate(
        {
          root: { type: "VStack", props: {}, children: ["one", "two", "tabs"] },
          one: stack(["go", "link", "a"], { path: { $bindState: "/nav/one" } }),
          two: stack(["b"], { path: { $bindState: "/nav/two" } }),
          a: { type: "NavigationDestination", props: { route: "a" }, children: [] },
          b: { type: "NavigationDestination", props: { route: "b" }, children: [] },
          go: { type: "Button", props: { label: "Go" }, on: { press }, children: [] },
          link: { type: "NavigationLink", props: link, children: [] },
          tabs: { type: "TabView", props: { selection: { $bindState: "/nav/tab" } }, children: ["first"] },
          first: { type: "Tab", props: { title: "First", value: "first" }, children: [] },
        },
        { nav: { one: [], two: [], tab: "first" } },
      );
    const errors = (result: ReturnType<typeof spec>) =>
      result.issues.filter((issue) => issue.severity === "error").map((issue) => `${issue.code} ${issue.path}`);

    const push = spec({ action: "push", params: { route: "b", stack: "one" } });
    expect(push.valid).toBe(false);
    expect(errors(push)).toEqual(["navigation /elements/go/on/press/params/route"]);
    const link = spec({ action: "pop" }, { route: "a", stack: "two" });
    expect(link.valid).toBe(false);
    expect(errors(link)).toEqual(["navigation /elements/link/props/route"]);
    const tab = spec({ action: "selectTab", params: { tab: "second", tabView: "tabs" } });
    expect(tab.valid).toBe(false);
    expect(errors(tab)).toEqual(["navigation /elements/go/on/press/params/tab"]);

    // Still warnings: routes and tabs any stack or tab view may declare, and computed targets.
    for (const press of [
      { action: "push", params: { route: "b" } },
      { action: "push", params: { route: "c" } },
      { action: "push", params: { route: "c", stack: { $state: "/nav/target" } } },
      { action: "push", params: { route: { $state: "/nav/route" }, stack: "one" } },
      { action: "selectTab", params: { tab: "second" } },
      { action: "pop", params: { stack: "missing" } },
    ]) {
      expect(spec(press).valid, JSON.stringify(press)).toBe(true);
    }
  });
});

describe("screen prompt", () => {
  const prompt = screenCatalog.prompt();
  it("teaches app structure and navigation as state", () => {
    for (const text of [
      "TabView root with one Tab per section",
      "NavigationSplitView",
      "Navigation is state",
      '"path": { "$bindState": "/nav/ordersPath" }',
      '{ "$item": "params/name" }',
      "Use a Sheet for a self-contained task",
      "submit validates only the fields of the sheet, pushed screen, tab or split-view column it is in (else the whole app)",
      'a Form is not a boundary, so when one screen has two groups of fields with their own submit buttons, give each submit "scope"',
      "ToolbarItems",
    ]) {
      expect(prompt).toContain(text);
    }
    for (const action of NAVIGATION_ACTIONS) expect(prompt).toContain(`- ${action}:`);
  });

  it("leaves the forms prompt without navigation", () => {
    const forms = catalog.prompt();
    for (const text of ["NavigationStack", "TabView", "Sheet", "push:", "selectTab"]) {
      expect(forms).not.toContain(text);
    }
  });
});
