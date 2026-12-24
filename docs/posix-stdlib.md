# POSIX standard library

The POSIX standard library is the source-backed set of `posix:*` Uno modules.
Public functions are normal Uno functions. Private direct `extern ... for
posix` declarations expose indivisible libc operations. Native policy and
resource ownership are implemented in Uno. The exception is
`rt:posix/concurrency`: threads and the state they share need atomic reference
counting, so the compiler generates those kernels, and only for programs that
import a module that uses them. The compiler resolves externs by their declared
ABI path and foreign name, never by a coincidental local function name.

## Modules

A module name has one or two levels. The top level holds operating-system
capabilities (`env`, `clock`, `fs`, `path`, `process`, `terminal`, `system`,
`io`, `net`, `thread`, `channel`, `sync`, `parallel`); the second groups the
modules of one domain:

| Domain | Modules |
|--------|---------|
| `posix:io/` | `buffer`, `fd`, `stream` |
| `posix:net/` | `tcp`, `tls`, `http`, `http_client`, `ws` |
| `posix:compress/` | `gzip`, `zstd`, `brotli` |
| `posix:crypto/` | `random`, `asymmetric` |
| `posix:ffi/` | `descriptor`, `memory` |

Browser equivalents have the same names where they exist (`web:net/http_client`,
`web:net/ws`). Modules below `posix:internal/` and `uno:internal/` are private to
the standard library; importing one from other code is E0318.

- `posix:system` defines the shared `ErrorKind` and `SystemError` schema.
- `posix:path` provides validated opaque `Path` values, joining, display, and
  the current working directory.
- `posix:fs` provides linear read/write capabilities, bounded streaming and
  whole-file reads, reusable-buffer `readInto`/`writeBuffer`, vectored `writev`
  (`writeChunks`), zero-copy `sendFile` (Linux `sendfile64`), strict UTF-8 text
  decoding, and explicit path presence.
- `posix:io/fd` provides generic linear byte streams, pipes, explicit
  duplication, incremental nonblocking I/O, reusable-buffer `readInto`,
  vectored `writeChunks`, close, and bounded readiness waits.
- `posix:io/buffer` and `posix:io/stream` provide zero-initialized reusable
  linear scratch buffers (`=IoBuffer`) and composable `=ByteSource`/`=ByteSink`
  streaming pipelines (`copy`, `foldChunks`, `collect`, `take`, `limitSource`,
  `unread`) across files, streams, TLS sessions, and in-memory bytes.
- `posix:process` provides validated commands and environments, shell-free
  spawning, managed child ownership, interactive pipes, exact cwd/environment,
  deadlock-free bounded execution, process-group signaling, wait/reap, exit,
  and abort.
- `posix:clock` provides wall/monotonic milliseconds and bounded sleep.
- `posix:parallel` runs ordered, synchronous batches on native threads, started
  per batch or kept in a linear `=ThreadPool`.
- `posix:thread` runs one function on one OS thread that must be joined.
- `posix:channel` provides bounded queues with many senders and one receiver.
- `posix:sync` provides cancellation tokens and shared snapshots.
- `posix:crypto/random` provides bounded operating-system CSPRNG output.
- `posix:crypto/asymmetric` provides Ed25519, ECDSA P-256 and RSA verification,
  P-256 key agreement, HKDF, scrypt, AES-128-GCM and Web Push encryption over
  runtime-loaded OpenSSL 3.
- `posix:compress/gzip`, `posix:compress/zstd`, and `posix:compress/brotli`
  provide one-shot and linear streaming compression and bounded decompression
  (`maximumOutputBytes` zip-bomb protection) over runtime-loaded system `libz`,
  `libzstd`, and `libbrotlienc`/`libbrotlidec` with zero link-time dependencies
  (`posix:compress/gzip` supports RFC 1952 gzip, zlib, and raw deflate formats).
- `posix:net/http_client` and `posix:net/http` provide bounded asynchronous TLS
  requests (including pull-based `startStream`/`pollStream`), chunked/SSE
  streaming server responses, inbound streaming request bodies, RFC 7578
  streaming `multipart/form-data` parsing (`uno:http`), and streaming relay
  transfers over the shared reactor. Response validation/filtering and
  wire-head construction remain in Uno; the native worker speaks HTTP/1.1
  itself over runtime-loaded OpenSSL 3 `libssl` (plus system zlib for
  requested response decoding) and owns only TLS, framing and bounded
  descriptor transfer. `posix:net.listenSharedPort` / `writePair` and
  `posix:net/http.openSharedPort`/`createSharedPort` add `writev` and
  `SO_REUSEPORT` multi-worker support (Linux spreads incoming connections).
- `posix:net` owns the reactor, listeners and connections; `posix:net/tcp` is a
  sequential linear client connection over it, and `posix:net/ws` adds
  randomness and compression to the portable `uno:websocket` protocol.
- `posix:net/tls` provides reusable TLS 1.2+/1.3 client and server streams over
  runtime-loaded OpenSSL 3 `libssl` memory BIOs with SAN-only DNS/IP
  verification, `SSL_OP_NO_RENEGOTIATION`, absolute per-operation deadlines,
  and truncation-safe `close_notify` teardown.
- The first-party package `pkg:postgres/client` provides plaintext `connect` and fail-closed TLS
  `connectTls` (`SSLRequest` -> `'S'` upgrade over `posix:net/tls`; server `'N'`
  returns `PostgresError.TlsRefused` with zero plaintext fallback), SCRAM-SHA-256
  authentication, and extended queries.
- `posix:env` and `posix:io` provide argv/environment and terminal/LSP I/O.
  The generated entry module captures `argc`/`argv` directly; `posix:env`
  validates and copies those borrowed values without a handwritten host header.

`uno:bytes` preserves arbitrary bytes including NUL. Contiguous storage,
slicing, indexed access, substring search (`bytes.indexOf`, bounded
`memchr`/`memcmp` scanning), and UTF-8 validation are native leaves; balanced
joining and endian codecs are ordinary Uno. Additional core pure-Uno modules
with POSIX + Web parity include `uno:vector` (persistent 16-way indexed
`Vector<T>`), `uno:bytes/builder` (linear bounded `=ByteBuilder`), `uno:u64` /
`uno:i64` (exact 64-bit bitwise and checked/wrapping arithmetic), `uno:bigint`
(tail-recursive arbitrary-precision integers), `uno:decimal` (exact base-10
financial arithmetic with 6 rounding modes), `uno:text/glob` (linear-time glob
matching), `uno:text/regex` (Thompson NFA / PikeVM regex engine), and
`uno:text/unicode` (Unicode 17.0 NFC/NFD normalization). `uno:crypto` also
provides linear streaming SHA-256, SHA-1, HMAC-SHA256 (POSIX OpenSSL 3 +
portable/Web fallback), and AES-256-GCM (POSIX OpenSSL 3).

`uno:string.toLowerCase(of: String): String` and `uno:string.toUpperCase(of: String): String`
perform locale-independent Unicode 17.0 Default Case Conversion matching
ECMAScript (with `uno:string` also providing Unicode-aware `trim`, `split`,
`lines`, `join`, `replace`/`replaceAll`, `indexOf`/`lastIndexOf`,
`startsWith`/`endsWith`, `padStart`/`padEnd`, `repeat`, `chars`, `codePoints`,
and `fromCodePoints`). POSIX uses generated ranges/packed tables and an ASCII
fast path; web delegates to the JavaScript engine (which must support Unicode
17.0 for version parity). Regenerate the pinned tables with
`node tools/unicode/generate-case-tables.mjs` and
`node tools/unicode/generate-norm-tables.mjs`. The native runtime gate runs
`tests/string-lowercase.mjs` against Node Unicode 17.0 for every scalar,
property boundaries, sigma contexts, and long inputs.

No library function stops the program because of its arguments (spec §7.4), with
one exception. `uno:ffi/storage` and `bytes.adoptStorage` are the low-level seam
through which host memory becomes `Bytes`, and the caller must pair each allocation
with its own reservation. `adoptStorage` stops the program for NULL storage, for
an initialized length outside the reserved size, and for a missing 0 byte after
the initialized ones. The web build also stops when the storage and the
reservation differ in size. A native build cannot see the size of a `malloc`
allocation, so it does not detect a swapped reservation.
`dict.from` returns `Err(DuplicateKey)` for a repeated key. `bytes.fromIntList`,
`string.fromCodePoint`/`fromCodePoints`, `string.padStart`/`padEnd`, the
`uno:time/date` constructors and `uno:html.render` return `Result` too. Text
builders clamp their size limits and slice offsets, take bytes as `U8`, and report
invalid UTF-8 from `finish`. `io.print`, `io.eprint` and `uno:log` return `void`:
`print` and `log.info` report a failed write on standard error, and the program
continues. Use `io.write` to handle the failure. `env.args` and `env.get` return
an `Err` when an argument or value is not UTF-8, because replacement text could
name a different file. `ffi/storage.reserve` and `allocate` return
`Err(NegativeSize)`; `reserveClamped` and `allocateClamped` count a negative size
as 0.

## Parallel batches

```uno
import "posix:parallel" as parallel
import { type SystemError } from "posix:system"
import "uno:string" as string

export function labels(names: List<String>): Result<List<String>, SystemError> {
  let workers = try parallel.availableProcessors()
  return parallel.map(
    items: names, maxWorkers: workers, run: (name) => string.toUpperCase(of: name),
  )
}
```

`availableProcessors()` counts CPUs in the calling thread's Linux affinity
mask, or online processors on other hosts. It does not measure CPU time quotas.
`map` uses at most `min(maxWorkers, length(items))` threads, including the
caller. An empty list returns `Ok([])` without starting threads. Results are
in input order even when callbacks finish out of order.

`parallel.runWorkers(count: n, run: (id) => ...)` calls `run` once for each
ID from `0` through `n - 1` and returns results in ID order. For example, each
worker can open its own `posix:net/http.createSharedPort` listener on the
same address, run its event loop, and close its server. IDs identify jobs,
not OS threads. The caller and up to `n - 1` new threads take jobs from a
shared queue. If the OS cannot create all the threads, the batch runs with
fewer. Do not make a job wait for all its peers to start.
`runWorkers` allocates its ID list on the managed heap. A worker that exhausts
its stack or the heap budget stops the whole process.

Both calls join all started threads before returning. The compiler rejects
closures that capture linear `=` capabilities. Acquire and close resources
such as a `=Server` or PostgreSQL `=Client` inside the callback. The runtime
promotes immutable inputs, captures, and results to atomic reference counting
when they cross thread boundaries. This does not synchronize external effects
such as writes to the same file.

`maxWorkers` and `count` must be positive, even for empty input. Otherwise
the result is `Err(SystemError(...))` with `InvalidInput` and `EINVAL`.
Host errors retain their errno. A callback can return its own `Result`;
these values are collected in order, not treated as batch errors.

`UNO_STACK_SIZE` sets stack bytes per new thread (default 64 MiB).
`UNO_MAX_HEAP_BYTES` limits managed heap usage across the process, not per
worker. Nested batches can start more threads, so budget for all active
batches, not just the outer one.

### Thread pools

`map` starts and joins its threads on every call. When batches are small and
frequent, open a pool once and reuse its threads:

```uno
import "posix:parallel" as parallel
import { type =ThreadPool } from "posix:parallel"
import { type SystemError } from "posix:system"
import "uno:string" as string

export function shout(names: List<String>): Result<List<String>, SystemError> {
  return match parallel.openPool(workers: 4) {
    Err(error) => Err(error),
    Ok(=pool) => match parallel.mapOn(pool, items: names, run: (name) => string.toUpperCase(of: name)) {
      PoolMapped(pool: =idle, values: values) => stop(pool: idle, result: Ok(values)),
      PoolMapFailed(pool: =idle, error: error) => stop(pool: idle, result: Err(error)),
    },
  }
}

function stop(pool: =ThreadPool, result: Result<List<String>, SystemError>): Result<List<String>, SystemError> {
  return match parallel.closePool(pool) | Ok(_) => result | Err(error) => Err(error)
}
```

`openPool(workers: n)` starts exactly `n` threads, or returns an error with none
left running. `mapOn` returns the pool with the results in input order. The
calling thread waits and runs no jobs, so at most `n` jobs run at once. In
`map`, by contrast, the caller is one of the workers. `closePool` stops and
joins every thread. An idle pool uses no CPU, but each thread keeps its stack
reserved.

## Threads

`posix:thread` runs work that lasts until it is told to stop, such as an event
loop. Each `spawn(name:, run:)` creates one OS thread. If the host refuses,
`spawn` returns `Err` and `run` never starts; it is not run on another thread
instead. `=Thread<T>` is linear, so the compiler requires a `join`, which waits
for the thread and returns what `run` returned. A thread that exhausts its stack
or the heap budget stops the whole process.

`run` cannot capture linear values, and `T` cannot be linear. Open files,
servers and reactors inside `run`, and pass channel endpoints as tickets.
`name` is for debuggers and process monitors, cut to 15 UTF-8 bytes.
`UNO_STACK_SIZE` and `UNO_MAX_HEAP_BYTES` apply as they do for batches.

## Channels

`posix:channel` moves immutable values between threads through a queue of fixed
capacity. A channel has any number of linear senders (`cloneSender` adds one)
and exactly one linear receiver.

```uno
import "posix:channel" as channel
import { type =ChannelPair, type SendTicket } from "posix:channel"
import "posix:io/fd" as streams
import { type WaitTimeout } from "posix:io/fd"
import { type SystemError } from "posix:system"
import "posix:thread" as osThread

export function hello(): Result<String, SystemError> {
  let timeout = try streams.waitTimeout(milliseconds: 1000)
  let =pair: =ChannelPair<String> = try channel.create(capacity: 1)
  return exchange(pair, timeout)
}

function exchange(pair: =ChannelPair<String>, timeout: WaitTimeout): Result<String, SystemError> {
  let ChannelPair(sender: =sender, receiver: =receiver) = pair
  let ticket = channel.detachSender(sender)
  let outcome = match osThread.spawn(name: "greeter", run: () => greet(ticket)) {
    Err(error) => Err(error),
    Ok(=greeter) => osThread.join(thread: greeter),
  }
  let text = match channel.receive(receiver, timeout) {
    Received(receiver: =open, value: value) => {
      channel.closeReceiver(receiver: open)
      produce value
    },
    ReceiveEmpty(receiver: =open) => {
      channel.closeReceiver(receiver: open)
      produce "nothing arrived"
    },
    ReceiveTimedOut(receiver: =open) => {
      channel.closeReceiver(receiver: open)
      produce "nothing arrived"
    },
    ReceiveClosed(receiver: =open) => {
      channel.closeReceiver(receiver: open)
      produce "nothing arrived"
    },
  }

  return match outcome | Ok(_) => Ok(text) | Err(error) => Err(error)
}

function greet(ticket: SendTicket<String>): Result<String, SystemError> {
  return match channel.claimSender(ticket) {
    Err(error) => Err(error),
    Ok(=sender) => match channel.trySend(sender, value: "hello") {
      Sent(sender: =open) => {
        channel.closeSender(sender: open)
        produce Ok("done")
      },
      SendFull(sender: =open) => {
        channel.closeSender(sender: open)
        produce Ok("done")
      },
      SendTimedOut(sender: =open) => {
        channel.closeSender(sender: open)
        produce Ok("done")
      },
      SendClosed(sender: =open) => {
        channel.closeSender(sender: open)
        produce Ok("done")
      },
    },
  }
}
```

- **Tickets.** An endpoint reaches another thread as a ticket, which closures
  can capture. The first `claimSender` or `claimReceiver` takes the endpoint;
  later claims return `InvalidInput`. When the last copy of an unclaimed ticket
  is dropped, its side of the channel closes. A thread that fails to start
  therefore cannot leave its peer waiting for a value.
- **Capacity.** `capacity` must be at least one. The queue's storage counts
  toward `UNO_MAX_HEAP_BYTES`; a capacity that does not fit returns
  `ResourceLimit`.
- **Sending.** `trySend` returns `SendFull` at once when the queue is full.
  `send` waits for space and returns `SendTimedOut` when its
  `posix:io/fd.WaitTimeout` ends. After the receiver closes, both return
  `SendClosed`. Every result except `Sent` means that the value was not queued.
- **Receiving.** `tryReceive` and `receive` mirror this with `ReceiveEmpty` and
  `ReceiveTimedOut`. `ReceiveClosed` means that every sender is closed and the
  queue is empty, so closing a sender never loses a value. Values from one
  sender arrive in order; values from different senders interleave.
- **Closing.** Every endpoint must be closed. `closeReceiver` drops the values
  still queued.

### Waiting in a reactor

A reactor thread cannot block in `receive`. `wakeupStream(receiver:)` returns a
`=WakeupStreamStep<T>` (`WakeupStreamOpened(receiver:, stream:)` or
`WakeupStreamFailed(receiver:, error:)`) carrying a `=ReadStream` to pass to
`posix:net.adoptRead`. It is readable while values are queued and stays ready
after every sender closes. On each `ReadChannelReady`, call `tryReceive` until
it returns `ReceiveEmpty` or `ReceiveClosed`. Do not read the stream:
`tryReceive` clears it, and reading it yourself loses wakeups. Close the
adopted channel like any other registration. A channel without a wakeup stream
uses no file descriptors; the first stream adds a pipe. Do not send a channel's
own tickets through that channel: holding a self-reference keeps the channel
alive under reference counting.

## Cancellation and snapshots

`posix:sync` shares two kinds of changing state. Both split it into one linear
owner that makes changes and an ordinary value that any thread can hold.

`createCancel` returns a `=CancelSource` and a `CancelToken`. `cancel` is
permanent, and `closeCancel` cancels too, so a token cannot wait for a source
that no longer exists. A thread observes its token in one of two ways:

- `isCancelled(token:)` returns `Cancelled` or `NotCancelled` without waiting.
  Test it between units of work.
- `cancelWakeupStream(token:)` returns a `=ReadStream` for
  `posix:net.adoptRead`. Cancelling makes it report
  `ReadChannelReady(closed: HungUp)`. Open one stream per reactor: one `cancel`
  wakes them all.

`createSnapshot(initial:)` returns a `=SnapshotWriter<T>` and a
`SnapshotReader<T>`. `publish` replaces the value and `read` returns the latest
one. A reader sees the old value or the new one, never a mixture, and keeps what
it read for as long as it needs it. After `closeWriter`, readers keep the last
value. Use a snapshot for configuration or routing tables that many threads read
and one thread replaces; use a channel when every value matters. Do not publish
a value containing a snapshot's own `SnapshotReader`: self-referential snapshots
form a reference cycle that reference counting does not reclaim.

## Files and ownership

`posix:fs` uses one sealed linear parent type and state-specific subsets:

```uno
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
always set close-on-exec; ordinary Uno unwraps the validated `Path`, constructs
the linear capability, and translates `errno` into contextual `SystemError`.

Whole-file reads are orchestrated in Uno. They require an explicit byte limit,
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
error policy are implemented in Uno.

File writes and closes use direct `write(2)` and `close(2)` externs. Uno retries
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

`posix:io/fd` is the common byte-I/O capability layer used by processes:

```uno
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
the conventional stdin/stdout/stderr contract without allowing the Uno parent
to hang accidentally on a pipe operation.

## Processes

The lowest child-creation operation is `process.spawn`. A linear
`SpawnRequest` contains a validated `Command`, exact or inherited environment,
exact or inherited working directory, explicit standard-I/O ownership, and a
child-versus-isolated-group choice. It is the only operation that creates a
child. It consumes every transferred stream even if spawning fails.

```uno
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
Uno deliberately has no ownership-dropping `detach`: a child is reaped, or the
still-live linear `Process` is returned. Bounded cleanup gives SIGKILL an
explicit 1000 ms reap window and returns authority if the child remains live.
There is no invisible detached reaper thread.

Managed process authority carries a module-private `ProcessIdentity` host
brand, not an `Int`. The runtime may represent that brand with a POSIX `pid_t`,
but no application integer can be passed to `wait` or `signal`.
`ProcessId` is intentionally different: it is a copyable numeric observation
for logging and correlation and conveys no process-control authority.

`spawnInteractive` is pure Uno over dedicated child endpoint pipes and `spawn`. It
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
the Uno arena. A violated limit force-terminates and reaps the group, returning
the bounded partial captures.

`runWithInput`, `runInherited`, and `spawnInteractive` are Uno conveniences.
`runInherited` is implemented with `spawn` and `wait`; a wait failure returns
the still-owned child. `command` validates external command text: a string
containing `/` selects an exact executable path; a bare name selects PATH
lookup. It also validates each argv element without supplying execution policy.
`completedCapture` accepts a bounded outcome and returns only a complete binary
capture; resource and cleanup failures retain diagnostic context as explicit
errors, and unreleased child authority follows the terminal cleanup policy.
CLI callers map `Signaled(signal)` to `128 + signal` at the CLI boundary.

The POSIX LLVM backend has a Uno-owned descriptor reactor with generation and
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
- random request: 0–64 MiB;
- gzip input: 0–64 MiB (including empty input).

The compiler itself should still be invoked with an outer timeout and
`UNO_MAX_HEAP_BYTES`; these host limits complement, rather than replace, the
library's operation-specific bounds.

## Gzip ownership and failures

`posix:compress/gzip` loads Linux `libz.so.1`/`libz.so` or macOS `libz.1.dylib` candidates
with `dlopen`/`dlsym`, including system and Homebrew paths. It requires no zlib
headers or link-time dependency. `deflateInit2_` receives the loaded zlib version
and the actual size of the private stable `z_stream` layout. The settings are
explicit: DEFLATED method, window bits 31 (15 + 16 for gzip), memory level 8,
default strategy, and the validated caller's level. Zeroed allocator fields
select zlib's documented malloc/free allocator; zlib's internal working memory
is host memory. Input copying and output capacity are charged to
`UNO_MAX_HEAP_BYTES` through `uno:ffi/storage`.

The input length is checked before library loading or buffer allocation. A
private length validator permits testing the 64 MiB + 1 boundary without
constructing that input. Because zlib retains buffer addresses in its stream,
compression first copies the immutable input into owned storage. `deflateBound`
sizes the output; both buffers include one extra byte. Every initialized or
failed initialization path calls `deflateEnd`, and all buffer and library
cleanup is attempted before returning. Successful output is NUL-terminated and
adopted into immutable `Bytes` without a second output copy; its reservation
moves into the ARC backing and is released with that backing.

`GzipError(message:)` reports and logs invalid levels, oversized input, missing
library/symbol (including the symbol name), allocation failure, invalid bounds,
incomplete output, and library cleanup failure. Every zlib status has a distinct
named diagnostic (`Z_ERRNO`, `Z_STREAM_ERROR`, `Z_DATA_ERROR`, `Z_MEM_ERROR`,
`Z_BUF_ERROR`, `Z_VERSION_ERROR`, and unexpected success/dictionary statuses).
Primary and cleanup failures retain both diagnostics. Managed heap admission
failure remains the runtime's loud resource-limit failure, consistent with
other POSIX storage consumers.
