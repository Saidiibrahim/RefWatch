import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const api = fileURLToPath(new URL("../", import.meta.url));
const compiler = fileURLToPath(new URL("../node_modules/.bin/tsc", import.meta.url));
const files = execFileSync(compiler, ["-p", "tsconfig.shared.json", "--listFilesOnly"], {
  cwd: api,
  encoding: "utf8",
}).trim().split(/\r?\n/).map((path) => relative(api, path));

assert(files.includes("src/app.ts"), "The portable typecheck must compile the application");
assert(files.includes("integration/hosts/node.ts"), "The portable typecheck must compile the Node host");
const forbiddenImports = files.filter((file) =>
  file === "src/index.ts" ||
  file === "src/runtime/worker.ts" ||
  file === "worker-configuration.d.ts" ||
  file.startsWith("node_modules/@cloudflare/") ||
  file.startsWith("node_modules/miniflare/") ||
  file.startsWith("node_modules/wrangler/"),
);
assert.deepEqual(forbiddenImports, [], "The portable app depends on Worker implementation files");

for (const file of files.filter((path) => path.startsWith("src/"))) {
  const text = readFileSync(resolve(api, file), "utf8");
  assert(!/\bprocess\s*(?:\.\s*env|\[\s*['"]env['"]\s*\])/.test(text), "Host environment used in " + file);
}
console.log("Shared routes and the Node host compile without Worker types or bindings");
