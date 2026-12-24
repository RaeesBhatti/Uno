// Compiler-private POSIX target facts. Resolve once per build and pass the
// selected value to both LLVM emission and every Clang command.

import "posix:env"

export type Target = LinuxX64 | LinuxArm64 | MacX64 | MacArm64
export type TargetError = TargetError(message: String)

extern "rt:compiler/target" {
  function hostTriple as hostTriple(): String
}

export function resolve(): Result<Target, TargetError> {
  let triple = try match env.get(name: "UNO_TARGET_TRIPLE") {
    Err(error) => Err(TargetError(message: error.message)),
    Ok(None) => Ok(hostTriple()),
    Ok(Some(value)) => Ok(value),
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
    + "#include <stdint.h>\n#include <errno.h>\n#include <sys/epoll.h>\n"
    + "extern char **environ;\n"
    + "static char **uno_host_environment(void) { return environ; }\n"
    + "static char *uno_host_executable_path(void) { return realpath(\"/proc/self/exe\", NULL); }\n"
    + "static int uno_host_configure_spawn_closing(posix_spawn_file_actions_t *actions, posix_spawnattr_t *attributes) {\n"
    + "  (void)attributes;\n"
    + "  return posix_spawn_file_actions_addclosefrom_np(actions, STDERR_FILENO + 1);\n}\n\n"
    + "static int uno_host_reactor_open(void) { return epoll_create1(EPOLL_CLOEXEC); }\n"
    + "static int uno_host_reactor_set(int rfd, int fd, int interest_bits, int64_t token, int is_add) {\n"
    + "  struct epoll_event event = {0};\n"
    + "  if (interest_bits & 1) event.events |= EPOLLIN;\n"
    + "  if (interest_bits & 2) event.events |= EPOLLOUT;\n"
    + "  event.data.u64 = (uint64_t)token;\n"
    + "  int operation = is_add ? EPOLL_CTL_ADD : EPOLL_CTL_MOD;\n"
    + "  if (epoll_ctl(rfd, operation, fd, &event) == 0) return 0;\n"
    + "  if (!is_add && errno == ENOENT) return epoll_ctl(rfd, EPOLL_CTL_ADD, fd, &event);\n"
    + "  return -1;\n}\n"
    + "static int uno_host_reactor_del(int rfd, int fd) {\n"
    + "  if (epoll_ctl(rfd, EPOLL_CTL_DEL, fd, NULL) == 0 || errno == ENOENT || errno == EBADF) return 0;\n"
    + "  return -1;\n}\n"
    + "static int uno_host_reactor_wait(int rfd, int64_t *out_tokens, int *out_events, int max_events, int timeout_ms) {\n"
    + "  struct epoll_event events[64];\n"
    + "  if (max_events < 1 || max_events > 64) { errno = EINVAL; return -1; }\n"
    + "  int count = epoll_wait(rfd, events, max_events, timeout_ms);\n"
    + "  for (int i = 0; i < count; ++i) {\n"
    + "    out_tokens[i] = (int64_t)events[i].data.u64;\n"
    + "    out_events[i] = ((events[i].events & EPOLLIN) ? 1 : 0)\n"
    + "      | ((events[i].events & EPOLLOUT) ? 2 : 0)\n"
    + "      | ((events[i].events & EPOLLHUP) ? 4 : 0)\n"
    + "      | ((events[i].events & EPOLLERR) ? 8 : 0);\n"
    + "  }\n"
    + "  return count;\n}\n"
    + "static int uno_host_reactor_close(int rfd) { return close(rfd); }\n\n"
}

function macAdapters(): String {
  return "#include <util.h>\n#include <crt_externs.h>\n#include <mach-o/dyld.h>\n#include <stdlib.h>\n#include <spawn.h>\n"
    + "#include <stdint.h>\n#include <errno.h>\n#include <unistd.h>\n#include <fcntl.h>\n#include <time.h>\n#include <sys/event.h>\n"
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
    + "static int uno_host_reactor_open(void) {\n"
    + "  int fd = kqueue();\n"
    + "  if (fd < 0) return -1;\n"
    + "  int flags = fcntl(fd, F_GETFD);\n"
    + "  if (flags < 0 || fcntl(fd, F_SETFD, flags | FD_CLOEXEC) < 0) {\n"
    + "    int code = errno; close(fd); errno = code; return -1;\n"
    + "  }\n"
    + "  return fd;\n}\n"
    + "static int uno_host_reactor_set(int rfd, int fd, int interest_bits, int64_t token, int is_add) {\n"
    + "  (void)is_add;\n"
    + "  struct kevent change;\n"
    + "  int filters[2] = {EVFILT_READ, EVFILT_WRITE};\n"
    + "  for (int i = 0; i < 2; ++i) {\n"
    + "    int wanted = interest_bits & (1 << i);\n"
    + "    EV_SET(&change, (uintptr_t)fd, filters[i], wanted ? (EV_ADD | EV_ENABLE) : EV_DELETE,\n"
    + "      0, 0, (void *)(intptr_t)token);\n"
    + "    int status;\n"
    + "    do { status = kevent(rfd, &change, 1, NULL, 0, NULL); } while (status < 0 && errno == EINTR);\n"
    + "    if (status < 0 && (wanted || errno != ENOENT)) {\n"
    + "      int code = errno;\n"
    + "      if (i == 1) {\n"
    + "        EV_SET(&change, (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);\n"
    + "        do { status = kevent(rfd, &change, 1, NULL, 0, NULL); } while (status < 0 && errno == EINTR);\n"
    + "      }\n"
    + "      errno = code;\n"
    + "      return -1;\n"
    + "    }\n"
    + "  }\n"
    + "  return 0;\n}\n"
    + "static int uno_host_reactor_del(int rfd, int fd) {\n"
    + "  struct kevent change;\n"
    + "  int filters[2] = {EVFILT_READ, EVFILT_WRITE};\n"
    + "  for (int i = 0; i < 2; ++i) {\n"
    + "    EV_SET(&change, (uintptr_t)fd, filters[i], EV_DELETE, 0, 0, NULL);\n"
    + "    int status;\n"
    + "    do { status = kevent(rfd, &change, 1, NULL, 0, NULL); } while (status < 0 && errno == EINTR);\n"
    + "    if (status < 0 && errno != ENOENT && errno != EBADF) return -1;\n"
    + "  }\n"
    + "  return 0;\n}\n"
    + "static int uno_host_reactor_wait(int rfd, int64_t *out_tokens, int *out_events, int max_events, int timeout_ms) {\n"
    + "  struct kevent events[64];\n"
    + "  if (max_events < 1 || max_events > 64) { errno = EINVAL; return -1; }\n"
    + "  struct timespec timeout = { timeout_ms / 1000, (timeout_ms % 1000) * 1000000L };\n"
    + "  int count = kevent(rfd, NULL, 0, events, max_events, timeout_ms < 0 ? NULL : &timeout);\n"
    + "  for (int i = 0; i < count; ++i) {\n"
    + "    out_tokens[i] = (int64_t)(intptr_t)events[i].udata;\n"
    + "    out_events[i] = ((events[i].filter == EVFILT_READ) ? 1 : 0)\n"
    + "      | ((events[i].filter == EVFILT_WRITE) ? 2 : 0)\n"
    + "      | ((events[i].filter == EVFILT_WRITE && (events[i].flags & EV_EOF)) ? 4 : 0)\n"
    + "      | ((events[i].flags & EV_ERROR) ? 8 : 0);\n"
    + "  }\n"
    + "  return count;\n}\n"
    + "static int uno_host_reactor_close(int rfd) { return close(rfd); }\n\n"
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
