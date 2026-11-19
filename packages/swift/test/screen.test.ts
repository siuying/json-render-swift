import { readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { z } from "zod";
import { compileSpecStream, createSpecStreamCompiler } from "@json-render/core";
import type { Spec } from "@json-render/core";
import {
  catalog,
  colorTokens,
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
const hostActions = ["signOut"];

const NEW_COMPONENTS = [
  "ScrollView",
  "ZStack",
  "Grid",
  "GridRow",
  "Spacer",
  "Card",
  "DisclosureGroup",
  "Markdown",
  "Label",
  "Icon",
  "Image",
  "Badge",
  "ProgressView",
];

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
    expect(screenCatalog.actionNames).toEqual(catalog.actionNames);
  });

  it("composes the forms definitions: same props apart from the documented screen additions", () => {
    const modifiers = new Set<string>(styleModifierNames);
    const forms = Object.fromEntries(
      componentContracts(componentDefinitions, {}).map((c) => [c.name, c]),
    );
    const screens = componentContracts(screenComponentDefinitions, {}, modifiers);
    const changed: Record<string, string[]> = {
      Text: ["weight", "alignment", "lineLimit", "-color"],
      Button: ["fullWidth"],
    };
    for (const contract of screens) {
      const form = forms[contract.name];
      if (!form) continue;
      const formKeys = form.props.map((p) => p.name);
      const keys = contract.props.map((p) => p.name);
      const added = keys.filter((k) => !formKeys.includes(k));
      const removed = formKeys.filter((k) => !keys.includes(k)).map((k) => `-${k}`);
      expect([...added, ...removed], contract.name).toEqual(changed[contract.name] ?? []);
      expect(contract.events, contract.name).toEqual(form.events);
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
      expect(result.issues, name).toEqual([]);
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
      { frame: { width: 100 } },
      { opacity: 2 },
    ]) {
      const result = text(props);
      expect(result.issues.length, JSON.stringify(props)).toBeGreaterThan(0);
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

  it("does not teach repeat or item scopes, or remote images", () => {
    expect(prompt).not.toContain("repeat");
    expect(prompt).not.toContain("$item");
    expect(prompt).toContain("Remote URLs are not supported");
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
