// Checks every internal link with a fragment in the built site (dist/): the page must exist and
// have an element with that id. starlight-links-validator checks the links written in Markdown;
// this also covers the links components generate (ComponentTable, CatalogOverview, ActionTable).
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const dist = fileURLToPath(new URL("../dist/", import.meta.url));
const base = "/json-render-swift/";

function htmlFiles(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return htmlFiles(path);
    return name.endsWith(".html") ? [path] : [];
  });
}

/** The page path ("catalog/") of a dist file. */
const pageOf = (file) => relative(dist, file).replace(/index\.html$/, "").replace(/\\/g, "/");

const pages = new Map();
for (const file of htmlFiles(dist)) {
  const html = readFileSync(file, "utf8");
  const ids = new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]));
  const links = [...html.matchAll(/\shref="([^"]*#[^"]*)"/g)].map((m) => m[1]);
  pages.set(pageOf(file), { ids, links });
}

const broken = [];
for (const [page, { links }] of pages) {
  for (const link of links) {
    const [path, fragment] = link.split("#", 2);
    if (!fragment || fragment === "_top") continue;
    let target;
    if (path === "") target = page;
    else if (path.startsWith(base)) target = path.slice(base.length);
    else continue; // external
    const decoded = decodeURIComponent(fragment);
    const found = pages.get(target);
    if (!found) broken.push(`${page || "/"}: ${link} (no page ${target})`);
    else if (!found.ids.has(decoded)) broken.push(`${page || "/"}: ${link} (no #${decoded} on ${target || "/"})`);
  }
}

if (broken.length > 0) {
  console.error(`Broken fragment links in dist/:\n${broken.join("\n")}`);
  process.exit(1);
}
console.log(`check-anchors: every fragment link resolves (${pages.size} pages).`);
