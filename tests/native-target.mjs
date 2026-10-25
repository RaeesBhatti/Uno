// Test the production compiler's target selection, emitted IR, linked machine,
// rejection diagnostics and native execution. No cross-system build is implied.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { access, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { constants } from "node:fs";
import { arch, platform, tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const host = {
  "linux:x64": { triple: "x86_64-unknown-linux-gnu", format: "ELF", machine: 62 },
  "linux:arm64": { triple: "aarch64-unknown-linux-gnu", format: "ELF", machine: 183 },
  "darwin:x64": { triple: "x86_64-apple-macosx14.0.0", format: "Mach-O", machine: 0x01000007 },
  "darwin:arm64": { triple: "arm64-apple-macosx14.0.0", format: "Mach-O", machine: 0x0100000c },
}[`${platform()}:${arch()}`];
assert.ok(host, `unsupported native test host: ${platform()}:${arch()}`);
assert.equal(process.argv.length, 3, "usage: node tests/native-target.mjs <compiler> | --host-triple");

if (process.argv[2] === "--host-triple") {
  process.stdout.write(`${host.triple}\n`);
} else {
  const compiler = resolve(process.argv[2]);
  const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
  await access(compiler, constants.X_OK);
  const scratch = await mkdtemp(join(tmpdir(), "uno-native-target-"));
  const environment = { ...process.env };
  delete environment.UNO_TARGET_TRIPLE;

  function build({ output, env }) {
    const result = spawnSync(compiler, ["build", join(scratch, "answer.uno"), "--target", "posix", "--out", output], {
      cwd: repository, env, encoding: "utf8", timeout: 180_000, maxBuffer: 8 * 1024 * 1024,
    });
    assert.ifError(result.error);
    assert.equal(result.signal, null, `compiler terminated by ${result.signal}:\n${result.stdout}\n${result.stderr}`);
    return result;
  }

  try {
    await writeFile(join(scratch, "answer.uno"), "export function main(): Int { return 42 }\n");
    for (const mode of ["default", "explicit"]) {
      const output = join(scratch, mode);
      const env = mode === "default" ? environment : { ...environment, UNO_TARGET_TRIPLE: host.triple };
      const built = build({ output, env });
      assert.equal(built.status, 0, `${mode} native build failed:\n${built.stdout}\n${built.stderr}`);
      const ir = await readFile(join(output, "answer.ll"), "utf8");
      assert.ok(ir.includes(`target triple = "${host.triple}"`), `${mode} IR must select ${host.triple}`);
      const executable = join(output, "answer");
      const binary = await readFile(executable);
      assert.ok(binary.length >= 64, `${mode} executable header is truncated`);
      if (host.format === "ELF") {
        assert.deepEqual(binary.subarray(0, 4), Buffer.from([0x7f, 0x45, 0x4c, 0x46]), "native output must be ELF");
        assert.equal(binary[4], 2, "native ELF must be 64-bit");
        assert.equal(binary[5], 1, "supported native ELF must be little-endian");
        assert.equal(binary.readUInt16LE(18), host.machine, `${mode} ELF machine must match host architecture`);
      } else {
        assert.equal(binary.readUInt32LE(0), 0xfeedfacf, "native output must be a little-endian 64-bit Mach-O");
        assert.equal(binary.readUInt32LE(4), host.machine, `${mode} Mach-O CPU type must match host architecture`);
      }
      const ran = spawnSync(executable, [], { cwd: scratch, env, encoding: "utf8", timeout: 10_000 });
      assert.ifError(ran.error);
      assert.equal(ran.status, 42, `${mode} native run must return 42:\n${ran.stdout}\n${ran.stderr}`);
      process.stdout.write(`PASS ${mode} target ${host.triple}, ${host.format} machine, run exit=42\n`);
    }
    for (const triple of ["", "not-a-supported-target"]) {
      const output = join(scratch, triple === "" ? "empty-target" : "unsupported-target");
      const rejected = build({ output, env: { ...environment, UNO_TARGET_TRIPLE: triple } });
      assert.equal(rejected.status, 2, `invalid triple must fail before emission:\n${rejected.stdout}\n${rejected.stderr}`);
      assert.ok(rejected.stderr.includes(`unsupported UNO_TARGET_TRIPLE \`${triple}\``),
        `invalid triple must report the target-selection error:\n${rejected.stdout}\n${rejected.stderr}`);
      await assert.rejects(access(join(output, "answer")), { code: "ENOENT" });
      await assert.rejects(access(join(output, "answer.ll")), { code: "ENOENT" });
      process.stdout.write(`PASS rejects ${triple === "" ? "empty" : "unsupported"} native target\n`);
    }
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}
