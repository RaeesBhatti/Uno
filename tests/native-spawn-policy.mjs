// Real production builds and host processes. No spawn internals are mocked.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { closeSync, openSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

assert.equal(process.argv.length, 3, "usage: node tests/native-spawn-policy.mjs <compiler>");
const compiler = resolve(process.argv[2]);
const repository = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const scratch = await mkdtemp(join(tmpdir(), "uno-native-spawn-policy-"));
const environment = { ...process.env };

function execute(program, args, options = {}) {
  const result = spawnSync(program, args, {
    cwd: repository, env: environment, encoding: "utf8", timeout: 180_000,
    maxBuffer: 8 * 1024 * 1024, ...options,
  });
  assert.ifError(result.error);
  assert.equal(result.signal, null, `${program} terminated by ${result.signal}:\n${result.stdout}\n${result.stderr}`);
  assert.equal(result.status, 0, `${program} failed (${result.status}):\n${result.stdout}\n${result.stderr}`);
  return result;
}

async function build(source) {
  const name = source.split("/").at(-1).replace(/\.uno$/, "");
  const output = join(scratch, name);
  execute(compiler, ["build", join(repository, source), "--target", "posix", "--out", output]);
  return join(output, name);
}

try {
  const hostSource = join(scratch, "spawn_probe.c");
  const probe = join(scratch, "spawn_probe");
  await writeFile(hostSource, `
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int fail(const char *operation) {
  fprintf(stderr, "spawn policy probe: %s (errno=%d)\\n", operation, errno);
  return 90;
}

int main(int argc, char **argv) {
  if (argc == 4 && strcmp(argv[1], "launch") == 0) {
    struct sigaction ignored;
    memset(&ignored, 0, sizeof ignored);
    ignored.sa_handler = SIG_IGN;
    if (sigemptyset(&ignored.sa_mask) != 0 || sigaction(SIGUSR1, &ignored, NULL) != 0)
      return fail("ignore SIGUSR1 in parent");
    sigset_t blocked;
    if (sigemptyset(&blocked) != 0 || sigaddset(&blocked, SIGUSR2) != 0
        || sigprocmask(SIG_BLOCK, &blocked, NULL) != 0)
      return fail("block SIGUSR2 in parent");
    if (fcntl(3, F_SETFD, 0) != 0 || dup2(3, 200) != 200)
      return fail("create inheritable descriptors 3 and 200");
    if (setenv("UNO_SPAWN_POLICY_PROBE", argv[3], 1) != 0)
      return fail("set external probe path");
    execl(argv[2], argv[2], (char *)NULL);
    return fail("exec production fixture");
  }
  if (argc != 2) return fail("invalid probe arguments");
  for (int fd = 0; fd < 3; ++fd)
    if (fcntl(fd, F_GETFD) < 0) return fail("standard descriptor missing");
  const int rejected[] = {3, 200};
  for (size_t index = 0; index < sizeof rejected / sizeof rejected[0]; ++index) {
    errno = 0;
    if (fcntl(rejected[index], F_GETFD) != -1 || errno != EBADF)
      return fail("nonstandard descriptor leaked into child");
  }
  struct sigaction disposition;
  if (sigaction(SIGPIPE, NULL, &disposition) != 0 || disposition.sa_handler != SIG_DFL)
    return fail("child SIGPIPE is not default");
  if (sigaction(SIGUSR1, NULL, &disposition) != 0 || disposition.sa_handler != SIG_IGN)
    return fail("unrelated ignored disposition changed");
  sigset_t mask;
  if (sigprocmask(SIG_BLOCK, NULL, &mask) != 0 || sigismember(&mask, SIGUSR2) != 1)
    return fail("unrelated signal mask changed");
  if (strcmp(argv[1], "group") == 0 && getpgrp() != getpid())
    return fail("new process group attribute lost");
  if (strcmp(argv[1], "signal") == 0) {
    if (raise(SIGPIPE) != 0) return fail("raise SIGPIPE");
    return fail("SIGPIPE failed to terminate child");
  }
  return 0;
}
`);
  execute(environment.UNO_CLANG_BIN ?? "clang", ["-std=c11", "-D_POSIX_C_SOURCE=200809L", "-Wall", "-Wextra", "-Werror", hostSource, "-o", probe]);
  const fixture = await build("tests/build_programs/native_spawn_policy.uno");
  const inherited = openSync("/dev/null", "r");
  try {
    execute(probe, ["launch", fixture, probe], { stdio: ["pipe", "pipe", "pipe", inherited], timeout: 20_000 });
    process.stdout.write("PASS child descriptors, SIGPIPE, unrelated signals, process group, and retained parent descriptors\n");
  } finally {
    closeSync(inherited);
  }
  for (const source of ["src/corpus/posix/process_same_fd_cloexec.uno", "src/corpus/posix/terminal_pty.uno"]) {
    execute(await build(source), [], { timeout: 20_000 });
    process.stdout.write(`PASS ${source}\n`);
  }
  process.stdout.write("native spawn: closed inherited descriptors, preserved stdio/PTY/group and unrelated signals, restored child SIGPIPE default\n");
} finally {
  await rm(scratch, { recursive: true, force: true });
}
