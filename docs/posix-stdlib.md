# POSIX standard library

The POSIX standard library is the source-backed set of `posix:*` Ono modules.
Public functions are normal Ono functions; only private `extern "rt:posix/*"`
declarations cross into the LLVM C runtime. The compiler resolves those externs
by their declared ABI path and foreign name, never by a coincidental local
function name.

## Modules

- `posix:system` defines the shared `ErrorKind` and `SystemError` schema.
- `posix:path` provides validated opaque `Path` values, joining, display, and
  the current working directory.
- `posix:fs` provides linear read/write capabilities, bounded streaming and
  whole-file reads, strict UTF-8 text decoding, and legacy string-path helpers.
- `posix:stream` provides generic linear byte streams, pipes, explicit
  duplication, incremental nonblocking I/O, close, and bounded readiness waits.
- `posix:process` provides validated commands and environments, shell-free
  spawning, managed child ownership, interactive pipes, exact cwd/environment,
  deadlock-free bounded execution, process-group signaling, wait/reap, detach,
  exit, and abort.
- `posix:clock` provides wall/monotonic milliseconds and bounded sleep.
- `posix:random` provides bounded operating-system CSPRNG output.
- `posix:env` and `posix:io` provide argv/environment and terminal/LSP I/O.

`ono:bytes` is fully implemented by the LLVM runtime: slicing, indexed
access, UTF-8 conversion, integer-list conversion, and big-endian codecs all
preserve arbitrary bytes including NUL.

## Files and ownership

`posix:fs` uses one sealed linear parent type and state-specific subsets:

```ono
type FileDescriptor = FileDescriptor

type =File =
  | Reading(private descriptor: FileDescriptor)
  | Writing(private descriptor: FileDescriptor)

type =ReadFile = { Reading } of File
type =WriteFile = { Writing } of File
```

`read` accepts only `=ReadFile`, `write` accepts only `=WriteFile`, and `close`
accepts their common `=File` parent. Every streaming result returns the handle,
including EOF and failure, so ownership can neither disappear nor be used
twice. Constructor payload and subset metadata are preserved across module
boundaries by the checker.

`FileDescriptor` is a module-private opaque host brand. The trusted POSIX
boundary currently represents it with a C `int`, but application integers are
neither descriptors nor accepted as file authority.

Whole-file reads require an explicit byte limit and reject non-regular files.
Text reads additionally validate UTF-8. Streaming reads cap one request at
64 MiB; applications should normally use much smaller chunks.

Files can be transferred into the common stream layer with
`fs.intoReadStream` and `fs.intoWriteStream`. That conversion consumes the
file capability; there is never a file value and stream value that silently
claim ownership of the same descriptor.

## Streams

`posix:stream` is the common byte-I/O capability layer used by processes:

```ono
type StreamDescriptor = StreamDescriptor

type =Stream =
  | StreamReading(private descriptor: StreamDescriptor)
  | StreamWriting(private descriptor: StreamDescriptor)

type =ReadStream = { StreamReading } of Stream
type =WriteStream = { StreamWriting } of Stream
type =Pipe = Pipe(read: =ReadStream, write: =WriteStream)
```

`StreamDescriptor` has the same module-private opaque relationship to the POSIX
ABI. It is deliberately not part of the public stream surface.

`pipe` returns both owned endpoints. `duplicateRead` and `duplicateWrite`
return the original and duplicate together, including on failure, so
duplication cannot orphan the original capability. Reads and writes expose
partial progress and `WouldBlock`; readiness waits require a validated timeout.
All result variants return the live stream. `close` consumes it permanently,
including when POSIX reports an ambiguous interrupted close.

Pipe endpoints are nonblocking in the parent. `process.spawn` changes a
transferred child endpoint to blocking mode before execution, which preserves
the conventional stdin/stdout/stderr contract without allowing the Ono parent
to hang accidentally on a pipe operation.

## Processes

The lowest child-creation operation is `process.spawn`. A linear
`SpawnRequest` contains a validated `Command`, exact or inherited environment,
exact or inherited working directory, explicit standard-I/O ownership, and a
child-versus-isolated-group choice. It is the only operation that creates a
child. It consumes every transferred stream even if spawning fails.

```ono
type =InputSource =
  | InheritInput
  | ClosedInput
  | ReadFrom(stream: =ReadStream)

type =OutputSink =
  | InheritOutput
  | DiscardOutput
  | WriteTo(stream: =WriteStream)
```

`wait` consumes a managed process. A nonterminal or failed wait returns that
same process; a finished wait returns `ExitStatus` and reaps it. `signal`
returns ownership whether signaling succeeds or fails. `ManagedGroup` applies
signals to the isolated group, which gives timeouts process-tree semantics.
`detach` transfers reaping to a detached runtime thread rather than silently
dropping a child and creating a zombie.

Managed process authority carries a module-private `ProcessIdentity` host
brand, not an `Int`. The runtime may represent that brand with a POSIX `pid_t`,
but no application integer can be passed to `wait`, `signal`, or `detach`.
`ProcessId` is intentionally different: it is a copyable numeric observation
for logging and correlation and conveys no process-control authority.

`spawnInteractive` is pure Ono over three `stream.pipe` calls and `spawn`. It
returns one linear value containing the managed process and parent-side stdin,
stdout, and stderr handles. Specialized redirection and shell pipelines use
`pipe`, `duplicateWrite`, and `spawn` directly; no process-specific pipe type or
parent-side byte copying is involved.

The canonical finite `process.run` accepts a `RunRequest`. Timeout and both
output limits are validated opaque types, stdin is binary, and stdout/stderr
are always bounded binary captures. The fixed request/result relationship does
not require optional output fields. Internally it creates an isolated group by
calling the same spawn implementation and uses file-backed transport, so large
stdin plus simultaneous stdout/stderr cannot pipe-deadlock or accumulate in
the Ono arena. A violated limit force-terminates and reaps the group, returning
the bounded partial captures.

`runWithInput`, `runInherited`, and `spawnInteractive` are Ono conveniences.
`runInherited` is implemented with `spawn` and `wait`; a wait failure returns
the still-owned child. The old stringly operations are explicitly named
`runLegacy`, `runWithInputLegacy`, and `runInheritLegacy` while compiler tooling
migrates to validated `Command` values. `runBounded` remains as a compatibility
entry point for its former positional API.

The POSIX LLVM backend does not yet have a general asynchronous task reactor.
Interactive streams therefore expose nonblocking operations and explicit
readiness waits. This is sufficient for bounded protocol loops without busy
spinning; a future scheduler can layer asynchronous read/write over these same
ownership primitives without changing process creation or lifecycle types.

## Runtime limits

The POSIX runtime rejects rather than silently expanding these boundaries:

- path strings: non-empty, no embedded NUL;
- streaming read request: 1–64 MiB;
- whole-file read limit: 0–64 MiB;
- process timeout: 1 ms–24 hours;
- finite process stdin: 0–64 MiB;
- captured stdout/stderr: 0–64 MiB each;
- random request: 0–64 MiB.

The compiler itself should still be invoked with an outer timeout and
`ONO_MAX_HEAP_BYTES`; these host limits complement, rather than replace, the
library's operation-specific bounds.
