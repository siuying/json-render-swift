/**
 * The docs example checker (test/docs-check.ts) on synthetic examples: each malformed example
 * here is one the checker used to let through, and must fail.
 */
import { describe, expect, it } from "vitest";
import { exampleElementCode } from "../../../apps/docs/src/lib/catalog";
import { repoFileView } from "../../../apps/docs/src/lib/repo-file";
import {
  applyPatches,
  type CatalogName,
  checkExample,
  checkRepoFile,
  classify,
  noDirective,
  parseDirective,
  type RepoReader,
  swiftJsonLiterals,
} from "./docs-check";

const check = (code: string, catalog: CatalogName = "swiftui", directive = "", read?: RepoReader) =>
  checkExample({ source: "test", code, catalog, directive: directive ? parseDirective(directive) : noDirective }, read);

const files =
  (contents: Record<string, unknown>): RepoReader =>
  (path) => {
    if (!(path in contents)) throw new Error(`no file ${path}`);
    const content = contents[path];
    return typeof content === "string" ? content : JSON.stringify(content);
  };

const text = (content: string) => ({ type: "Text", props: { content }, children: [] });

const drilldown = {
  root: "stack",
  elements: {
    stack: { type: "NavigationStack", props: { path: { $bindState: "/nav/path" } }, children: ["list", "task"] },
    list: { type: "VStack", props: {}, children: ["open"] },
    open: {
      type: "Button",
      props: { label: "Open" },
      on: { press: { action: "push", params: { stack: "stack", route: "task" } } },
      children: [],
    },
    task: { type: "NavigationDestination", props: { route: "task" }, children: [] },
  },
  state: { nav: { path: [] } },
};

describe("docs example checker: formerly missed examples fail", () => {
  it("(a) an unknown JSONL op", () => {
    const failures = check(['{"op":"add","path":"/root","value":"t"}', '{"op":"insert","path":"/elements/t","value":{}}'].join("\n"));
    expect(failures).toContain('patch line 2: unknown op "insert" (core ignores it)');
  });

  it("(b) an action with a non-string name", () => {
    expect(check('{ "action": 42, "params": {} }')).toContain("binding: /on/press/action: must be an action name (a string)");
    expect(check('"onSuccess": { "action": ["setState"] }')).toContain("binding-fields: /on/press/onSuccess/action: must be an action name (a string)");
  });

  it("(c) a spec whose elements is an array", () => {
    expect(check('{ "root": "a", "elements": [] }')).toContain("spec: /elements: must be an object of elements");
  });

  it("(d) a named-navigation error inside an excerpt", () => {
    const excerpt = {
      elements: {
        stack: { type: "NavigationStack", props: { path: { $bindState: "/nav/path" } }, children: ["home", "task"] },
        task: { type: "NavigationDestination", props: { route: "task" }, children: [] },
        open: { type: "Button", props: { label: "Open" }, on: { press: { action: "push", params: { stack: "stack", route: "tsak" } } }, children: [] },
      },
    };
    const failures = check(JSON.stringify(excerpt), "swiftui-screen");
    expect(failures.some((f) => f.includes('error navigation') && f.includes('no NavigationDestination of "stack" declares route "tsak"'))).toBe(true);
  });

  it("(d) an excerpt naming a target it doesn't show fails unless it declares a context", () => {
    const binding = '{ "action": "push", "params": { "stack": "stack", "route": "task" } }';
    expect(check(binding, "swiftui-screen").some((f) => f.includes('"stack" is not a NavigationStack element'))).toBe(true);
    const read = files({ "drilldown.json": drilldown });
    expect(check(binding, "swiftui-screen", "context=drilldown.json", read)).toEqual([]);
    const wrongRoute = '{ "action": "push", "params": { "stack": "stack", "route": "nope" } }';
    expect(check(wrongRoute, "swiftui-screen", "context=drilldown.json", read).some((f) => f.includes('declares route "nope"'))).toBe(true);
  });

  it("(e) a malformed example ComponentTable generates", () => {
    const code = exampleElementCode({ name: "Text", example: { content: 5, style: "huge" } });
    expect(code).toBeDefined();
    const failures = checkExample({ source: "test", code: code!, catalog: "swiftui", directive: { ...noDirective, kind: "element" } });
    expect(failures.some((f) => f.includes("/elements/example/props/content"))).toBe(true);
    expect(failures.some((f) => f.includes("/elements/example/props/style"))).toBe(true);
  });

  it("(f) a malformed file RepoFile embeds, whole or as an excerpt", () => {
    const path = "fixtures/screens/broken.json";
    const broken = structuredClone(drilldown) as typeof drilldown & { elements: Record<string, unknown> };
    broken.elements.open = { ...drilldown.elements.open, on: { press: { action: "push", params: { stack: "stack", route: "nope" } } } };
    const raw = JSON.stringify(broken);
    const whole = checkRepoFile("test", path, raw, repoFileView(path, raw), files({}));
    expect(whole.some((f) => f.includes('declares route "nope"'))).toBe(true);
    const missing = repoFileView(path, JSON.stringify({ ...drilldown, elements: { ...drilldown.elements, list: { type: "VStack", props: {}, children: 3 } } }), {
      elements: ["list"],
    });
    expect(checkRepoFile("test", path, JSON.stringify({ ...drilldown, elements: { ...drilldown.elements, list: { type: "VStack", props: {}, children: 3 } } }), missing, files({}))).toContain(
      `${path}: spec: /elements/list/children: must be an array of element keys (strings)`,
    );
    const stream = "fixtures/screens/broken.jsonl";
    const lines = '{"op":"add","path":"/root","value":"a"}\n{"op":"add","path":"/elements/a","value":{"type":"VStack","props":{},"children":["b"]}}\n';
    expect(checkRepoFile("test", stream, lines, repoFileView(stream, lines), files({}))).toContain(
      `${stream}: the stream doesn't build a complete spec (missing b)`,
    );
  });

  it("(g) malformed JSON inside a Swift fence", () => {
    const swift = 'let spec = try Spec(jsonString: #"{"root":"form","elements":{"form":{"type":"Form","props":{},"children":[]}}"#)';
    const [literal] = swiftJsonLiterals(swift);
    expect(literal?.directive.kind).toBe("snapshot");
    const failures = checkExample({ source: "test", code: literal!.code, catalog: "swiftui", directive: literal!.directive });
    expect(failures[0]).toMatch(/^not JSON/);
  });

  it("(h) unparseable JSON in a skipped block", () => {
    expect(check('"rating": { "type": "Rating", "props": { "label": "Overall" }, }', "swiftui", "skip (a host component)")[0]).toMatch(/^not JSON/);
  });

  it("(i) a replace at a non-canonical array index, even when the item already holds the value", () => {
    const base = { root: "t", elements: { t: text("Hi") }, state: { rows: ["same", "other"] } };
    for (const path of ["/state/rows/0x", "/state/rows/01", "/state/rows/-"]) {
      const { diagnostics } = applyPatches([{ op: "replace", path, value: "same" }], base);
      expect(diagnostics.join("\n"), path).toContain(`line 1: replace: "${path.split("/").at(-1)}" in ${path} is not an array index (the parent is an array)`);
    }
    expect(applyPatches([{ op: "replace", path: "/state/rows/0", value: "same" }], base).diagnostics).toEqual([]);
    expect(applyPatches([{ op: "add", path: "/state/rows/-", value: "new" }], base).diagnostics).toEqual([]);
  });

  it("(j) a write to an object key named - passes", () => {
    const base = { root: "t", elements: { t: text("Hi") }, state: { flags: {} } };
    expect(applyPatches([{ op: "add", path: "/state/flags/-", value: true }], base).diagnostics).toEqual([]);
    const withKey = { ...base, state: { flags: { "-": false } } };
    expect(applyPatches([{ op: "replace", path: "/state/flags/-", value: true }], withKey).diagnostics).toEqual([]);
  });

  it("(k) a malformed escaped one-line Spec(jsonString:) literal", () => {
    const swift = 'let spec = try Spec(jsonString: "{\\"root\\": \\"form\\", \\"elements\\": [] }")';
    const [literal] = swiftJsonLiterals(swift);
    expect(literal?.directive.kind).toBe("snapshot");
    expect(literal?.code).toBe('{"root": "form", "elements": [] }');
    const failures = checkExample({ source: "test", code: literal!.code, catalog: "swiftui", directive: literal!.directive });
    expect(failures.length).toBeGreaterThan(0);
    const valid = 'let spec = try Spec(jsonString: "{\\"root\\":\\"t\\",\\"elements\\":{\\"t\\":{\\"type\\":\\"Text\\",\\"props\\":{\\"content\\":\\"Hi\\"},\\"children\\":[]}}}")';
    const [ok] = swiftJsonLiterals(valid);
    expect(checkExample({ source: "test", code: ok!.code, catalog: "swiftui", directive: ok!.directive })).toEqual([]);
  });

  it("(l) an escaped backslash before ( in an escaped one-line literal is no interpolation", () => {
    const swift = String.raw`let spec = try Spec(jsonString: "{\"root\":\"t\",\"elements\":{\"t\":{\"type\":\"Bogus\",\"props\":{\"content\":\"C:\\\\(x)\"},\"children\":[]}}}")`;
    const [literal] = swiftJsonLiterals(swift);
    expect(literal?.directive.kind).toBe("snapshot");
    expect(JSON.parse(literal!.code).elements.t.props.content).toBe(String.raw`C:\(x)`);
    const failures = checkExample({ source: "test", code: literal!.code, catalog: "swiftui", directive: literal!.directive });
    expect(failures.join("\n")).toMatch(/\/elements\/t\/type: Invalid option/);
    // An unescaped \( is interpolation, after an escaped backslash too: not a literal.
    expect(swiftJsonLiterals(String.raw`let spec = try Spec(jsonString: "{\"root\":\"\(name)\"}")`)).toEqual([]);
    expect(swiftJsonLiterals(String.raw`let spec = try Spec(jsonString: "{\"root\":\"\\\(name)\"}")`)).toEqual([]);
  });

  it("(m) a copy or a move to the end of an array (-) appends, as add does", () => {
    const base = { root: "t", elements: { t: text("Hi") }, state: { rows: ["a", "b"], spare: "c" } };
    const copied = applyPatches([{ op: "copy", from: "/state/spare", path: "/state/rows/-" }], base);
    expect(copied.diagnostics).toEqual([]);
    expect(copied.spec.state).toEqual({ rows: ["a", "b", "c"], spare: "c" });
    const moved = applyPatches([{ op: "move", from: "/state/spare", path: "/state/rows/-" }], base);
    expect(moved.diagnostics).toEqual([]);
    expect(moved.spec.state).toEqual({ rows: ["a", "b", "c"] });
    // `-` names no item to read from or replace.
    expect(applyPatches([{ op: "copy", from: "/state/rows/-", path: "/state/spare" }], base).diagnostics.join("\n")).toContain("is not an array index");
  });
});

describe("docs example checker: kinds", () => {
  it("fails a value of no kind unless it is marked data", () => {
    expect(check('{ "model": "gpt", "input": [] }')[0]).toMatch(/no example kind has the fields model, input/);
    expect(check('[{ "a": 1 }]')[0]).toMatch(/a JSON array is not an example kind/);
    expect(check('{ "model": "gpt", "input": [] }', "swiftui", "kind=data")).toEqual([]);
  });

  it("classifies documents and object members", () => {
    expect(classify({ root: "a", elements: {} }, "document")).toBe("spec");
    expect(classify({ op: "add", path: "/root" }, "document")).toBe("patch");
    expect(classify({ type: "Text", props: {} }, "document")).toBe("element");
    expect(classify({ type: "required", message: "x" }, "document")).toBe("check");
    expect(classify({ id: "t1", route: "task" }, "document")).toBe("path-entry");
    expect(classify({ visible: true }, "members")).toBe("element-fields");
    expect(classify({ press: [{ action: "x" }] }, "members")).toBe("on");
    expect(classify({ onError: { set: {} } }, "members")).toBe("binding-fields");
    expect(classify({ label: "x" }, "members")).toBe("props");
  });

  it("fails props no component has, and unknown element fields", () => {
    expect(check('"lable": "Email"')).toEqual(["props: no swiftui component has the props lable"]);
    expect(check('{ "type": "Text", "props": { "content": "x" }, "chidren": [] }')).toContain('element: /elements/example: unknown element field "chidren"');
  });

  it("fails unknown props and actions (warnings) unless marked warnings", () => {
    const unknownProp = '{ "type": "Text", "props": { "content": "x", "colour": "red" }, "children": [] }';
    expect(check(unknownProp).some((f) => f.includes("unknown_prop"))).toBe(true);
    expect(check(unknownProp, "swiftui", "warnings")).toEqual([]);
    expect(check('{ "action": "launchRockets" }').some((f) => f.includes("unknown_action"))).toBe(true);
  });

  it("checks follow-ups and confirm", () => {
    expect(check('{ "action": "submit", "params": { "data": {} }, "onSuccess": { "set": [] } }')).toContain(
      'binding: /on/press/onSuccess: must be { "set": { pointer: value } } or an action binding',
    );
    expect(check('{ "action": "submit", "params": { "data": {} }, "confirm": "Sure?" }')).toContain("binding: /on/press/confirm: must be an object");
  });

  it("checks skipped blocks for structure but not against the catalog", () => {
    expect(check('"rating": { "type": "Rating", "props": { "label": "Overall" }, "children": [] }', "swiftui", "skip")).toEqual([]);
    expect(check('"rating": { "type": "Rating", "props": [], "children": [] }', "swiftui", "skip")).toContain("elements: /elements/rating/props: must be an object");
  });

  it("rejects unknown directive options", () => {
    expect(() => parseDirective("skp")).toThrow(/unknown spec-check option "skp"/);
    expect(parseDirective("catalog=pdf warnings (explained on the page)")).toMatchObject({ catalog: "pdf", warnings: true });
  });
});

describe("docs example checker: JSONL patches", () => {
  const stream = (...lines: unknown[]) => lines.map((l) => (typeof l === "string" ? l : JSON.stringify(l))).join("\n");

  it("applies a complete stream and validates the spec", () => {
    expect(
      check(stream({ op: "add", path: "/root", value: "t" }, { op: "add", path: "/elements/t", value: text("Hi") })),
    ).toEqual([]);
    expect(
      check(stream({ op: "add", path: "/root", value: "t" }, { op: "add", path: "/elements/t", value: { type: "Text", props: { content: 1 }, children: [] } })).some(
        (f) => f.includes("/elements/t/props/content"),
      ),
    ).toBe(true);
  });

  it("reports patch diagnostics", () => {
    const root = { op: "add", path: "/root", value: "t" };
    const cases: [unknown, string][] = [
      ["[1, 2]", "not a JSON object, core skips it"],
      [{ path: "/x", value: 1 }, 'core skips it (a patch needs "op" and "path")'],
      [{ op: "add", path: "elements/t", value: 1 }, 'path "elements/t" is not a JSON Pointer'],
      [{ op: "add", path: "/x" }, "add needs a value"],
      [{ op: "copy", path: "/x" }, 'copy needs a "from" pointer'],
      [{ op: "replace", path: "/elements/nope", value: 1 }, "replace of /elements/nope, which doesn't exist"],
      [{ op: "remove", path: "/state/nope" }, "remove of /state/nope, which doesn't exist"],
      [{ op: "add", path: "/elements/t/children/5", value: "x" }, "core dropped the add at /elements/t/children/5"],
      [{ op: "test", path: "/root", value: "other" }, 'Test operation failed: value at "/root" does not match'],
    ];
    for (const [patch, message] of cases) {
      const { diagnostics } = applyPatches([root, { op: "add", path: "/elements/t", value: text("Hi") }, typeof patch === "string" ? JSON.parse(patch) : patch]);
      expect(diagnostics.join("\n"), JSON.stringify(patch)).toContain(`line 3: ${message}`);
    }
  });

  it("needs base= for an edit stream, and validates the edited spec", () => {
    const edit = stream({ op: "replace", path: "/elements/t/props/content", value: "Bye" });
    expect(check(edit)[0]).toMatch(/an edit stream must declare the spec it edits with base=/);
    const read = files({ "base.json": { root: "t", elements: { t: text("Hi") } } });
    expect(check(edit, "swiftui", "base=base.json", read)).toEqual([]);
    const bad = stream({ op: "replace", path: "/elements/t/props/content", value: 3 });
    expect(check(bad, "swiftui", "base=base.json", read).some((f) => f.includes("/elements/t/props/content"))).toBe(true);
  });

  it("validates a stream prefix as an excerpt rooted at root", () => {
    const prefix = stream(
      { op: "add", path: "/root", value: "form" },
      { op: "add", path: "/elements/form", value: { type: "Form", props: { title: "T" }, children: ["later"] } },
    );
    expect(check(prefix)).toEqual([]);
    expect(check(`${prefix}\n{ "type": "Text", "props": { "content": "x" }, "children": [] }`)).toEqual(["a block mixes JSON patches with other kinds"]);
  });
});

describe("docs example checker: Swift literals", () => {
  it("extracts raw and multi-line JSON string literals by call site", () => {
    const swift = [
      'let a = try Spec(jsonString: #"{ "root": "form", "elements": {} }"#)',
      'bridge.invokeMethod("systemPrompt", withArguments: [#"{"mode":"inline"}"#])',
      'let rule = #"Use { "action": "log" } for drafts."#',
      'let b = """',
      '{ "action": "setState", "params": { "statePath": "/x", "value": 1 } }',
      '"""',
      'let c = "\\(name)"',
    ].join("\n");
    const literals = swiftJsonLiterals(swift);
    expect(literals.map((l) => [l.line, l.directive.kind])).toEqual([
      [4, undefined],
      [1, "snapshot"],
      [2, "data"],
    ]);
    expect(literals.map((l) => check(l.code, "swiftui", l.directive.kind ? `kind=${l.directive.kind}` : ""))).toEqual([[], [], []]);
  });
});
