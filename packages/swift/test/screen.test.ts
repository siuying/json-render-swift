import { readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { z } from "zod";
import { compileSpecStream, createSpecStreamCompiler } from "@json-render/core";
import type { Spec } from "@json-render/core";
import {
  catalog,
  colorTokens,
  lifecycleEvents,
  componentDefinitions,
  cornerRadiusTokens,
  screenBindableProps,
  screenCatalog,
  screenComponentDefinitions,
  screenPromptExampleJsonl,
  screenSchema,
  spacingTokens,
  styleModifierNames,
  swiftUIScreenRules,
  validateSpecForCatalog,
  withStyleModifiers,
} from "../src/index";
import { componentContracts } from "../src/contract";
import { chunk, readJSON, readText, repoDir } from "./helpers";

const screensDir = join(repoDir, "fixtures", "screens");
const screenFixtures = readdirSync(screensDir)
  .filter((file) => file.endsWith(".json"))
  .sort();
/** Actions the fixtures leave to the host app. */
const hostActions = ["signOut", "loadMore", "refreshInbox", "openAlbum", "loadArticles"];

const NEW_COMPONENTS = [
  "NavigationStack",
  "NavigationDestination",
  "NavigationLink",
  "NavigationSplitView",
  "TabView",
  "Tab",
  "Sheet",
  "ToolbarItem",
  "Menu",
  "ContextMenu",
  "SwipeActions",
  "ScrollView",
  "ZStack",
  "Grid",
  "GridRow",
  "Spacer",
  "Card",
  "DisclosureGroup",
  "Markdown",
  "Link",
  "ShareLink",
  "WebView",
  "Map",
  "Label",
  "Icon",
  "Image",
  "Badge",
  "ProgressView",
  "List",
  "LazyVStack",
  "LazyHStack",
  "LazyVGrid",
];

/** The navigation warnings of a component's example mounted alone as the root: [path, message]. */
const exampleNavigationWarnings: Record<string, [string, string][]> = {
  NavigationDestination: [
    ["/elements/root", "a NavigationDestination is a screen of the NavigationStack it is a child of; outside one it is never pushed."],
  ],
  NavigationLink: [["/elements/root/props/route", 'no NavigationDestination declares route "message"; the link does nothing.']],
  Tab: [["/elements/root", "a Tab is shown only as a child of a TabView."]],
};

function screen(elements: Record<string, unknown>, state: object = {}) {
  return { root: "root", elements, state };
}

function validate(spec: unknown) {
  return validateSpecForCatalog(screenCatalog, spec, { hostActions });
}

describe("screen catalog", () => {
  it("has every forms component plus the screen components", () => {
    expect([...screenCatalog.componentNames].sort()).toEqual(
      [...catalog.componentNames, ...NEW_COMPONENTS].sort(),
    );
    expect([...screenCatalog.actionNames].sort()).toEqual(
      [...catalog.actionNames, "push", "pop", "popToRoot", "selectTab", "present", "dismiss"].sort(),
    );
  });

  it("composes the forms definitions: same props apart from the documented screen additions", () => {
    const modifiers = new Set<string>(styleModifierNames);
    const forms = Object.fromEntries(
      componentContracts(componentDefinitions, {}).map((c) => [c.name, c]),
    );
    const screens = componentContracts(screenComponentDefinitions, {}, modifiers, new Set(lifecycleEvents));
    const changed: Record<string, string[]> = {
      Text: ["weight", "alignment", "lineLimit", "contentTransition", "-color"],
      Button: ["fullWidth", "tint"],
    };
    const addedEvents: Record<string, string[]> = { Button: ["longPress"] };
    for (const contract of screens) {
      const form = forms[contract.name];
      if (!form) continue;
      const formKeys = form.props.map((p) => p.name);
      const keys = contract.props.map((p) => p.name);
      const added = keys.filter((k) => !formKeys.includes(k));
      const removed = formKeys.filter((k) => !keys.includes(k)).map((k) => `-${k}`);
      expect([...added, ...removed], contract.name).toEqual(changed[contract.name] ?? []);
      expect(contract.events, contract.name).toEqual([...form.events, ...(addedEvents[contract.name] ?? [])]);
      expect(contract.acceptsChildren, contract.name).toBe(form.acceptsChildren);
    }
  });

  it("gives every screen component every style modifier", () => {
    for (const [name, def] of Object.entries(screenComponentDefinitions)) {
      for (const modifier of styleModifierNames) {
        expect(def.props.shape, `${name}.${modifier}`).toHaveProperty(modifier);
      }
    }
  });

  it("refuses a component prop named like a modifier", () => {
    expect(() =>
      withStyleModifiers({ Box: { props: z.object({ padding: z.number() }) } }),
    ).toThrow("Box declares padding, which are screen style modifiers");
  });

  it("declares bindable props that exist", () => {
    for (const [name, props] of Object.entries(screenBindableProps)) {
      const shape = screenComponentDefinitions[name as keyof typeof screenComponentDefinitions].props.shape;
      for (const prop of props ?? []) expect(shape, `${name}.${prop}`).toHaveProperty(prop);
    }
  });

  it("gives every component a description and valid example props", () => {
    const state = {
      order: { progress: 0.5 },
      ui: { shippingExpanded: false },
      form: { email: "", password: "", newsletter: false, plan: "free", birthday: "", guests: 1, satisfaction: 5 },
      sales: [],
      orders: [],
      signups: [],
      expenses: [],
    };
    for (const [name, def] of Object.entries(screenComponentDefinitions)) {
      expect(def.description, name).toBeTruthy();
      if (!("example" in def)) continue;
      const result = validate(
        screen({ root: { type: name, props: def.example, children: [] } }, state),
      );
      // Mounted alone as the root, these examples have no container or destination; those
      // placement warnings are expected, and only those.
      expect(result.issues, name).toEqual(
        (exampleNavigationWarnings[name] ?? []).map(([path, message]) => ({
          severity: "warning",
          code: "navigation",
          path,
          message: `${path}: ${message}`,
        })),
      );
    }
  });

  it("accepts any root component", () => {
    const spec = screen({
      root: { type: "VStack", props: { padding: "lg" }, children: ["t"] },
      t: { type: "Text", props: { content: "Hi" }, children: [] },
    });
    expect(validate(spec)).toEqual({ valid: true, issues: [] });
  });

  it("validates the prompt example", () => {
    expect(validate(compileSpecStream(screenPromptExampleJsonl))).toEqual({
      valid: true,
      issues: [],
    });
  });
});

describe("Image sources", () => {
  const image = (props: Record<string, unknown>) =>
    validate(screen({ root: { type: "Image", props, children: [] } }, { photo: { url: "https://example.com/a.jpg" } }));

  it("accepts one of systemName, name or url, and systemName as a fallback", () => {
    for (const props of [
      { systemName: "photo" },
      { name: "Hero" },
      { url: "https://images.example.com/a.jpg" },
      { url: "https://images.example.com/a.jpg", systemName: "person.crop.circle" },
      { name: "Hero", systemName: "sparkles" },
      { url: { $state: "/photo/url" }, frame: { maxWidth: "fill", maxHeight: 180 }, accessibilityLabel: "Photo" },
    ]) {
      expect(image(props), JSON.stringify(props)).toEqual({ valid: true, issues: [] });
    }
  });

  it("rejects name together with url", () => {
    expect(image({ name: "Hero", url: "https://example.com/a.jpg" })).toEqual({
      valid: false,
      issues: [
        {
          severity: "error",
          code: "props",
          path: "/elements/root/props/url",
          message: 'Element "root" (Image) sets both name and url; use one (add systemName for a fallback symbol).',
        },
      ],
    });
  });

  it("warns about an Image with no source", () => {
    const result = image({ contentMode: "fit", url: null });
    expect(result.valid).toBe(true);
    expect(result.issues).toEqual([
      {
        severity: "warning",
        code: "props",
        path: "/elements/root/props",
        message: 'Element "root" (Image) has no systemName, name or url; it shows a placeholder symbol.',
      },
    ]);
  });

  it("warns about literal urls that are not https", () => {
    for (const url of ["http://example.com/a.jpg", "file:///etc/passwd", "data:image/png;base64,AAAA", "/a.jpg", "https://", "javascript:alert(1)"]) {
      const result = image({ url });
      expect(result.valid, url).toBe(true);
      expect(result.issues.map((i) => [i.severity, i.code, i.path]), url).toEqual([
        ["warning", "props", "/elements/root/props/url"],
      ]);
      expect(result.issues[0]!.message, url).toContain("is not an https URL");
    }
    expect(image({ url: "HTTPS://EXAMPLE.COM/A.JPG" }).issues).toEqual([]);
  });

  it("refuses a non-string url", () => {
    expect(image({ url: 42 }).valid).toBe(false);
  });
});

describe("repeat", () => {
  const list = (repeat: unknown, rowProps: Record<string, unknown> = { content: { $item: "title" } }) =>
    screen(
      {
        root: { type: "List", props: {}, repeat, children: ["row"] },
        row: { type: "Text", props: rowProps, children: [] },
      },
      { todos: [{ id: "a", title: "A" }] },
    );

  it("is part of the screen grammar: item scopes validate and survive catalog.validate", () => {
    const spec = list({ statePath: "/todos", key: "id" }, {
      content: { $template: "${title} #${/count}" },
    });
    expect(validate(spec)).toEqual({ valid: true, issues: [] });
    const field = list({ statePath: "/todos", key: "id" });
    field.elements.row = {
      type: "TextField",
      props: { label: { $item: "title" }, value: { $bindItem: "title" } },
      children: [],
    };
    expect(validate(field)).toEqual({ valid: true, issues: [] });
    const parsed = screenCatalog.validate(spec);
    expect(parsed.success).toBe(true);
    expect((parsed.data as { elements: Record<string, { repeat?: unknown }> }).elements.root?.repeat).toEqual({
      statePath: "/todos",
      key: "id",
    });
  });

  it("is described in the exported JSON Schema as the prompt teaches it", () => {
    const repeat = (screenCatalog.jsonSchema() as Record<string, any>).properties.elements.additionalProperties.properties.repeat;
    expect(repeat).toEqual({
      type: "object",
      properties: {
        statePath: {
          anyOf: [
            { type: "string" },
            { type: "object", properties: { $item: { type: "string" } }, required: ["$item"], additionalProperties: false },
          ],
        },
        key: { type: "string" },
      },
      required: ["statePath"],
      additionalProperties: false,
    });
    const elementRequired = (screenCatalog.jsonSchema() as Record<string, any>).properties.elements.additionalProperties.required;
    expect(elementRequired).not.toContain("repeat");
  });

  it("reports a malformed repeat", () => {
    for (const repeat of [{ statePath: 3 }, { key: "id" }, "todos", { statePath: "/todos", key: 1 }]) {
      expect(validate(list(repeat)).issues.map((i) => i.code), JSON.stringify(repeat)).toContain("invalid_repeat");
    }
  });

  it("reports a repeat path whose index token is not canonical", () => {
    for (const statePath of ["/groups/01/rows", "/groups/1st/rows", { $item: "rows/ 1" }, "/groups/-1/rows"]) {
      expect(validate(list({ statePath })).issues.map((i) => i.code), JSON.stringify(statePath)).toContain("invalid_repeat");
    }
    for (const statePath of ["/groups/0/rows", "/groups/10/rows", "/todos", { $item: "rows" }, "/a/-/b"]) {
      expect(validate(list({ statePath })).issues.map((i) => i.code), JSON.stringify(statePath)).not.toContain("invalid_repeat");
    }
  });

  it("is not part of the forms grammar", () => {
    const spec = {
      root: "form",
      elements: {
        form: { type: "Form", props: {}, repeat: { statePath: "/todos" }, children: ["t"] },
        t: { type: "Text", props: { content: { $item: "title" } }, children: [] },
      },
      state: { todos: [] },
    };
    const codes = validateSpecForCatalog(catalog, spec).issues.map((i) => i.code);
    expect(codes).toContain("unsupported_expression");
    expect(catalog.jsonSchema()).not.toHaveProperty(
      "properties.elements.additionalProperties.properties.repeat",
    );
  });

  it("collections declare their events and the List selection binding", () => {
    expect(screenComponentDefinitions.List.events).toEqual([
      "press", "longPress", "delete", "refresh", "endReached", "appear", "disappear",
    ]);
    for (const name of ["LazyVStack", "LazyHStack", "LazyVGrid"] as const) {
      expect(screenComponentDefinitions[name].events).toEqual(["endReached", "appear", "disappear"]);
    }
    expect(screenBindableProps.List).toEqual(["selection"]);
  });
});

describe("style modifiers", () => {
  const text = (props: Record<string, unknown>) =>
    validate(screen({ root: { type: "Text", props: { content: "x", ...props }, children: [] } }));

  it("accept tokens, edge padding, frames and expressions", () => {
    for (const props of [
      { padding: "md", background: "surface", cornerRadius: "full", foreground: "danger" },
      { padding: { horizontal: "lg", top: "xs" } },
      { frame: { maxWidth: "fill", minHeight: 44, alignment: "topLeading" } },
      { opacity: 0.5, accessibilityLabel: "Total", accessibilityHidden: false },
      { background: { $cond: { $state: "/ok" }, $then: "success", $else: "danger" } },
      { padding: null, frame: null },
    ]) {
      expect(text(props).issues, JSON.stringify(props)).toEqual([]);
    }
  });

  it("reject free-form values", () => {
    for (const props of [
      { padding: 12 },
      { padding: { horizontal: 12 } },
      { background: "#ff0000" },
      { foreground: "red" },
      { cornerRadius: 8 },
      { frame: { maxWidth: "infinity" } },
      { frame: { width: "fill" } },
      { opacity: 2 },
    ]) {
      const result = text(props);
      expect(result.issues.length, JSON.stringify(props)).toBeGreaterThan(0);
    }
  });

  it("accept borders, shadows, fixed sizes, aspect ratios and offsets", () => {
    for (const props of [
      { border: "secondary" },
      { border: "separator", background: "surface" },
      { border: { width: { $state: "/ui/borderWidth" } } },
      { border: { color: { $state: "/ui/tone" }, width: "thick" } },
      { border: { color: { $cond: { $state: "/ok" }, $then: "success", $else: "danger" } } },
      { aspectRatio: { ratio: { $state: "/photo/ratio" } } },
      { aspectRatio: { ratio: { $state: "/photo/ratio" }, contentMode: "fill" } },
      { offset: { x: { $state: "/ui/dx" } } },
      { padding: { horizontal: { $state: "/ui/inset" } } },
      { animation: { duration: { $state: "/ui/duration" } } },
      { border: { color: "accent", width: "thick" } },
      { border: { width: 1.5 } },
      { border: { color: "danger" }, cornerRadius: "full" },
      { shadow: "none" },
      { shadow: "md", cornerRadius: "lg", background: "surface" },
      { frame: { width: 64, height: 64 } },
      { frame: { width: 0, minHeight: 20, maxHeight: "fill" } },
      { aspectRatio: 1 },
      { aspectRatio: 1.78 },
      { aspectRatio: { ratio: 0.75, contentMode: "fill" } },
      { offset: { x: 4, y: -8 } },
      { offset: { y: "sm" } },
      { border: null, shadow: null, aspectRatio: null, offset: null },
      { shadow: { $cond: { $state: "/raised" }, $then: "lg", $else: "none" } },
    ]) {
      expect(text(props).issues, JSON.stringify(props)).toEqual([]);
    }
  });

  it("report invalid literals next to expression members at the member's path", () => {
    for (const [props, path] of [
      [{ border: { width: { $state: "/w" }, color: "red" } }, "/elements/root/props/border/color"],
      [{ border: { color: { $state: "/c" }, width: 99 } }, "/elements/root/props/border/width"],
      [{ aspectRatio: { ratio: { $state: "/r" }, contentMode: "stretch" } }, "/elements/root/props/aspectRatio/contentMode"],
      [{ offset: { x: { $state: "/x" }, y: 5000 } }, "/elements/root/props/offset/y"],
    ] as const) {
      const result = text(props);
      expect(result.valid, JSON.stringify(props)).toBe(false);
      expect(result.issues.map((i) => i.path), JSON.stringify(props)).toEqual([path]);
    }
  });

  it("reject unknown border, shadow and ratio values and out-of-range sizes", () => {
    for (const props of [
      { border: "red" },
      { border: "#ccc" },
      { border: { color: "grey" } },
      { border: { width: "hairline" } },
      { border: { width: 21 } },
      { border: { width: -1 } },
      { border: { color: "accent", style: "dashed" } },
      { border: 1 },
      { shadow: "xl" },
      { shadow: true },
      { shadow: { radius: 4 } },
      { frame: { width: -1 } },
      { frame: { height: 10_001 } },
      { aspectRatio: 0 },
      { aspectRatio: 20 },
      { aspectRatio: "16:9" },
      { aspectRatio: { contentMode: "fill" } },
      { aspectRatio: { ratio: 1, contentMode: "stretch" } },
      { offset: 4 },
      { offset: { x: 5000 } },
      { offset: { x: "huge" } },
      { offset: { z: 1 } },
    ]) {
      expect(text(props).valid, JSON.stringify(props)).toBe(false);
    }
  });

  it("accept animation curves, timed curves and transitions", () => {
    for (const props of [
      { animation: "smooth" },
      { animation: "none" },
      { animation: { curve: "snappy", duration: 0.3 } },
      { animation: { duration: 2 } },
      { animation: { curve: "easeInOut" } },
      { transition: "moveTop" },
      { transition: "scale", animation: "bouncy" },
      { contentTransition: "numericText" },
    ]) {
      expect(text(props).issues, JSON.stringify(props)).toEqual([]);
    }
  });

  it("reject unknown curves, transitions and out-of-range durations", () => {
    for (const props of [
      { animation: "wobbly" },
      { animation: 0.3 },
      { animation: { curve: "spring" } },
      { animation: { duration: 0 } },
      { animation: { duration: 5 } },
      { animation: { curve: "smooth", delay: 1 } },
      { transition: "fade" },
      { transition: { move: "top" } },
      { contentTransition: "interpolate" },
    ]) {
      const result = text(props);
      expect(result.valid, JSON.stringify(props)).toBe(false);
    }
  });

  it("are not inherited by the forms catalog", () => {
    const result = validateSpecForCatalog(catalog, {
      root: "form",
      elements: {
        form: { type: "Form", props: {}, children: ["s"] },
        s: { type: "Section", props: {}, children: ["t"] },
        t: { type: "Text", props: { content: "x", padding: "md" }, children: [] },
      },
    });
    expect(result.issues.map((i) => i.code)).toEqual(["unknown_prop"]);
  });
});

describe("screen fixtures", () => {
  for (const file of screenFixtures) {
    const spec = readJSON<Record<string, unknown>>(join(screensDir, file));

    it(`${file} validates with no issues`, () => {
      expect(validate(spec)).toEqual({ valid: true, issues: [] });
    });

    it(`${file} keeps state, on and visible through catalog.validate`, () => {
      const result = screenCatalog.validate(spec);
      expect(result.success).toBe(true);
      expect(result.data).toEqual(spec);
    });
  }

  it("dashboard.jsonl compiles to dashboard.json at any chunk size", () => {
    const text = readText(join(screensDir, "dashboard.jsonl"));
    const expected = readJSON(join(screensDir, "dashboard.json"));
    expect(compileSpecStream(text)).toEqual(expected);
    for (const size of [1, 7, 64]) {
      const compiler = createSpecStreamCompiler<Spec>({ root: "", elements: {} });
      for (const part of chunk(text, size)) compiler.push(part);
      expect(compiler.getResult()).toEqual(expected);
    }
  });

  for (const file of readdirSync(screensDir).filter((f) => f.endsWith(".jsonl")).sort()) {
    const json = join(screensDir, file.replace(/\.jsonl$/, ".json"));
    it(`${file} compiles to its final spec and every prefix validates apart from missing children`, () => {
      const text = readText(join(screensDir, file));
      const lines = text.trim().split("\n");
      const final = compileSpecStream(text);
      if (readdirSync(screensDir).includes(file.replace(/\.jsonl$/, ".json"))) {
        expect(final).toEqual(readJSON(json));
      }
      expect(validate(final)).toEqual({ valid: true, issues: [] });
      for (let n = 1; n <= lines.length; n++) {
        const spec = compileSpecStream(lines.slice(0, n).join("\n"));
        if (!spec.root || Object.keys(spec.elements ?? {}).length === 0) continue;
        for (const issue of validate(spec).issues) {
          expect(["missing_child", "missing_root"], `${file} line ${n}: ${issue.message}`).toContain(issue.code);
        }
      }
    });
  }

  it("streaming prefixes with elements only report missing children", () => {
    const lines = readText(join(screensDir, "dashboard.jsonl")).trim().split("\n");
    // Lines 1-2 are /root and /state: no elements yet.
    for (let n = 3; n <= lines.length; n++) {
      const spec = compileSpecStream(lines.slice(0, n).join("\n"));
      const codes = new Set(validate(spec).issues.map((i) => i.code));
      for (const code of codes) expect(code).toBe("missing_child");
    }
  });
});

describe("screen prompt", () => {
  const prompt = screenCatalog.prompt();

  it("lists every component and action, and describes the modifiers once", () => {
    for (const name of screenCatalog.componentNames) expect(prompt).toContain(`- ${name}: `);
    for (const name of screenCatalog.actionNames) expect(prompt).toContain(`- ${name}: `);
    for (const line of prompt.split("\n").filter((l) => /^- [A-Z]\w*: \{/.test(l))) {
      for (const modifier of styleModifierNames) {
        expect(line).not.toMatch(new RegExp(`[{,] ${modifier}\\??:`));
      }
    }
    for (const modifier of styleModifierNames) expect(prompt).toContain(`- ${modifier}?: `);
  });

  it("teaches the tokens and does not require a Form root", () => {
    expect(prompt).toContain(`Spacing tokens: ${spacingTokens.join(" | ")}`);
    expect(prompt).toContain(`Corner radius tokens: ${cornerRadiusTokens.join(" | ")}`);
    expect(prompt).toContain(`Colour tokens: ${colorTokens.join(" | ")}`);
    expect(prompt).not.toContain("The root element is always a Form");
    expect(prompt).toContain("a ScrollView whose only child is a VStack");
    expect(prompt).toContain("never put one inside a ScrollView or stack");
  });

  it("teaches repeat, item scopes, keys, lists and loading more", () => {
    expect(prompt).toContain('REPEAT (the element-level "repeat" field):');
    for (const expression of ['{ "$item": "title" }', '{ "$index": true }', '{ "$bindItem": "done" }']) {
      expect(prompt).toContain(expression);
    }
    expect(prompt).toContain('"key" names a field that is unique and stable per item');
    expect(prompt).toContain('"visible": { "$state": "/todos/0", "not": true }');
    expect(prompt).toContain("on.endReached");
    expect(prompt).toContain("Never put a List inside a ScrollView");
    expect(screenPromptExampleJsonl).toContain('"repeat":{"statePath":"/order/lines","key":"id"}');
  });

  it("teaches https-only remote images with a fallback symbol", () => {
    expect(prompt).toContain("a remote image (url, https only)");
    expect(prompt).toContain("Only https URLs load");
    expect(prompt).toContain("never invent image URLs");
    expect(prompt).not.toContain("Remote URLs are not supported");
    expect(prompt).not.toContain("cannot load URLs");
  });

  it("leaves the forms prompt without repeat", () => {
    const forms = catalog.prompt();
    expect(forms).not.toContain("repeat");
    expect(forms).not.toContain("$item");
  });

  it("numbers the schema rules followed by custom rules", () => {
    expect(screenSchema.defaultRules).toEqual(swiftUIScreenRules);
    const custom = screenCatalog.prompt({ customRules: ["Always add a title."] });
    expect(custom).toContain(`${swiftUIScreenRules.length + 1}. Always add a title.`);
    expect(custom.startsWith(prompt.split("\nRULES:")[0]!)).toBe(true);
  });

  it("supports inline mode", () => {
    const inline = screenCatalog.prompt({ mode: "inline" });
    expect(inline).toContain("```spec");
    expect(inline).toContain("If no screen is needed, reply with text only.");
    expect(inline).not.toContain("Output ONLY JSONL");
  });

  it("matches docs/system-prompt-screen.sample.txt (run `pnpm gen:prompt` after changing the prompt)", () => {
    const sample = readText(join(repoDir, "docs", "system-prompt-screen.sample.txt"));
    expect(sample).toBe(`${prompt}\n`);
  });
});
