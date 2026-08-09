# POSIX standard library

The POSIX standard library is the source-backed set of `posix:*` Ono modules.
Public functions are normal Ono functions. Private direct `extern ... for
posix` declarations expose indivisible libc operations. Native policy and
resource ownership are implemented in Ono; no `rt:posix/*` adapter or
handwritten runtime remains. The compiler resolves externs by their declared
ABI path and foreign name, never by a coincidental local function name.

## Modules

- `posix:system` defines the shared `ErrorKind` and `SystemError` schema.
- `posix:path` provides validated opaque `Path` values, joining, display, and
  the current working directory.
- `posix:fs` provides linear read/write capabilities, bounded streaming and
  whole-file reads, strict UTF-8 text decoding, and explicit path presence.
- `posix:stream` provides generic linear byte streams, pipes, explicit
  duplication, incremental nonblocking I/O, close, and bounded readiness waits.
- `posix:process` provides validated commands and environments, shell-free
  spawning, managed child ownership, interactive pipes, exact cwd/environment,
  deadlock-free bounded execution, process-group signaling, wait/reap, exit,
  and abort.
- `posix:clock` provides wall/monotonic milliseconds and bounded sleep.
- `posix:random` provides bounded operating-system CSPRNG output.
- `posix:http_client` and `posix:http_server` provide bounded asynchronous TLS
  requests and streaming server transfers over the shared reactor. Response
  validation/filtering and wire-head construction remain in Ono; the native
  worker owns only libcurl/TLS and bounded descriptor transfer.
- `posix:env` and `posix:io` provide argv/environment and terminal/LSP I/O.
  The generated entry module captures `argc`/`argv` directly; `posix:env`
  validates and copies those borrowed values without a handwritten host header.

`ono:bytes` preserves arbitrary bytes including NUL. Contiguous storage,
slicing, indexed access, and UTF-8 validation are native leaves; balanced
joining and endian codecs are ordinary Ono.

## Files and ownership

`posix:fs` uses one sealed linear parent type and state-specific subsets:

```ono
extern "<sys/stat.h>" for posix {
  type "int" as FileDescriptor
}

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

Opening files uses fixed-signature host-header wrappers around variadic
`open(2)`. The wrappers select `O_RDONLY`, truncating create, or append mode and
always set close-on-exec; ordinary Ono unwraps the validated `Path`, constructs
the linear capability, and translates `errno` into contextual `SystemError`.

Whole-file reads are orchestrated in Ono. They require an explicit byte limit,
open a linear read capability, use a direct `fstat` POD result to reject
non-regular or initially oversized files, and retain at most the declared
number of bytes. After consuming that allowance they request one proof byte so
concurrent file growth cannot cross the bound unnoticed. Chunks are joined as
a balanced tree, strict UTF-8 validation happens only after the descriptor has
been closed, and every success or failure branch consumes the capability.
Whole-file reads request at most 1 MiB per syscall. The lower-level streaming
API permits requests up to 64 MiB; applications should normally use much
smaller chunks. Its remaining native leaf accepts only a descriptor and bound
and returns `Result<Option<Bytes>, Int>`; EOF, retry, ownership, `ReadStep`, and
error policy are implemented in Ono.

File writes and closes use direct `write(2)` and `close(2)` externs. Ono retries
interrupted and partial writes, preserves progress, consumes capabilities, and
constructs result and error values. Native `Bytes` slices use bounded-retention
views for large remainders and copy small results, making repeated short writes
geometric O(n) allocation without allowing a tiny slice to pin an arbitrarily
large backing buffer. `writeBytes` combines a primary write failure with any
subsequent close failure.

Every whole-file operation accepts a validated `Path`. `fs.presence` returns
`Ok(Present)`, `Ok(Missing)`, or `Err(SystemError)`, so permission and I/O
failures cannot masquerade as absence. Compiler internals that retain module
names as strings cross one source-local `host_fs` boundary which validates the
path and supplies an explicit read limit.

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
  | ReadFrom(stream: =ChildReadStream)

type =OutputSink =
  | InheritOutput
  | DiscardOutput
  | WriteTo(stream: =ChildWriteStream)
```

`wait` consumes a managed process. A nonterminal or failed wait returns that
same process; a finished wait returns `ExitStatus` and reaps it. `signal`
returns ownership whether signaling succeeds or fails. `ManagedGroup` applies
signals to the isolated group, which gives timeouts process-tree semantics.
Ono deliberately has no ownership-dropping `detach`: a child is reaped, or the
still-live linear `Process` is returned. Bounded cleanup gives SIGKILL an
explicit 1000 ms reap window and returns authority if the child remains live.
There is no invisible detached reaper thread.

Managed process authority carries a module-private `ProcessIdentity` host
brand, not an `Int`. The runtime may represent that brand with a POSIX `pid_t`,
but no application integer can be passed to `wait` or `signal`.
`ProcessId` is intentionally different: it is a copyable numeric observation
for logging and correlation and conveys no process-control authority.

`spawnInteractive` is pure Ono over dedicated child endpoint pipes and `spawn`. It
returns one linear value containing the managed process and parent-side stdin,
stdout, and stderr handles. Specialized redirection and shell pipelines use
`childInputPipe`, `childOutputPipe`, `childPipeline`, and `spawn` directly.
Child endpoints are distinct from reactor streams so nonblocking status cannot
leak through `dup2` into the spawned program; parent-side byte copying is not
involved.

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
migrates to validated `Command` values. These compatibility functions are Ono
code over `run`, `spawn`, and `wait`; they do not widen the native ABI. The
duplicate positional `runBounded` primitive has been removed.

The POSIX LLVM backend has an Ono-owned descriptor reactor with generation and
reactor identities, bounded poll storage, nonblocking descriptor adoption, and
explicit readiness waits. Interactive streams and HTTP tasks use the same
linear authority model, so stale or cross-reactor tokens are rejected without
busy spinning or hidden descriptor duplication.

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
