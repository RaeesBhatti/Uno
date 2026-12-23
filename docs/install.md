# Installing Uno

Run the installer from the repository root with a compiler built from the same
source release:

```sh
./tools/install.uno                  # ~/.local
./tools/install.uno /usr/local
UNO_BIN=/path/to/compiler ./bin/uno run tools/install.uno /path/to/prefix
```

The installer requires Node.js, Clang, the LLVM optimizer, GNU `timeout`, and the
usual POSIX `cp`, `mkdir`, `mktemp`, `ln`, and `rm` tools. Put GNU `timeout` in
`PATH` for gates that inherit terminal streams. Captured commands use the native
process API's explicit deadlines and output limits.
It checks the compiler's release against `src/version.uno`, copies the compiler
and the complete library/runtime and `pkg:` package trees, and checks, builds, and executes a small
external project for both native and web targets. Failed validation reports the
retained bundle and project paths and leaves the current installation in place.

Each installation creates an independent generation:

```text
prefix/
  bin/uno -> ../lib/uno/0.1.0.GENERATION/bin/uno
  lib/uno/0.1.0.GENERATION/
    bin/uno
    lib/
      .uno-distribution-version
      std/
      runtime/
    packages/
```

The public link is published with a same-directory atomic rename after all
checks pass. Reinstalling creates a new generation; previous generations remain
available to already running compilers. Remove an old generation only after
those processes have exited. Moving or copying the whole prefix preserves its
relative public link. Copying only `bin/uno` does not create a distribution.

Add `prefix/bin` to `PATH`. Installed commands work from unrelated directories
without `UNO_LIB`: Uno resolves its actual executable, follows the public link,
and selects that generation's sibling `lib` tree and the `packages` beside it. Linux uses `/proc/self/exe`;
macOS uses `_NSGetExecutablePath`. The resolver never searches the application
directory for a library. It validates and snapshots that root once per compiler
invocation; all graph loading, emission, LSP requests, and worker threads use
the same immutable root.

`UNO_LIB` is an explicit override naming a complete library directory. Relative
paths are resolved once against the invoking process directory. Empty, missing,
incomplete, unstamped, and differently versioned installed trees are rejected
with a diagnostic. Validation requires the mandatory core source, native
startup, and shared web runtime; browser application modules remain optional.
The marker declares a release identity; it is not a content
hash or a security signature. A compiler in a source checkout may use its own
unstamped sibling library only when the sibling `src/version.uno` is present.

Temporary bootstrap stages share one snapshot of `src`, `lib` and `packages`. Their
executable-relative root therefore remains stable across generations, and the
fixed-point comparison compiles the same absolute entry path each time.

Run the real distribution test without changing the checked-in seed:

```sh
node tests/installed-distribution.mjs /path/to/new/compiler
```

The test uses `/tmp/uno-distribution`, installs into an isolated prefix, and
checks external native/web execution, `PATH` lookup, misleading `argv[0]`,
invalid overrides, release marker failures, failed installation, repeated
installation, old-generation use, prefix relocation, and native/web builds
after removing the optional browser library.
