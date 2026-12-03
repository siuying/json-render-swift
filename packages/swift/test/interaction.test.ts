import { describe, expect, it } from "vitest";
import { catalog, screenCatalog, screenComponentDefinitions, validateSpecForCatalog } from "../src/index";

function validate(elements: Record<string, unknown>, state: Record<string, unknown> = {}) {
  return validateSpecForCatalog(screenCatalog, { root: "root", elements, state });
}

function interactionIssues(elements: Record<string, unknown>, state: Record<string, unknown> = {}) {
  return validate(elements, state)
    .issues.filter((issue) => issue.code === "interaction")
    .map((issue) => [issue.severity, issue.path]);
}

const button = (label: string, extra: Record<string, unknown> = {}) => ({
  type: "Button",
  props: { label, ...extra },
  on: { press: { action: "setState", params: { statePath: "/ui/last", value: label } } },
  children: [],
});

/** A List repeating an HStack row with the given extra children. */
const list = (rowChildren: string[], extra: Record<string, unknown> = {}) => ({
  root: { type: "List", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
  row: { type: "HStack", props: {}, children: ["subject", ...rowChildren] },
  subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
  ...extra,
});

const state = { mail: [{ id: "a", subject: "Hi" }], ui: { last: "" } };

describe("long press, context menus and swipe actions", () => {
  it("are screen components only", () => {
    for (const name of ["ContextMenu", "SwipeActions"]) {
      expect(screenCatalog.componentNames).toContain(name);
      expect(catalog.componentNames).not.toContain(name);
    }
    expect(screenComponentDefinitions.Button.events).toEqual(["press", "longPress", "appear", "disappear"]);
    expect(screenComponentDefinitions.Card.events).toEqual(["press", "longPress", "appear", "disappear"]);
    expect(screenComponentDefinitions.NavigationLink.events).toEqual(["press", "longPress", "appear", "disappear"]);
    expect(screenComponentDefinitions.List.events).toContain("longPress");
  });

  it("accepts a context menu and swipe actions on a repeated List row", () => {
    const result = validate(
      list(["menu", "lead", "trail"], {
        menu: { type: "ContextMenu", props: {}, children: ["share", "sep", "delete"] },
        share: button("Share", { systemImage: "square.and.arrow.up" }),
        sep: { type: "Divider", props: {}, children: [] },
        delete: button("Delete", { role: "destructive" }),
        lead: { type: "SwipeActions", props: { edge: "leading" }, children: ["pin"] },
        pin: button("Pin", { tint: "accent" }),
        trail: { type: "SwipeActions", props: { allowsFullSwipe: false }, children: ["archive"] },
        archive: button("Archive", { tint: "warning" }),
      }),
      state,
    );
    expect(result.issues).toEqual([]);
  });

  it("accepts swipe actions on rows of a Section in a List", () => {
    const issues = interactionIssues(
      {
        root: { type: "List", props: {}, children: ["section"] },
        section: { type: "Section", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
        row: { type: "HStack", props: {}, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    );
    expect(issues).toEqual([]);
  });

  it("refuses swipe actions outside a List row", () => {
    const issues = interactionIssues(
      {
        root: { type: "ScrollView", props: {}, children: ["feed"] },
        feed: { type: "LazyVStack", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["card"] },
        card: { type: "Card", props: {}, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    );
    expect(issues).toEqual([["error", "/elements/swipe"]]);
  });

  it("refuses swipe actions on a Section of a List, which is a group, not a row", () => {
    const issues = interactionIssues(
      {
        root: { type: "List", props: {}, children: ["section"] },
        section: { type: "Section", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    );
    expect(issues).toEqual([["error", "/elements/swipe"]]);
  });

  it("accepts rows of nested Sections and refuses a row template also used outside a List", () => {
    const nested = interactionIssues(
      {
        root: { type: "List", props: {}, children: ["outer"] },
        outer: { type: "Section", props: {}, children: ["inner"] },
        inner: { type: "Section", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
        row: { type: "HStack", props: {}, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    );
    expect(nested).toEqual([]);

    const shared = interactionIssues(
      {
        root: { type: "VStack", props: {}, children: ["list", "stack"] },
        list: { type: "List", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
        stack: { type: "VStack", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
        row: { type: "HStack", props: {}, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    );
    expect(shared).toEqual([["error", "/elements/swipe"]]);
  });

  it("reports a nested Section listed under both a List and a stack", () => {
    const issues = interactionIssues(
      {
        root: { type: "VStack", props: {}, children: ["list", "stack"] },
        list: { type: "List", props: {}, children: ["outer"] },
        stack: { type: "VStack", props: {}, children: ["outer"] },
        outer: { type: "Section", props: {}, children: ["inner"] },
        inner: { type: "Section", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
        row: { type: "HStack", props: {}, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    );
    expect(issues).toEqual([["error", "/elements/swipe"]]);
    const message = validate(
      {
        root: { type: "VStack", props: {}, children: ["list", "stack"] },
        list: { type: "List", props: {}, children: ["outer"] },
        stack: { type: "VStack", props: {}, children: ["outer"] },
        outer: { type: "Section", props: {}, children: ["inner"] },
        inner: { type: "Section", props: {}, repeat: { statePath: "/mail", key: "id" }, children: ["row"] },
        row: { type: "HStack", props: {}, children: ["subject", "swipe"] },
        subject: { type: "Text", props: { content: { $item: "subject" } }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin"),
      },
      state,
    ).issues.find((issue) => issue.code === "interaction")?.message;
    expect(message).toContain('"stack"');
  });

  it("warns about accessibilityHidden on a swipe button", () => {
    const issues = interactionIssues(
      list(["swipe"], {
        swipe: { type: "SwipeActions", props: {}, children: ["pin"] },
        pin: button("Pin", { accessibilityHidden: true }),
      }),
      state,
    );
    expect(issues).toEqual([["warning", "/elements/pin/props/accessibilityHidden"]]);
  });

  it("warns about duplicate edges only when both are known without state", () => {
    const issues = interactionIssues(
      list(["a", "b", "c"], {
        a: { type: "SwipeActions", props: {}, children: [] },
        b: { type: "SwipeActions", props: { edge: { $state: "/ui/edge" } }, children: [] },
        c: { type: "SwipeActions", props: { edge: { $item: "edge" } }, children: [] },
      }),
      { ...state, ui: { ...state.ui, edge: "trailing" } },
    );
    expect(issues).toEqual([]);
  });

  it("refuses menu and swipe children that are not Buttons (or Dividers in a menu)", () => {
    const issues = interactionIssues(
      list(["menu", "swipe"], {
        menu: { type: "ContextMenu", props: {}, children: ["share", "note"] },
        share: button("Share"),
        note: { type: "Text", props: { content: "Note" }, children: [] },
        swipe: { type: "SwipeActions", props: {}, children: ["sep"] },
        sep: { type: "Divider", props: {}, children: [] },
      }),
      state,
    );
    expect(issues).toEqual([
      ["error", "/elements/menu/children/1"],
      ["error", "/elements/swipe/children/0"],
    ]);
  });

  it("refuses an attachment on an element without children", () => {
    const issues = interactionIssues(
      {
        root: { type: "VStack", props: {}, children: ["title"] },
        title: { type: "Text", props: { content: "Hi" }, children: ["menu"] },
        menu: { type: "ContextMenu", props: {}, children: ["share"] },
        share: button("Share"),
      },
      state,
    );
    expect(issues).toEqual([["error", "/elements/menu"]]);
  });

  it("refuses on.longPress beside a context menu", () => {
    const issues = interactionIssues(
      {
        root: {
          type: "Card",
          props: {},
          on: { longPress: { action: "setState", params: { statePath: "/ui/last", value: "held" } } },
          children: ["menu"],
        },
        menu: { type: "ContextMenu", props: {}, children: ["share"] },
        share: button("Share"),
      },
      state,
    );
    expect(issues).toEqual([["error", "/elements/root/on/longPress"]]);
  });

  it("refuses a List's on.longPress when its rows have a context menu", () => {
    const elements = list(["menu"], {
      menu: { type: "ContextMenu", props: {}, children: ["share"] },
      share: button("Share"),
    });
    const root = { ...(elements.root as Record<string, unknown>), on: { longPress: { action: "setState", params: { statePath: "/ui/last", value: "held" } } } };
    expect(interactionIssues({ ...elements, root }, state)).toEqual([["error", "/elements/root/on/longPress"]]);
  });

  it("warns about a second menu, a second swipe group for one edge and a detached attachment", () => {
    const issues = interactionIssues(
      list(["menu", "menu2", "a", "b", "c"], {
        menu: { type: "ContextMenu", props: {}, children: ["share"] },
        menu2: { type: "ContextMenu", props: {}, children: [] },
        share: button("Share"),
        a: { type: "SwipeActions", props: {}, children: [] },
        b: { type: "SwipeActions", props: { edge: "trailing" }, children: [] },
        c: { type: "SwipeActions", props: { edge: "leading" }, children: [] },
        loose: { type: "ContextMenu", props: {}, children: [] },
      }),
      state,
    );
    expect(issues).toEqual([
      ["warning", "/elements/loose"],
      ["warning", "/elements/menu2"],
      ["warning", "/elements/b"],
    ]);
  });

  it("warns about on.longPress on a toolbar or menu button", () => {
    const hold = { longPress: { action: "setState", params: { statePath: "/ui/last", value: "held" } } };
    const issues = interactionIssues(
      {
        root: { type: "NavigationStack", props: { path: { $bindState: "/nav/path" } }, children: ["item"] },
        item: { type: "ToolbarItem", props: {}, children: ["compose"] },
        compose: { ...button("Compose"), on: { ...button("Compose").on, ...hold } },
      },
      { nav: { path: [] }, ui: { last: "" } },
    );
    expect(issues).toEqual([["warning", "/elements/compose/on/longPress"]]);
  });

  it("checks longPress like any other event", () => {
    const result = validate({
      root: { type: "VStack", props: {}, on: { longPress: { action: "setState", params: { statePath: "/x", value: 1 } } }, children: [] },
    });
    expect(result.issues.map((issue) => issue.code)).toContain("unknown_event");
  });
});
