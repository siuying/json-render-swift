import { describe, expect, it } from "vitest";
import { screenCatalog, screenComponentDefinitions, swiftUIScreenRules, validateSpecForCatalog } from "../src/index";

const web = (props: Record<string, unknown>) =>
  validateSpecForCatalog(screenCatalog, { root: "root", elements: { root: { type: "WebView", props, children: [] } }, state: { notes: "<p>Hi</p>" } });
const found = (props: Record<string, unknown>) => web(props).issues.map((i) => [i.severity, i.code, i.path]);

describe("WebView", () => {
  it("is a display component with url, html and height", () => {
    expect(Object.keys(screenComponentDefinitions.WebView.props.shape).slice(0, 3)).toEqual(["url", "html", "height"]);
  });

  it("accepts an https url, html, expressions and a height", () => {
    for (const props of [
      { url: "https://example.com/notes" },
      { html: "<h3>Parking</h3><p>Free after 6 pm</p>", height: 160 },
      { html: { $state: "/notes" } },
    ]) {
      expect(found(props), JSON.stringify(props)).toEqual([]);
    }
  });

  it("needs exactly one of url and html", () => {
    expect(found({})).toEqual([["error", "props", "/elements/root/props"]]);
    expect(found({ url: "https://example.com", html: "<p>x</p>" })).toEqual([["error", "props", "/elements/root/props"]]);
  });

  it("warns on a url that is not https and on scripts in html", () => {
    for (const url of ["http://example.com", "file:///etc/passwd", "javascript:alert(1)", "/notes"]) {
      expect(found({ url }), url).toEqual([["warning", "props", "/elements/root/props/url"]]);
    }
    expect(found({ html: "<p>x</p><SCRIPT>alert(1)</SCRIPT>" })).toEqual([["warning", "props", "/elements/root/props/html"]]);
    expect(web({ html: "<script>x()</script>" }).issues[0]!.message).toContain("never run");
  });

  it("bounds html in bytes and height in points", () => {
    expect(found({ html: "a".repeat(100_000) })).toEqual([]);
    expect(found({ html: "é".repeat(50_001) })).toEqual([["error", "props", "/elements/root/props/html"]]);
    expect(web({ html: "<p>x</p>", height: 10 }).valid).toBe(false);
    expect(web({ html: "<p>x</p>", height: 5000 }).valid).toBe(false);
  });

  it("has a prompt rule that keeps it rare and URLs real", () => {
    const rule = swiftUIScreenRules.find((r) => r.startsWith("WebView"));
    expect(rule).toContain("never invent a URL");
    expect(rule).toContain("rarely");
  });
});
