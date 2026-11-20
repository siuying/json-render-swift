# Documentation site

The json-render for Swift docs, built with [Astro](https://astro.build) and
[Starlight](https://starlight.astro.build). Pages are MDX files in `src/content/docs/`; the sidebar
is defined in `astro.config.mjs`.

## Commands

Run from the repository root:

```sh
pnpm docs:dev       # dev server with live reload
pnpm docs:build     # static site in apps/docs/dist
pnpm docs:preview   # serve the built site
```

`pnpm --filter "@json-render/swift-docs..." build` builds only this package, which is all the build
needs. It runs no Swift or Xcode steps.

## What the build reads from the repository

The site doesn't copy content that lives elsewhere in the repo. It reads it at build time:

| Input | Used by |
|---|---|
| `packages/swift/src/catalog.ts`, `screen-*.ts`, `charts.ts`, `pdf.ts`, `pdf-forms.ts` | The component reference entries, catalog overview, action, check and style tables (`src/lib/catalog.ts`, `ComponentTable`, `CatalogOverview`, `ActionTable`, `CheckTable`, `StyleTable`) |
| `fixtures/specs/*`, `fixtures/screens/*.json(l)`, `fixtures/pdf/*.json(l)` | Spec and stream excerpts (`RepoFile`) |
| `docs/system-prompt*.sample.txt` | Prompt excerpts (`RepoFile`) |
| `docs/screenshots/*.png`, `docs/screenshots/screens/*.png`, `docs/screenshots/pdf/*.png` | Demo-app, screen fixture and PDF page images (`Screenshot`), optimised at build time |

`CatalogOverview` groups every component of a catalog; the build fails if a component is missing from
the groups in `src/lib/catalog.ts`, so the overview can't drift from the catalog.

Regenerate those inputs where they're produced (for example `pnpm --filter @json-render/swift gen:prompt`),
then rebuild the site.

## Checked examples

Every fenced `json` block in the pages is checked by `packages/swift/test/docs-examples.test.ts`, which
runs in `pnpm test`: it must parse, and spec-shaped examples (whole specs, element excerpts, action
bindings, JSONL patches) must validate against the catalog of the page (`pdf/**`: PDF, `screens/**`:
screen, everything else: forms). Put an MDX comment on the line before a fence to change that:

```mdx
{/* spec-check: catalog=swiftui-screen */}
{/* spec-check: skip (why) */}
```

## Base path and links

The site is built with `base: "/json-render-swift"`, so it is served from `/json-render-swift/`.
Internal links in MDX carry the prefix:

```md
[Specs](/json-render-swift/specs/)
<LinkCard title="Quick Start" href="/json-render-swift/quick-start/" />
```

`starlight-links-validator` checks every internal link and heading anchor during `pnpm docs:build`,
and the build fails on a link without the prefix or an anchor that doesn't exist. Components that
build URLs use `import.meta.env.BASE_URL`.

## Diagrams

Write flow, sequence, state and architecture diagrams as Mermaid code blocks:

````md
```mermaid
flowchart LR
    Spec --> PDFRenderer --> PDF
```
````

`astro-mermaid` renders them in the browser and follows the light/dark theme. File trees can stay as
`<FileTree>` or plain code blocks.
