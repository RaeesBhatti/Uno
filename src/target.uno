// Compiler-private POSIX target facts. Resolve once per build and pass the
// selected value to both LLVM emission and every Clang command.

import "posix:env"

export type Target = LinuxX64 | LinuxArm64 | MacX64 | MacArm64
export type TargetError = TargetError(message: String)

extern "rt:compiler/target" {
  function hostTriple as hostTriple(): String
}

export function resolve(): Result<Target, TargetError> {
  let triple = match env.get(name: "UNO_TARGET_TRIPLE") {
    None => hostTriple(),
    Some(value) => value,
  }
  return match triple {
    "x86_64-unknown-linux-gnu" => Ok(LinuxX64),
    "aarch64-unknown-linux-gnu" => Ok(LinuxArm64),
    "x86_64-apple-macosx14.0.0" => Ok(MacX64),
    "arm64-apple-macosx14.0.0" => Ok(MacArm64),
    _ => Err(TargetError(message: "unsupported UNO_TARGET_TRIPLE `" + triple
      + "`; supported targets: x86_64-unknown-linux-gnu, aarch64-unknown-linux-gnu, "
      + "x86_64-apple-macosx14.0.0, arm64-apple-macosx14.0.0")),
  }
}

export function triple(of: Target): String {
  return match of {
    LinuxX64 => "x86_64-unknown-linux-gnu",
    LinuxArm64 => "aarch64-unknown-linux-gnu",
    MacX64 => "x86_64-apple-macosx14.0.0",
    MacArm64 => "arm64-apple-macosx14.0.0",
  }
}

export function deadCodeLinkFlag(of: Target): String {
  return match of {
    LinuxX64 => "-Wl,--gc-sections",
    LinuxArm64 => "-Wl,--gc-sections",
    MacX64 => "-Wl,-dead_strip",
    MacArm64 => "-Wl,-dead_strip",
  }
}

/// Exact host-header adapters; Uno still owns all environment copying,
/// descriptor lifetime, and spawn policy. No handwritten runtime is linked.
export function hostAdapters(target: Target): String {
  return match target {
    LinuxX64 => linuxAdapters(),
    LinuxArm64 => linuxAdapters(),
    MacX64 => macAdapters(),
    MacArm64 => macAdapters(),
  }
}

function linuxAdapters(): String {
  return "#include <pty.h>\n#include <unistd.h>\n#include <stdlib.h>\n#include <spawn.h>\n"
    + "extern char **environ;\n"
    + "static char **uno_host_environment(void) { return environ; }\n"
    + "static char *uno_host_executable_path(void) { return realpath(\"/proc/self/exe\", NULL); }\n"
    + "static int uno_host_configure_spawn_closing(posix_spawn_file_actions_t *actions, posix_spawnattr_t *attributes) {\n"
    + "  (void)attributes;\n"
    + "  return posix_spawn_file_actions_addclosefrom_np(actions, STDERR_FILENO + 1);\n}\n\n"
}

function macAdapters(): String {
  return "#include <util.h>\n#include <crt_externs.h>\n#include <mach-o/dyld.h>\n#include <stdlib.h>\n#include <spawn.h>\n"
    + "static char **uno_host_environment(void) { return *_NSGetEnviron(); }\n"
    + "static char *uno_host_executable_path(void) {\n"
    + "  uint32_t size = 0;\n"
    + "  if (_NSGetExecutablePath(NULL, &size) != -1 || size == 0) { errno = EINVAL; return NULL; }\n"
    + "  char *buffer = malloc(size);\n"
    + "  if (buffer == NULL) return NULL;\n"
    + "  if (_NSGetExecutablePath(buffer, &size) != 0) { free(buffer); errno = ENAMETOOLONG; return NULL; }\n"
    + "  char *resolved = realpath(buffer, NULL);\n"
    + "  int saved_errno = errno;\n"
    + "  free(buffer);\n"
    + "  errno = saved_errno;\n"
    + "  return resolved;\n}\n"
    + "static int uno_host_configure_spawn_closing(posix_spawn_file_actions_t *actions, posix_spawnattr_t *attributes) {\n"
    + "  (void)actions;\n"
    + "  short flags;\n"
    + "  int code = posix_spawnattr_getflags(attributes, &flags);\n"
    + "  if (code != 0) return code;\n"
    + "  return posix_spawnattr_setflags(attributes, (short)(flags | POSIX_SPAWN_CLOEXEC_DEFAULT));\n}\n\n"
}

/// This adapter is compiled for the output architecture. A compiler rebuilt
/// on another supported host therefore selects that host for its next build.
export function compilerHostAdapter(): String {
  return "UnoVal uno_v_str(const char *, int64_t);\n"
    + "UnoVal uno_compiler_host_target(void) {\n"
    + "#if defined(__linux__) && defined(__x86_64__)\n"
    + "  static const char triple[] = \"x86_64-unknown-linux-gnu\";\n"
    + "#elif defined(__linux__) && defined(__aarch64__)\n"
    + "  static const char triple[] = \"aarch64-unknown-linux-gnu\";\n"
    + "#elif defined(__APPLE__) && defined(__x86_64__)\n"
    + "  static const char triple[] = \"x86_64-apple-macosx14.0.0\";\n"
    + "#elif defined(__APPLE__) && defined(__aarch64__)\n"
    + "  static const char triple[] = \"arm64-apple-macosx14.0.0\";\n"
    + "#else\n#error \"unsupported Uno compiler host\"\n#endif\n"
    + "  return uno_v_str(triple, (int64_t)(sizeof(triple) - 1));\n}\n\n"
}
