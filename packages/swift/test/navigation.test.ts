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

  it("are warnings: such specs still validate", () => {
    expect(validate({ root: { type: "NavigationLink", props: { route: "x" }, children: [] } }).valid).toBe(true);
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
      "submit validates only the fields of the screen or sheet it is on",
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
