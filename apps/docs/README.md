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
| The catalogs `packages/swift/src/index.ts` exports (`catalog`, `screenCatalog`, `pdfCatalog`), and `catalog.ts`, `screen-*.ts`, `charts.ts`, `pdf-forms.ts` | The component reference entries, catalog overview, action, check and style tables (`src/lib/catalog.ts`, `ComponentTable`, `CatalogOverview`, `ActionTable`, `CheckTable`, `StyleTable`) |
| `fixtures/specs/*`, `fixtures/screens/*.json(l)`, `fixtures/pdf/*.json(l)` | Spec and stream excerpts (`RepoFile`, `src/lib/repo-file.ts`) |
| `docs/system-prompt*.sample.txt` | Prompt excerpts (`RepoFile`) |
| `docs/screenshots/*.png`, `docs/screenshots/screens/*.png`, `docs/screenshots/pdf/*.png` | Demo-app, screen fixture and PDF page images (`Screenshot`), optimised at build time |

Each component table is built from the definition of the catalog it documents, as that catalog holds
it. The forms reference (`catalog.mdx`) also documents the components the screen and PDF catalogs
share with it (`sharedWithForms` in `src/lib/catalog.ts`: `Form`, `Section`, the inputs and the
charts): such an entry lists the catalogs it covers, their events and their binding expressions, and
the build fails if a sharing catalog's props, children or bindable props differ from the forms ones.
The two-way column shows `$bindState`, plus `$bindItem` where the screen catalog binds the prop (inside
a `repeat` item). `CatalogOverview` groups every component of a catalog and links it to the entry that
documents it for that catalog; the build fails if a component is missing from the groups.
`packages/swift/test/docs-catalog.test.ts` checks the entries against the catalogs, and that every
link to an entry lands on a heading followed by that entry's `ComponentTable`.

Regenerate those inputs where they're produced (for example `pnpm --filter @json-render/swift gen:prompt`),
then rebuild the site.

## Checked examples

`packages/swift/test/docs-examples.test.ts`, which runs in `pnpm test`, checks every JSON example the
site shows: fenced `json` blocks, the example element of each `ComponentTable` entry, every file and
excerpt a `RepoFile` embeds, and JSON string literals in `swift` blocks. Each must parse and be of a
recognised kind (a spec, an elements excerpt, an element, element fields, props, an action binding,
a check, JSONL patches, state, a navigation path entry); a value of no kind fails. Each is validated
against the catalog of the page (`pdf/**`: PDF, `screens/**`: screen, everything else: forms), and
warnings fail too. JSONL patches are applied with core's stream compiler, and a line that doesn't
take effect fails. An excerpt must resolve the stacks, routes and tabs it names, or declare the spec
it comes from with `context=`. `packages/swift/test/docs-check.ts` documents the rules.

Options go in an MDX comment on the line before a fence, or in the `annotations` table of the test:

```mdx
{/* spec-check: catalog=swiftui-screen */}
{/* spec-check: kind=data (an HTTP request body) */}
{/* spec-check: base=fixtures/specs/registration.json */}
{/* spec-check: context=fixtures/screens/drilldown.json */}
{/* spec-check: warnings (the page explains them) */}
{/* spec-check: skip (why) */}
```

`skip` still parses the block and checks its structure; it only skips catalog validation (for
example, a host component the catalog doesn't have).

## Wording

`packages/swift/test/docs-wording.test.ts`, also part of `pnpm test`, reads the site content, every `README.md` in the repository and the Swift doc comments, and fails on a comparison with another library or renderer. The pages describe what the package does. A legitimate mention (naming where a definition comes from) goes in the test's `ALLOWED` list with its reason.

## Base path and links

The site is built with `base: "/json-render-swift"`, so it is served from `/json-render-swift/`.
Internal links in MDX carry the prefix:

```md
[Specs](/json-render-swift/specs/)
<LinkCard title="Quick Start" href="/json-render-swift/quick-start/" />
```

`starlight-links-validator` checks every internal link and heading anchor written in Markdown during
`pnpm docs:build`, and the build fails on a link without the prefix or an anchor that doesn't exist.
Links that components generate carry the prefix too (`docsBase` in `src/lib/catalog.ts`); after the
build, `scripts/check-anchors.mjs` checks every internal link with a fragment in `dist/`, generated
ones included, and fails the build when the page or the anchor is missing.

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
