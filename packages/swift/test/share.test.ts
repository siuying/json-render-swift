import { describe, expect, it } from "vitest";
import { screenCatalog, screenComponentDefinitions, swiftUIScreenRules, validateSpecForCatalog } from "../src/index";
import { utf8Length, withinShareLimit } from "../src/validate";

function validate(elements: Record<string, unknown>, state: Record<string, unknown> = {}) {
  return validateSpecForCatalog(screenCatalog, { root: "root", elements, state });
}

const share = (props: Record<string, unknown>) => ({ root: { type: "ShareLink", props, children: [] } });
const found = (elements: Record<string, unknown>, state: Record<string, unknown> = {}) =>
  validate(elements, state).issues.map((i) => [i.severity, i.code, i.path]);

describe("ShareLink", () => {
  it("is a screen component without events of its own", () => {
    expect((screenComponentDefinitions.ShareLink as { events?: string[] }).events).toEqual(["appear", "disappear"]);
    expect(Object.keys(screenComponentDefinitions.ShareLink.props.shape)).toEqual(
      expect.arrayContaining(["label", "systemImage", "url", "text", "subject", "message"]),
    );
  });

  it("accepts an https url, text, expressions, a subject and a message", () => {
    for (const props of [
      { url: "https://example.com/stores/1" },
      { text: "Northside Coffee, 12 Harbour Street", subject: "Our café", message: "See you there" },
      { url: { $state: "/store/url" }, label: "Share store", systemImage: "square.and.arrow.up" },
      { text: { $template: "Meet at ${/store/name}" } },
    ]) {
      expect(found(share(props), { store: { url: "https://example.com", name: "Harbour" } }), JSON.stringify(props)).toEqual([]);
    }
  });

  it("needs exactly one of url and text", () => {
    expect(found(share({}))).toEqual([["error", "props", "/elements/root/props"]]);
    expect(found(share({ url: "https://example.com", text: "Hi" }))).toEqual([["error", "props", "/elements/root/props"]]);
    expect(validate(share({ url: { $state: "/u" }, text: { $state: "/t" } }), { u: "", t: "" }).issues[0]!.message).toContain("both");
  });

  it("warns on a literal url that is not https", () => {
    for (const url of ["http://example.com", "javascript:alert(1)", "/stores/1", "mailto:a@example.com"]) {
      expect(found(share({ url })), url).toEqual([["warning", "props", "/elements/root/props/url"]]);
    }
  });

  it("reports literal text, subject and message over their limits", () => {
    expect(found(share({ text: "a".repeat(4000) }))).toEqual([]);
    expect(found(share({ text: "a".repeat(4001) }))).toEqual([["error", "props", "/elements/root/props/text"]]);
    expect(found(share({ url: "https://example.com", subject: "s".repeat(201), message: "m".repeat(1001) }))).toEqual([
      ["error", "props", "/elements/root/props/subject"],
      ["error", "props", "/elements/root/props/message"],
    ]);
  });

  it("counts code points with a UTF-8 byte ceiling, as the Swift renderer does", () => {
    const decomposed = "e\u0301";
    expect(found(share({ text: decomposed.repeat(2000) }))).toEqual([]);
    expect(found(share({ text: decomposed.repeat(2000) + "a" }))).toEqual([["error", "props", "/elements/root/props/text"]]);
    expect(found(share({ text: "😀".repeat(3000) }))).toEqual([]);
    expect(found(share({ text: "😀".repeat(3001) }))).toEqual([["error", "props", "/elements/root/props/text"]]);
    expect(withinShareLimit("ab", 1)).toBe(false);
    for (const sample of ["a", "é", "€", "😀", "e\u0301", "\ud800"]) {
      expect(utf8Length(sample), sample).toBe(Buffer.from(sample, "utf8").length);
    }
  });

  it("is a valid ContextMenu item, but not a swipe button", () => {
    const row = (attachment: string) => ({
      root: { type: "List", props: {}, repeat: { statePath: "/stores", key: "id" }, children: ["row"] },
      row: { type: "HStack", props: {}, children: ["name", "attached"] },
      name: { type: "Text", props: { content: { $item: "name" } }, children: [] },
      attached: { type: attachment, props: {}, children: ["share"] },
      share: { type: "ShareLink", props: { url: { $item: "url" } }, children: [] },
    });
    const state = { stores: [{ id: "a", name: "Harbour", url: "https://example.com/a" }] };
    expect(found(row("ContextMenu"), state)).toEqual([]);
    const swipe = validate(row("SwipeActions"), state).issues.filter((i) => i.code === "interaction");
    expect(swipe.map((i) => [i.severity, i.path])).toEqual([["error", "/elements/attached/children/0"]]);
    expect(swipe[0]!.message).toContain("must be Button elements");
  });

  it("has a prompt rule", () => {
    expect(swiftUIScreenRules.some((rule) => rule.startsWith("Share with a ShareLink"))).toBe(true);
  });
});
