// A read-only installed distribution must still produce user-owned, writable
// artifacts: rebuilding into the same output and removing it must work.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, copyFile, cp, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";

assert.equal(process.argv.length, 3, "usage: node tests/read-only-distribution.mjs <uno>");
const compiler = resolve(process.argv[2]);
const library = join(dirname(dirname(compiler)), "lib");
const scratch = await mkdtemp(join(tmpdir(), "uno-read-only-distribution-"));
const distribution = join(scratch, "dist");
try {
  await mkdir(join(distribution, "bin"), { recursive: true });
  await copyFile(compiler, join(distribution, "bin", "uno"));
  await chmod(join(distribution, "bin", "uno"), 0o555);
  await cp(library, join(distribution, "lib"), { recursive: true });
  assert.equal(spawnSync("chmod", ["-R", "a-w", distribution]).status, 0);
  await writeFile(join(scratch, "app.uno"), "export function main(): Int { return 0 }\n");
  const environment = { ...process.env };
  delete environment.UNO_LIB;
  for (const round of [1, 2]) {
    const built = spawnSync(join(distribution, "bin", "uno"), ["build", join(scratch, "app.uno"), "--target", "web", "--out", join(scratch, "out")], { env: environment, encoding: "utf8", timeout: 120_000 });
    assert.equal(built.status, 0, `round ${round}: ${built.stdout}${built.stderr}`);
  }
  await rm(join(scratch, "out"), { recursive: true });
  console.log("PASS read-only distribution emits writable artifacts (rebuild and removal)");
} finally {
  spawnSync("chmod", ["-R", "u+w", scratch]);
  await rm(scratch, { recursive: true, force: true });
}
