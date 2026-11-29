import { describe, expect, it } from "vitest";
import {
  catalog,
  lifecycleEvents,
  screenCatalog,
  screenComponentDefinitions,
  validateSpecForCatalog,
} from "../src/index";

function validate(elements: Record<string, unknown>, state: Record<string, unknown> = {}) {
  return validateSpecForCatalog(screenCatalog, { root: "root", elements, state });
}

function issues(elements: Record<string, unknown>, code: string, state: Record<string, unknown> = {}) {
  return validate(elements, state)
    .issues.filter((issue) => issue.code === code)
    .map((issue) => [issue.severity, issue.path]);
}

const text = (content: string, extra: Record<string, unknown> = {}) => ({
  type: "Text",
  props: { content },
  children: [],
  ...extra,
});

describe("appear and disappear", () => {
  it("are events of every screen component shown in place", () => {
    expect(lifecycleEvents).toEqual(["appear", "disappear"]);
    for (const [name, def] of Object.entries(screenComponentDefinitions)) {
      const events = (def as { events?: string[] }).events ?? [];
      if (name === "ContextMenu" || name === "SwipeActions") {
        expect(events, name).not.toContain("appear");
      } else {
        expect(events.slice(-2), name).toEqual(["appear", "disappear"]);
      }
    }
  });

  it("are not forms catalog events", () => {
    const spec = {
      root: "root",
      elements: { root: { type: "VStack", props: {}, on: { appear: { action: "load" } }, children: [] } },
    };
    const codes = validateSpecForCatalog(catalog, spec, { hostActions: ["load"] }).issues.map((i) => i.code);
    expect(codes).toContain("unknown_event");
  });

  it("validates an appear that loads and a row that marks itself seen", () => {
    const result = validateSpecForCatalog(
      screenCatalog,
      {
        root: "root",
        state: { feed: { loading: false, items: [{ id: "a", seen: false }] } },
        elements: {
          root: {
            type: "ScrollView",
            props: {},
            on: { appear: [{ action: "setState", params: { statePath: "/feed/loading", value: true } }, { action: "loadFeed" }] },
            children: ["spinner", "rows"],
          },
          spinner: { type: "ProgressView", props: {}, visible: { $state: "/feed/loading" }, children: [] },
          rows: { type: "LazyVStack", props: {}, repeat: { statePath: "/feed/items", key: "id" }, children: ["row"] },
          row: text("Row", {
            on: { appear: { action: "setState", params: { statePath: { $item: "seen" }, value: true } } },
          }),
        },
      },
      { hostActions: ["loadFeed"] },
    );
    expect(result.issues).toEqual([]);
  });

  it("warns on an appear or disappear that writes what its own visible reads", () => {
    expect(
      issues(
        {
          root: { type: "VStack", props: {}, children: ["banner"] },
          banner: text("Hi", {
            visible: { $state: "/ui/banner", not: true },
            on: {
              appear: { action: "setState", params: { statePath: "/ui/banner", value: true } },
              disappear: { action: "setState", params: { statePath: "/ui", value: { banner: false } } },
            },
          }),
        },
        "lifecycle",
        { ui: { banner: false } },
      ),
    ).toEqual([
      ["warning", "/elements/banner/on/appear/params/statePath"],
      ["warning", "/elements/banner/on/disappear/params/statePath"],
    ]);
  });

  it("warns on a pushState clearStatePath and an unscoped resetForm that its own visible reads", () => {
    expect(
      issues(
        {
          root: { type: "VStack", props: {}, children: ["banner", "other"] },
          banner: text("Hi", {
            visible: { $state: "/ui/draft" },
            on: {
              appear: {
                action: "pushState",
                params: { statePath: "/log", value: "seen", clearStatePath: "/ui/draft" },
              },
              disappear: { action: "resetForm" },
            },
          }),
          other: text("Other", {
            visible: { $state: "/ui/draft" },
            on: { appear: { action: "resetForm", params: { statePath: "/form" } } },
          }),
        },
        "lifecycle",
        { ui: { draft: "x" }, log: [], form: {} },
      ),
    ).toEqual([
      ["warning", "/elements/banner/on/appear/params/clearStatePath"],
      ["warning", "/elements/banner/on/disappear/action"],
    ]);
  });

  it("warns on navigation, alerts and links from appear or disappear", () => {
    expect(
      issues(
        {
          root: {
            type: "VStack",
            props: {},
            on: {
              appear: [{ action: "showAlert", params: { title: "Hi" } }],
              disappear: { action: "setState", params: { statePath: "/x", value: 1 }, onSuccess: { action: "push", params: { route: "x" } } },
            },
            children: [],
          },
        },
        "lifecycle",
        { x: 0 },
      ),
    ).toEqual([
      ["warning", "/elements/root/on/appear/0/action"],
      ["warning", "/elements/root/on/disappear/onSuccess/action"],
    ]);
  });

  it("warns on appear on an attached menu", () => {
    const codes = validate({
      root: { type: "VStack", props: {}, children: ["menu"] },
      menu: { type: "ContextMenu", props: {}, on: { appear: { action: "setState", params: { statePath: "/x", value: 1 } } }, children: [] },
    }).issues.map((i) => [i.code, i.path]);
    expect(codes).toContainEqual(["unknown_event", "/elements/menu/on/appear"]);
  });
});

describe("Link", () => {
  const link = (url: unknown, extra: Record<string, unknown> = {}) => ({
    root: { type: "Link", props: { label: "Help", url, ...extra }, children: [] },
  });

  it("accepts https and mailto URLs, expressions and the styles", () => {
    for (const url of ["https://example.com/help", "mailto:help@example.com", { $state: "/links/help" }]) {
      expect(validate(link(url), { links: { help: "https://example.com" } }).issues, JSON.stringify(url)).toEqual([]);
    }
    for (const style of ["inline", "bordered", "borderedProminent"]) {
      expect(validate(link("https://example.com", { style, systemImage: "questionmark.circle" })).issues, style).toEqual([]);
    }
  });

  it("refuses an unknown style and a missing url", () => {
    expect(validate(link("https://example.com", { style: "fancy" })).valid).toBe(false);
    expect(validate({ root: { type: "Link", props: { label: "Help" }, children: [] } }).valid).toBe(false);
  });

  it("warns on a literal url that is not https or mailto", () => {
    for (const url of ["http://example.com", "javascript:alert(1)", "tel:123", "/help", "myapp://x", "mailto:", "https:", "https:/help"]) {
      const result = validate(link(url));
      expect(result.valid, url).toBe(true);
      expect(result.issues.map((i) => [i.severity, i.code, i.path]), url).toEqual([
        ["warning", "props", "/elements/root/props/url"],
      ]);
      expect(result.issues[0]!.message, url).toContain("is not an https or mailto URL");
    }
  });
});
