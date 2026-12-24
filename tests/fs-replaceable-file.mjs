// `fs.readReplaceableBeneath` / `fs.replaceBeneath` source-changed contract
// (DECISIONS R-M3-12). A real native program loads a file, pauses, a real
// second process mutates the filesystem, then the program replaces: any
// difference visible at the final recheck must fail "source changed" and leave
// the mutated state untouched; an unmodified file is replaced atomically.
//
// Not claimed: a writer that changes the file after the final recheck and
// before the rename is overwritten; POSIX rename has no compare-and-swap.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { appendFile, chmod, link, lstat, mkdir, mkdtemp, readdir, readFile, rename, rm, symlink, unlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

assert.equal(process.argv.length, 4, "usage: node tests/fs-replaceable-file.mjs <uno> <library>");
const compiler = resolve(process.argv[2]);
const library = resolve(process.argv[3]);
const scratch = await mkdtemp(join(tmpdir(), "uno-fs-replaceable-"));
const environment = { ...process.env, UNO_LIB: library, UNO_STACK_SIZE: "67108864", UNO_MAX_HEAP_BYTES: "402653184" };

const program = `import "posix:io"
import "posix:env"
import "posix:fs" as fs
import "posix:path" as path
import { type Path } from "posix:path"
import { type SystemError } from "posix:system"
import "uno:bytes" as bytes

export function main(): Int {
  let argv = env.args(unused: 0)
  return match argv {
    [_, directory, name] => at(directory: directory, name: name, run: replace),
    [_, directory, name, "create"] => at(directory: directory, name: name, run: create),
    _ => 64,
  }
}

function at(directory: String, name: String, run: (root: Path, relative: Path) => Int): Int {
  return match path.fromString(value: directory) {
    Err(error) => invalid(error: error),
    Ok(root) => match path.fromString(value: name) {
      Err(error) => invalid(error: error),
      Ok(relative) => run(root: root, relative: relative),
    },
  }
}

function invalid(error: SystemError): Int {
  io.eprint(message: error.message)
  return 65
}

function create(root: Path, relative: Path): Int {
  return match fs.writeBytesBeneath(root: root, relative: relative, contents: bytes.fromUtf8(of: "NEW\\n")) {
    Ok(_) => 0,
    Err(error) => { io.eprint(message: error.message) produce 3 },
  }
}

function replace(root: Path, relative: Path): Int {
  return match fs.readReplaceableBeneath(root: root, relative: relative, maximumBytes: 1024) {
    Err(error) => {
      io.eprint(message: "load: " + error.message)
      produce 2
    },
    Ok(loaded) => {
      io.print(message: "READY")
      match io.readStdin(maximumBytes: 1) {
        Ok(_) => void,
        Err(error) => io.eprint(message: "stdin barrier: " + error.message),
      }
      produce match fs.replaceBeneath(loaded: loaded, contents: bytes.fromUtf8(of: "NEW\\n")) {
        Err(error) => {
          io.eprint(message: "replace: " + error.message)
          produce 3
        },
        Ok(_) => {
          io.print(message: "replaced")
          produce 0
        },
      }
    },
  }
}
`;
await writeFile(join(scratch, "replace.uno"), program);
const built = spawnSync(compiler, ["build", join(scratch, "replace.uno"), "--target", "posix", "--out", join(scratch, "bin")], { env: environment, encoding: "utf8", timeout: 300_000 });
assert.equal(built.status, 0, `${built.stdout}\n${built.stderr}`);
const binary = join(scratch, "bin", "replace");

// Deterministic races at the real libc boundary. The shim changes real files;
// it does not replace Uno's filesystem implementation or fake syscall success.
const interposerSource = String.raw`
#define _GNU_SOURCE
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <dlfcn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
static int mutated;
static int recording;
static void names(char *temporary, char *source, char *record) {
  const char *directory = getenv("UNO_FS_TEST_DIRECTORY");
  if (!directory) abort();
  snprintf(temporary, 4096, "%s/.uno-write-%ld-0", directory, (long)getpid());
  snprintf(source, 4096, "%s/f.txt", directory);
  snprintf(record, 4096, "%s/observed-mode", directory);
}
static int is_file(int descriptor, const char *path) {
  struct stat held, named;
  return fstat(descriptor, &held) == 0 && lstat(path, &named) == 0
    && S_ISREG(held.st_mode) && held.st_dev == named.st_dev && held.st_ino == named.st_ino;
}
static void replace_path(const char *path, const char *contents, mode_t mode) {
  char replacement[8192];
  snprintf(replacement, sizeof(replacement), "%s.attacker", path);
  int descriptor = open(replacement, O_WRONLY | O_CREAT | O_EXCL, 0600);
  if (descriptor < 0) abort();
  ssize_t (*actual_write)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
  if (actual_write(descriptor, contents, strlen(contents)) != (ssize_t)strlen(contents)
      || fchmod(descriptor, mode) != 0 || close(descriptor) != 0 || rename(replacement, path) != 0) abort();
}
#ifdef __linux__
#define observed_write write
#define observed_fsync fsync
#define observed_openat openat
#define observed_read read
#define observed_pread pread
#endif
ssize_t observed_write(int descriptor, const void *contents, size_t length) {
  ssize_t (*actual_write)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
  const char *directory = getenv("UNO_FS_TEST_DIRECTORY");
  if (directory && !recording) {
    char temporary[4096], source[4096], record[4096];
    names(temporary, source, record);
    if (is_file(descriptor, temporary)) {
      struct stat status;
      if (fstat(descriptor, &status) != 0) abort();
      recording = 1;
      int output = open(record, O_WRONLY | O_CREAT | O_EXCL, 0600);
      if (output >= 0) {
        char mode[32];
        int size = snprintf(mode, sizeof(mode), "%o\n", status.st_mode & 07777);
        if (actual_write(output, mode, (size_t)size) != size || close(output) != 0) abort();
      } else if (errno != EEXIST) abort();
      recording = 0;
    }
  }
  return actual_write(descriptor, contents, length);
}
static void substitute_loaded_source(int descriptor, ssize_t count) {
  const char *action = getenv("UNO_FS_TEST_MUTATION");
  if (action && !strcmp(action, "source-load-substitution") && !mutated && count > 0) {
    char temporary[4096], source[4096], record[4096];
    names(temporary, source, record);
    if (is_file(descriptor, source)) {
      mutated = 1;
      replace_path(source, "abc\n", 0640);
    }
  }
}
ssize_t observed_read(int descriptor, void *contents, size_t length) {
  ssize_t (*actual_read)(int, void *, size_t) = dlsym(RTLD_NEXT, "read");
  ssize_t count = actual_read(descriptor, contents, length);
  substitute_loaded_source(descriptor, count);
  return count;
}
ssize_t observed_pread(int descriptor, void *contents, size_t length, off_t offset) {
  ssize_t (*actual_pread)(int, void *, size_t, off_t) = dlsym(RTLD_NEXT, "pread");
  ssize_t count = actual_pread(descriptor, contents, length, offset);
  substitute_loaded_source(descriptor, count);
  return count;
}
int observed_fsync(int descriptor) {
  int (*actual_fsync)(int) = dlsym(RTLD_NEXT, "fsync");
  const char *action = getenv("UNO_FS_TEST_MUTATION");
  if (action && !mutated) {
    char temporary[4096], source[4096], record[4096];
    names(temporary, source, record);
    if (is_file(descriptor, temporary)) {
      mutated = 1;
      if (!strcmp(action, "temporary-substitution") || !strcmp(action, "cleanup-substitution")) {
        replace_path(temporary, "ATTACKER\n", 0600);
        if (!strcmp(action, "cleanup-substitution")) replace_path(source, "EXTERNAL\n", 0640);
      } else if (!strcmp(action, "temporary-mode")) {
        if (fchmod(descriptor, 0600) != 0) abort();
      } else if (!strcmp(action, "temporary-links")) {
        char sibling[8192];
        snprintf(sibling, sizeof(sibling), "%s.link", temporary);
        if (link(temporary, sibling) != 0) abort();
      } else if (!strcmp(action, "temporary-bytes")) {
        int output = open(temporary, O_WRONLY);
        ssize_t (*actual_write)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
        if (output < 0 || actual_write(output, "BAD\n", 4) != 4 || close(output) != 0) abort();
      }
    }
  }
  return actual_fsync(descriptor);
}
int observed_openat(int directory, const char *name, int flags, ...) {
  mode_t mode = 0;
  if (flags & O_CREAT) {
    va_list arguments;
    va_start(arguments, flags);
    mode = (mode_t)va_arg(arguments, int);
    va_end(arguments);
  }
  int (*actual_openat)(int, const char *, int, ...) = dlsym(RTLD_NEXT, "openat");
  const char *action = getenv("UNO_FS_TEST_MUTATION");
  if (action && !strcmp(action, "source-open-substitution") && !mutated && !strcmp(name, "f.txt")) {
    char temporary[4096], source[4096], record[4096], armed[4096];
    names(temporary, source, record);
    snprintf(armed, sizeof(armed), "%s/armed", getenv("UNO_FS_TEST_DIRECTORY"));
    if (access(armed, F_OK) == 0) {
      mutated = 1;
      replace_path(source, "abc\n", 0640);
    }
  }
  return flags & O_CREAT ? actual_openat(directory, name, flags, mode) : actual_openat(directory, name, flags);
}
#ifdef __APPLE__
#define INTERPOSE(replacement, original) \
  __attribute__((used)) static struct { const void *replacement; const void *original; } \
  interpose_##original __attribute__((section("__DATA,__interpose"))) = { (const void *)&replacement, (const void *)&original };
INTERPOSE(observed_write, write)
INTERPOSE(observed_fsync, fsync)
INTERPOSE(observed_openat, openat)
INTERPOSE(observed_read, read)
INTERPOSE(observed_pread, pread)
#endif
`;
const interposerFile = join(scratch, "filesystem-races.c");
const interposer = join(scratch, process.platform === "darwin" ? "filesystem-races.dylib" : "filesystem-races.so");
assert.ok(["linux", "darwin"].includes(process.platform), "filesystem race acceptance requires Linux or Darwin");
await writeFile(interposerFile, interposerSource);
const interposerBuild = spawnSync("cc", process.platform === "darwin"
  ? ["-dynamiclib", "-Wall", "-Wextra", "-Werror", interposerFile, "-o", interposer]
  : ["-shared", "-fPIC", "-Wall", "-Wextra", "-Werror", interposerFile, "-ldl", "-o", interposer],
  { encoding: "utf8", timeout: 60_000 });
assert.ifError(interposerBuild.error);
assert.equal(interposerBuild.status, 0, `${interposerBuild.stdout}\n${interposerBuild.stderr}`);
const preload = process.platform === "darwin"
  ? { DYLD_INSERT_LIBRARIES: interposer }
  : { LD_PRELOAD: interposer };

async function boundaryScenario({ name, action, mode, status, message, target, retained }) {
  const dir = join(scratch, name);
  await mkdir(dir);
  const file = join(dir, "f.txt");
  await writeFile(file, "abc\n");
  await chmod(file, mode);
  assert.equal((await lstat(file)).mode & 0o7777, mode, "test filesystem accepts exact requested mode");
  const child = spawn(binary, [dir, "f.txt"], {
    env: { ...environment, ...preload, UNO_FS_TEST_DIRECTORY: dir, UNO_FS_TEST_MUTATION: action },
    stdio: ["pipe", "pipe", "pipe"],
  });
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk) => { stdout += chunk; });
  child.stderr.on("data", (chunk) => { stderr += chunk; });
  const exited = new Promise((done, reject) => {
    child.on("error", reject);
    child.on("close", (code) => done(code));
  });
  try {
    for (let waited = 0; !stdout.includes("READY"); waited += 1) {
      assert.ok(waited < 600, `${name}: child never loaded: ${stderr}`);
      await new Promise((done) => setTimeout(done, 50));
    }
    await writeFile(join(dir, "armed"), "");
    child.stdin.end("g");
    const timeout = setTimeout(() => child.kill("SIGKILL"), 30_000);
    let code;
    try { code = await exited; } finally { clearTimeout(timeout); }
    assert.equal(code, status, `${name}: ${stdout}${stderr}`);
    if (message) assert.match(stderr, message, `${name}: ${stderr}`);
    assert.equal(await readFile(file, "utf8"), target, `${name}: destination bytes`);
    const temporaries = (await readdir(dir)).filter((entry) => /^\.uno-write-\d+-\d+$/.test(entry));
    if (retained !== null) {
      assert.equal(temporaries.length, 1, `${name}: failed temporary retained for safe inspection`);
      assert.match(stderr, /retained sibling temporary \.uno-write-\d+-\d+.*atomic identity-conditional unlink/);
      assert.equal(await readFile(join(dir, temporaries[0]), "utf8"), retained, `${name}: retained path untouched`);
    } else {
      assert.deepEqual(temporaries, []);
    }
    if (action !== "source-open-substitution") {
      const observed = Number.parseInt(await readFile(join(dir, "observed-mode"), "utf8"), 8);
      assert.equal(observed & ~0o600, 0, `${name}: temporary remains owner-only while bytes are written`);
    }
    return file;
  } finally {
    if (child.exitCode === null && child.signalCode === null) {
      child.kill("SIGKILL");
      await exited;
    }
  }
}

async function scenario({ name, mutate, status, message, expected }) {
  const dir = join(scratch, name);
  await mkdir(dir);
  const file = join(dir, "f.txt");
  await writeFile(file, "abc\n");
  await chmod(file, 0o640);
  const child = spawn(binary, [dir, "f.txt"], { env: environment, stdio: ["pipe", "pipe", "pipe"] });
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk) => { stdout += chunk; });
  child.stderr.on("data", (chunk) => { stderr += chunk; });
  const exited = new Promise((done) => child.on("close", (code) => done(code)));
  for (let waited = 0; !stdout.includes("READY"); waited += 1) {
    assert.ok(waited < 600, `${name}: child never loaded the file: ${stderr}`);
    await new Promise((done) => setTimeout(done, 50));
  }
  await mutate({ dir, file });
  child.stdin.end("g");
  const code = await exited;
  assert.equal(code, status, `${name}: ${stdout}${stderr}`);
  if (message) assert.match(stderr, message, `${name}: ${stderr}`);
  if (expected === "absent") {
    assert.deepEqual((await readdir(dir)).filter((entry) => !entry.startsWith(".uno-write-")), [], `${name}: destination must stay removed`);
  } else {
    assert.equal(await readFile(join(dir, expected.path), "utf8"), expected.contents, `${name}: final bytes`);
  }
  assert.deepEqual((await readdir(dir)).filter((entry) => entry.startsWith(".uno-write-")), [], `${name}: temporary left behind`);
  return { dir, file };
}

try {
  const unchanged = await scenario({ name: "unchanged", mutate: async () => {}, status: 0, expected: { path: "f.txt", contents: "NEW\n" } });
  assert.equal((await lstat(unchanged.file)).mode & 0o7777, 0o640, "permission bits preserved");

  await scenario({ name: "edited", mutate: async ({ file }) => writeFile(file, "abd\n"), status: 3, message: /source changed.*contents changed/, expected: { path: "f.txt", contents: "abd\n" } });
  await scenario({ name: "grown", mutate: async ({ file }) => appendFile(file, "more\n"), status: 3, message: /source changed.*contents grew/, expected: { path: "f.txt", contents: "abc\nmore\n" } });
  await scenario({ name: "removed", mutate: async ({ file }) => unlink(file), status: 3, message: /source changed.*file removed/, expected: "absent" });
  await scenario({
    name: "replaced",
    mutate: async ({ dir, file }) => { await writeFile(join(dir, "other"), "abc\n"); await chmod(join(dir, "other"), 0o640); await rename(join(dir, "other"), file); },
    status: 3, message: /source changed.*file replaced/, expected: { path: "f.txt", contents: "abc\n" },
  });
  const linked = await scenario({ name: "linked", mutate: async ({ dir, file }) => link(file, join(dir, "sibling")), status: 3, message: /source changed.*hard link added/, expected: { path: "f.txt", contents: "abc\n" } });
  assert.equal(await readFile(join(linked.dir, "sibling"), "utf8"), "abc\n");
  await scenario({ name: "chmod", mutate: async ({ file }) => chmod(file, 0o600), status: 3, message: /source changed.*permissions changed/, expected: { path: "f.txt", contents: "abc\n" } });
  await scenario({
    name: "symlinked",
    mutate: async ({ dir, file }) => { await writeFile(join(dir, "target"), "abc\n"); await unlink(file); await symlink("target", file); },
    status: 3, message: /source changed.*no longer a regular file/, expected: { path: "target", contents: "abc\n" },
  });
  // The parent directory object is swapped for a look-alike with identical bytes and mode.
  {
    const dir = join(scratch, "parent");
    await mkdir(join(dir, "sub"), { recursive: true });
    const file = join(dir, "sub", "f.txt");
    await writeFile(file, "abc\n");
    await chmod(file, 0o640);
    const child = spawn(binary, [join(dir, "sub"), "f.txt"], { env: environment, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (chunk) => { stdout += chunk; });
    child.stderr.on("data", (chunk) => { stderr += chunk; });
    const exited = new Promise((done) => child.on("close", (code) => done(code)));
    for (let waited = 0; !stdout.includes("READY"); waited += 1) {
      assert.ok(waited < 600, `parent: ${stderr}`);
      await new Promise((done) => setTimeout(done, 50));
    }
    await rename(join(dir, "sub"), join(dir, "moved"));
    await mkdir(join(dir, "sub"));
    await writeFile(join(dir, "sub", "f.txt"), "abc\n");
    await chmod(join(dir, "sub", "f.txt"), 0o640);
    child.stdin.end("g");
    assert.equal(await exited, 3, `${stdout}${stderr}`);
    assert.match(stderr, /source changed.*parent directory (replaced|moved)/);
    assert.equal(await readFile(join(dir, "sub", "f.txt"), "utf8"), "abc\n");
    assert.equal(await readFile(join(dir, "moved", "f.txt"), "utf8"), "abc\n");
  }
  // Initial load must not pair one inode's bytes with a replaced pathname.
  {
    const dir = join(scratch, "source-load-substitution");
    await mkdir(dir);
    await writeFile(join(dir, "f.txt"), "abc\n");
    await chmod(join(dir, "f.txt"), 0o640);
    const result = spawnSync(binary, [dir, "f.txt"], {
      env: { ...environment, ...preload, UNO_FS_TEST_DIRECTORY: dir, UNO_FS_TEST_MUTATION: "source-load-substitution" },
      input: "g", encoding: "utf8", timeout: 30_000,
    });
    assert.ifError(result.error);
    assert.equal(result.status, 2, `${result.stdout}${result.stderr}`);
    assert.match(result.stderr, /load: source changed.*file replaced/);
    assert.equal(result.stdout, "", "incoherent load never produces READY");
    assert.equal(await readFile(join(dir, "f.txt"), "utf8"), "abc\n");
    assert.deepEqual((await readdir(dir)).filter((entry) => entry.startsWith(".uno-write-")), []);
  }

  // New-file permissions still honor the child process's mask. Set the mask
  // once in an isolated shell, never by mutating a concurrent parent's umask.
  for (const [mask, expected] of [["022", 0o644], ["077", 0o600], ["000", 0o666]]) {
    const dir = join(scratch, `create-${mask}`);
    await mkdir(dir);
    const created = spawnSync("sh", ["-c", 'umask "$1"; exec "$2" "$3" "$4" create', "uno-fs-create", mask, binary, dir, "f.txt"],
      { env: environment, encoding: "utf8", timeout: 30_000 });
    assert.ifError(created.error);
    assert.equal(created.status, 0, `${created.stdout}${created.stderr}`);
    assert.equal(await readFile(join(dir, "f.txt"), "utf8"), "NEW\n");
    assert.equal((await lstat(join(dir, "f.txt"))).mode & 0o7777, expected);
  }

  // A real syscall boundary gives deterministic before-final-recheck races.
  // These cases fail the previous implementation: premature chmod loses special
  // bits, and the old path-only rename/cleanup accepts or removes substituted entries.
  for (const mode of [0o4755, 0o2755, 0o6755]) {
    const file = await boundaryScenario({ name: `special-${mode.toString(8)}`, action: "observe", mode,
      status: 0, target: "NEW\n", retained: null });
    assert.equal((await lstat(file)).mode & 0o7777, mode, "complete permission bits preserved after writes");
  }
  await boundaryScenario({ name: "temporary-substitution", action: "temporary-substitution", mode: 0o640,
    status: 3, message: /temporary changed.*file replaced/, target: "abc\n", retained: "ATTACKER\n" });
  await boundaryScenario({ name: "cleanup-substitution", action: "cleanup-substitution", mode: 0o640,
    status: 3, message: /source changed.*file replaced/, target: "EXTERNAL\n", retained: "ATTACKER\n" });
  await boundaryScenario({ name: "temporary-mode", action: "temporary-mode", mode: 0o640,
    status: 3, message: /temporary changed.*permissions changed/, target: "abc\n", retained: "NEW\n" });
  await boundaryScenario({ name: "temporary-links", action: "temporary-links", mode: 0o640,
    status: 3, message: /temporary changed.*hard link added/, target: "abc\n", retained: "NEW\n" });
  await boundaryScenario({ name: "temporary-bytes", action: "temporary-bytes", mode: 0o640,
    status: 3, message: /temporary changed.*contents changed/, target: "abc\n", retained: "BAD\n" });
  await boundaryScenario({ name: "source-open-substitution", action: "source-open-substitution", mode: 0o640,
    status: 3, message: /source changed.*file replaced/, target: "abc\n", retained: null });
  console.log("PASS fs replacement: source/temporary drift refused; complete modes and new-file masks preserved");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
