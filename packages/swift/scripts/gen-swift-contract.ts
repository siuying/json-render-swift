/**
 * Writes the native renderer contract of the TypeScript catalogs as Swift, for the Swift tests
 * (swift/JSONRender/Tests/JSONRenderSwiftUITests/Generated/CatalogContract.generated.swift).
 * The tests compare it with the contract every native component declares, so a prop, enum
 * value, event or binding added on one side only fails a test.
 *
 *   pnpm gen:contract       # regenerate
 *   pnpm check:contract     # fail when the checked-in file is stale (run by `pnpm test`)
 */
import { readFile, writeFile } from "node:fs/promises";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { swiftContractSource } from "../src/contract-swift";

const check = process.argv.includes("--check");
const repoDir = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const output = join(
  repoDir,
  "swift/JSONRender/Tests/JSONRenderSwiftUITests/Generated/CatalogContract.generated.swift",
);
const source = swiftContractSource();
const name = relative(repoDir, output);

if (check) {
  const current = await readFile(output, "utf8").catch(() => null);
  if (current !== source) {
    console.error(
      `contract: out of date: ${name}. Run \`pnpm gen:contract\` and commit the result.`,
    );
    process.exit(1);
  }
  console.log("contract: checked-in Swift contract is up to date");
} else {
  await writeFile(output, source);
  console.log(`contract: wrote ${name}`);
}
