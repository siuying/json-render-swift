/**
 * What `<RepoFile>` shows for a repository file: the whole file, an `elements` excerpt, the
 * initial `state`, or the first lines. Shared by RepoFile.astro and the docs example check
 * (packages/swift/test/docs-examples.test.ts), so the check sees exactly the rendered code.
 */

export interface RepoFileOptions {
  /** Show only these elements of a spec (as an `elements` excerpt). */
  elements?: string[];
  /** Show only the spec's initial `state`. */
  stateOnly?: boolean;
  /** Show only the first N lines. */
  lines?: number;
  lang?: string;
}

export interface RepoFileView {
  code: string;
  lang: string;
  /** Whether the code is only part of the file. */
  excerpt: boolean;
}

export function repoFileView(path: string, raw: string, options: RepoFileOptions = {}): RepoFileView {
  const { elements, stateOnly, lines, lang } = options;
  let code = raw.trimEnd();
  const codeLang = lang ?? (path.endsWith(".json") || path.endsWith(".jsonl") ? "json" : "text");
  if (elements || stateOnly) {
    const spec = JSON.parse(raw) as { elements: Record<string, unknown>; state?: unknown };
    if (stateOnly) {
      code = JSON.stringify({ state: spec.state }, null, 2);
    } else {
      const picked = Object.fromEntries(
        (elements ?? []).map((key) => {
          if (!Object.hasOwn(spec.elements, key)) throw new Error(`RepoFile: ${path} has no element "${key}"`);
          return [key, spec.elements[key]];
        }),
      );
      code = JSON.stringify({ elements: picked }, null, 2);
    }
  }
  if (lines !== undefined) {
    const all = code.split("\n");
    code = all.slice(0, lines).join("\n") + (all.length > lines ? `\n…` : "");
  }
  return { code, lang: codeLang, excerpt: Boolean(elements || stateOnly || lines !== undefined) };
}
