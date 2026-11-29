import { describe, expect, it } from "vitest";
import { screenCatalog, screenComponentDefinitions, swiftUIScreenRules, validateSpecForCatalog } from "../src/index";

const map = (props: Record<string, unknown>, state: Record<string, unknown> = {}, on?: unknown) =>
  validateSpecForCatalog(screenCatalog, {
    root: "root",
    elements: { root: { type: "Map", props: { latitude: 51.5, longitude: -0.12, ...props }, ...(on ? { on } : {}), children: [] } },
    state,
  });
const found = (props: Record<string, unknown>, state: Record<string, unknown> = {}) =>
  map(props, state).issues.map((i) => [i.severity, i.code, i.path]);
const marker = (latitude: unknown, longitude: unknown, extra: Record<string, unknown> = {}) => ({ latitude, longitude, ...extra });

describe("Map", () => {
  it("emits press besides the lifecycle events", () => {
    expect((screenComponentDefinitions.Map as { events?: string[] }).events).toEqual(["press", "appear", "disappear"]);
  });

  it("accepts a centre, span, literal or state markers, a style and a press reading $datum", () => {
    expect(found({ span: 0.05, style: "hybrid", interactive: true, height: 240, markers: [marker(51.5, -0.1, { title: "A", tint: "accent", systemImage: "cup.and.saucer", id: 1 })] })).toEqual([]);
    expect(found({ markers: { $state: "/stores" } }, { stores: [marker(51.5, -0.1, { name: "A", address: "x" })] })).toEqual([]);
    const pressed = map({ markers: { $state: "/stores" } }, { stores: [], ui: { picked: "" } }, {
      press: { action: "setState", params: { statePath: "/ui/picked", value: { $datum: "/id" } } },
    });
    expect(pressed.issues).toEqual([]);
  });

  it("refuses literal coordinates out of range, a bad style or tint, and over 100 literal markers", () => {
    expect(map({ latitude: 91 }).valid).toBe(false);
    expect(map({ longitude: -181 }).valid).toBe(false);
    expect(map({ markers: [marker(0, 200)] }).valid).toBe(false);
    expect(map({ markers: [marker(0, 0, { tint: "#ff0000" })] }).valid).toBe(false);
    expect(map({ style: "satellite" }).valid).toBe(false);
    expect(map({ span: 0 }).valid).toBe(false);
    expect(map({ markers: Array.from({ length: 101 }, () => marker(0, 0)) }).valid).toBe(false);
    expect(map({ markers: Array.from({ length: 100 }, () => marker(0, 0)) }).valid).toBe(true);
    expect(validateSpecForCatalog(screenCatalog, { root: "root", elements: { root: { type: "Map", props: {}, children: [] } } }).valid).toBe(false);
  });

  it("warns about seeded markers over the limit or with invalid coordinates", () => {
    const many = { stores: Array.from({ length: 120 }, () => marker(1, 1)) };
    expect(found({ markers: { $state: "/stores" } }, many)).toEqual([["warning", "props", "/elements/root/props/markers"]]);
    const bad = { stores: [marker(1, 1), marker(95, 1), marker("51.5", 1), "x"] };
    const issues = map({ markers: { $state: "/stores" } }, bad).issues;
    expect(issues.map((i) => i.severity)).toEqual(["warning"]);
    expect(issues[0]!.message).toContain("indexes 1, 2, 3");
    expect(found({ markers: { $state: "/stores" } }, { stores: { a: 1 } })).toEqual([["warning", "props", "/elements/root/props/markers"]]);
    expect(found({ markers: { $state: "/missing" } })).toEqual([]);
  });

  it("has a prompt rule that keeps places real and maps still in scroll views", () => {
    const rule = swiftUIScreenRules.find((r) => r.startsWith("Show places with a Map"));
    expect(rule).toContain("never invent coordinates");
    expect(rule).toContain('"$datum": "/id"');
  });
});
