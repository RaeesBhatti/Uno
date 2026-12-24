// RFC 1952 gzip and RFC 1950/1951 zlib/deflate over the runtime-loaded system
// zlib ABI. No zlib headers or link-time dependency. The reusable scratch
// buffer outlives deflateEnd/inflateEnd; per-push input slices are cleared
// (next_in = NULL, avail_in = 0) before release.
import "uno:bytes" as byteModule
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import { type =Storage, type =Reservation, NullStorage, PresentStorage } from "uno:ffi/storage"

export type KernelError = KernelError(message: String)

let maximumInputBytes: Int = 67108864
let inputSliceBytes: Int = 1048576
let defaultScratchBytes: Int = 65536
let zDeflated: Int = 8
let gzipWindowBits: Int = 31
let memoryLevel: Int = 8
let zDefaultStrategy: Int = 0
let zNoFlush: Int = 0
let zSyncFlush: Int = 2
let zFinish: Int = 4
let zOk: Int = 0
let zStreamEnd: Int = 1
let zStreamError: Int = -2
let zDataError: Int = -3
let zBufError: Int = -5

extern "<dlfcn.h>" for posix {
  type "int" as CInt(value: Int)
  type "unsigned int" as CUInt(value: Int)
  type "unsigned long" as CULong(value: Int)
  type "size_t" as HostSize(value: Int)
  type "void *" as Library
  type "void *" as Symbol
  type "char *" as LoaderError
  type "const char *" as Version
  type "char *" as Message
  type "void *" as Pointer
  type "struct internal_state *" as State
  type "__typeof__((void *(*)(void *, unsigned int, unsigned int))0)" as Allocator
  type "__typeof__((void (*)(void *, void *))0)" as Deallocator

  constant "NULL" as noLibrary: Library
  constant "NULL" as noSymbol: Symbol
  constant "NULL" as noLoaderError: LoaderError
  constant "NULL" as noVersion: Version
  constant "NULL" as noPointer: Pointer
  constant "RTLD_NOW" as loadImmediately: CInt
  constant "RTLD_LOCAL" as keepLocal: CInt

  // zlib's stable public z_stream layout (zlib.h). Pointer fields are opaque
  // observations; their storage owners remain live until deflateEnd/inflateEnd.
  // The ABI handshake supplies the loaded version and this layout's actual size.
  storage "struct uno_gzip_z_stream_s" as =Stream {
    layout {
      "next_in": Pointer,
      "avail_in": CUInt,
      "total_in": CULong,
      "next_out": Pointer,
      "avail_out": CUInt,
      "total_out": CULong,
      "msg": Message,
      "state": State,
      "zalloc": Allocator,
      "zfree": Deallocator,
      "opaque": Pointer,
      "data_type": CInt,
      "adler": CULong,
      "reserved": CULong,
    }
    zeroed as makeStream(): =Stream
    set "next_in" as setInput(of: *Stream, to: Pointer): void
    set "avail_in" as setInputLength(of: *Stream, to: CUInt): void
    set "next_out" as setOutput(of: *Stream, to: Pointer): void
    set "avail_out" as setOutputLength(of: *Stream, to: CUInt): void
    get "avail_in" as remainingInput(of: *Stream): CUInt
    get "avail_out" as remainingOutput(of: *Stream): CUInt
    get "total_out" as writtenBytes(of: *Stream): CULong
    end as endStream(of: =Stream): void
  }

  constant "(int)sizeof(struct uno_gzip_z_stream_s)" as streamSize: CInt

  function type "const char *(*)(void)" as =VersionFunction {
    symbol as versionFunction(of: Symbol): =VersionFunction
    call as callVersion(fn: *=VersionFunction): Version
    end as endVersion(fn: =VersionFunction): void
  }
  function type "int (*)(struct uno_gzip_z_stream_s *, int, int, int, int, int, const char *, int)" as =InitFunction {
    symbol as initFunction(of: Symbol): =InitFunction
    call as callInit(fn: *=InitFunction, stream: *Stream, level: CInt, method: CInt, windowBits: CInt, memLevel: CInt, strategy: CInt, version: Version, streamBytes: CInt): CInt
    end as endInit(fn: =InitFunction): void
  }
  function type "int (*)(struct uno_gzip_z_stream_s *, int, const char *, int)" as =InflateInitFunction {
    symbol as inflateInitFunction(of: Symbol): =InflateInitFunction
    call as callInflateInit(fn: *=InflateInitFunction, stream: *Stream, windowBits: CInt, version: Version, streamBytes: CInt): CInt
    end as endInflateInit(fn: =InflateInitFunction): void
  }
  function type "unsigned long (*)(struct uno_gzip_z_stream_s *, unsigned long)" as =BoundFunction {
    symbol as boundFunction(of: Symbol): =BoundFunction
    call as callBound(fn: *=BoundFunction, stream: *Stream, inputLength: CULong): CULong
    end as endBound(fn: =BoundFunction): void
  }
  function type "int (*)(struct uno_gzip_z_stream_s *, int)" as =DeflateFunction {
    symbol as deflateFunction(of: Symbol): =DeflateFunction
    call as callDeflate(fn: *=DeflateFunction, stream: *Stream, flush: CInt): CInt
    end as endDeflate(fn: =DeflateFunction): void
  }
  function type "int (*)(struct uno_gzip_z_stream_s *, int)" as =InflateFunction {
    symbol as inflateFunction(of: Symbol): =InflateFunction
    call as callInflate(fn: *=InflateFunction, stream: *Stream, flush: CInt): CInt
    end as endInflate(fn: =InflateFunction): void
  }
  function type "int (*)(struct uno_gzip_z_stream_s *)" as =EndFunction {
    symbol as finishFunction(of: Symbol): =EndFunction
    call as callEnd(fn: *=EndFunction, stream: *Stream): CInt
    end as endFinish(fn: =EndFunction): void
  }

  function "dlopen" as openLibrary(path: *String, mode: CInt): Library
  function "dlsym" as findSymbol(library: Library, name: *String): Symbol
  function "dlerror" as loaderError(): LoaderError
  function "dlclose" as closeLibrary(library: Library): CInt
}

extern "<stdlib.h>" for posix {
  function "malloc" as allocate(capacity: HostSize): =Storage
  function "free" as release(storage: =Storage): void
}
extern "<string.h>" for posix {
  function "memcpy" as copy(destination: *Storage, source: *Bytes, count: HostSize): Pointer
  function "memcpy" as copyStorage(destination: *Storage, source: *Storage, count: HostSize): void
  function "memset" as fill(destination: *Storage, value: CInt, count: HostSize): void
  function "memset" as filledPointer(destination: *Storage, value: CInt, count: HostSize): Pointer
}

type Symbols = Symbols(version: Symbol, init: Symbol, bound: Symbol, deflate: Symbol, end: Symbol)
type DeflateStreamSymbols = DeflateStreamSymbols(version: Symbol, init: Symbol, deflate: Symbol, end: Symbol)
type InflateStreamSymbols = InflateStreamSymbols(version: Symbol, init: Symbol, inflate: Symbol, end: Symbol)
type =Buffer = Buffer(storage: =Storage, reservation: =Reservation, capacity: Int)

export type =Compressor = Compressor(
  private library: Library,
  private stream: =Stream,
  private deflateFn: =DeflateFunction,
  private endFn: =EndFunction,
  private scratch: =Buffer,
)

export type =CompressStep =
  | KernelCompressedChunk(compressor: =Compressor, output: Bytes)
  | KernelCompressFailed(error: KernelError)

/// How much of the compressed stream has been read.
type StreamPhase =
  | StreamEmpty
  | StreamStarted
  | StreamFinished

export type =Decompressor = Decompressor(
  private library: Library,
  private stream: =Stream,
  private inflateFn: =InflateFunction,
  private endFn: =EndFunction,
  private scratch: =Buffer,
  private maximumOutputBytes: Int,
  private totalOutputBytes: Int,
  private phase: StreamPhase,
)

export type =DecompressStep =
  | KernelDecompressedChunk(decompressor: =Decompressor, output: Bytes)
  | KernelDecompressFailed(error: KernelError)

type =DrainCompressResult =
  | DrainCompressOk(compressor: =Compressor, chunks: List<Bytes>)
  | DrainCompressFailed(error: KernelError)

type =DrainInflateResult =
  | DrainInflateOk(decompressor: =Decompressor, chunks: List<Bytes>)
  | DrainInflateFailed(error: KernelError)

let libraryCandidates: List<String> = [
  "/opt/homebrew/opt/zlib/lib/libz.1.dylib",
  "/opt/homebrew/lib/libz.1.dylib",
  "/usr/local/opt/zlib/lib/libz.1.dylib",
  "/usr/local/lib/libz.1.dylib",
  "/usr/lib/libz.1.dylib",
  "libz.1.dylib",
  "libz.dylib",
  "libz.so.1",
  "libz.so",
]

function exactAdd(left: Int, right: Int, message: String): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

function exactSub(left: Int, right: Int, message: String): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

/// `dlerror` forgets the failure it reports, so one read leaves only the next
/// loader call's own failure pending.
function clearLoaderError(): void {
  return match loaderError() == noLoaderError {
    true => void,
    false => void,
  }
}

function openWithPrefix(candidates: List<String>, prefix: String): Result<Library, KernelError> {
  return match candidates {
    [] => Err(KernelError(message: prefix + ": system zlib is unavailable")),
    [candidate, ...rest] => {
      clearLoaderError()
      let mode = match loadImmediately.value + keepLocal.value {
        Ok(value) => CInt(value: value),
        Err(_) => panic("gzip loader flags overflow"),
      }
      let library = openLibrary(path: *candidate, mode: mode)
      let error = loaderError()
      if (library != noLibrary && error == noLoaderError) {
        produce Ok(library)
      } else {
        if (library != noLibrary) {
          let status = closeLibrary(library: library).value
          if (status != 0) {
            produce Err(KernelError(message: prefix + ": dlclose failed for rejected zlib candidate"))
          } else {
            produce openWithPrefix(candidates: rest, prefix: prefix)
          }
        } else {
          produce openWithPrefix(candidates: rest, prefix: prefix)
        }
      }
    },
  }
}

function open(candidates: List<String>): Result<Library, KernelError> {
  return openWithPrefix(candidates: candidates, prefix: "gzip.compress")
}

function symbolWithPrefix(library: Library, name: String, prefix: String): Result<Symbol, KernelError> {
  clearLoaderError()
  let found = findSymbol(library: library, name: *name)
  let error = loaderError()
  return if (found != noSymbol && error == noLoaderError) {
    produce Ok(found)
  } else {
    produce Err(KernelError(message: prefix + ": system zlib is missing symbol " + name))
  }
}

function symbol(library: Library, name: String): Result<Symbol, KernelError> {
  return symbolWithPrefix(library: library, name: name, prefix: "gzip.compress")
}

function loadSymbols(library: Library): Result<Symbols, KernelError> {
  let version = try symbol(library: library, name: "zlibVersion")
  let init = try symbol(library: library, name: "deflateInit2_")
  let bound = try symbol(library: library, name: "deflateBound")
  let deflate = try symbol(library: library, name: "deflate")
  let end = try symbol(library: library, name: "deflateEnd")
  return Ok(Symbols(version: version, init: init, bound: bound, deflate: deflate, end: end))
}

function loadDeflateStreamSymbols(library: Library): Result<DeflateStreamSymbols, KernelError> {
  let version = try symbolWithPrefix(library: library, name: "zlibVersion", prefix: "gzip.compress")
  let init = try symbolWithPrefix(library: library, name: "deflateInit2_", prefix: "gzip.compress")
  let deflate = try symbolWithPrefix(library: library, name: "deflate", prefix: "gzip.compress")
  let end = try symbolWithPrefix(library: library, name: "deflateEnd", prefix: "gzip.compress")
  return Ok(DeflateStreamSymbols(version: version, init: init, deflate: deflate, end: end))
}

function loadInflateStreamSymbols(library: Library): Result<InflateStreamSymbols, KernelError> {
  let version = try symbolWithPrefix(library: library, name: "zlibVersion", prefix: "gzip.decompress")
  let init = try symbolWithPrefix(library: library, name: "inflateInit2_", prefix: "gzip.decompress")
  let inflate = try symbolWithPrefix(library: library, name: "inflate", prefix: "gzip.decompress")
  let end = try symbolWithPrefix(library: library, name: "inflateEnd", prefix: "gzip.decompress")
  return Ok(InflateStreamSymbols(version: version, init: init, inflate: inflate, end: end))
}

function allocateBufferWithPrefix(capacity: Int, prefix: String): Result<=Buffer, KernelError> {
  let allocated = exactAdd(left: capacity, right: 1, message: "gzip buffer allocation overflow")
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =storage = allocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      release(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(KernelError(message: prefix + ": host buffer allocation failed"))
    },
    PresentStorage(=present) => Ok(Buffer(storage: present, reservation: reservation, capacity: capacity)),
  }
}

function allocateBuffer(capacity: Int): Result<=Buffer, KernelError> {
  return allocateBufferWithPrefix(capacity: capacity, prefix: "gzip.compress")
}

function releaseBuffer(buffer: =Buffer): void {
  let Buffer(=storage, =reservation, _) = buffer
  release(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function zlibErrorWithPrefix(prefix: String, operation: String, status: Int): KernelError {
  let detail = if (status == 0) {
    produce "Z_OK: stream did not finish"
  } else if (status == 1) {
    produce "Z_STREAM_END: unexpected completed stream"
  } else if (status == 2) {
    produce "Z_NEED_DICT: unexpected dictionary request"
  } else if (status == -1) {
    produce "Z_ERRNO: host I/O failure"
  } else if (status == -2) {
    produce "Z_STREAM_ERROR: invalid stream state or configuration"
  } else if (status == -3) {
    produce "Z_DATA_ERROR: invalid data or unfinished stream"
  } else if (status == -4) {
    produce "Z_MEM_ERROR: zlib allocation failed"
  } else if (status == -5) {
    produce "Z_BUF_ERROR: insufficient output space or no progress"
  } else if (status == -6) {
    produce "Z_VERSION_ERROR: incompatible zlib version or z_stream ABI"
  } else {
    produce "unknown zlib status " + int.toString(of: status)
  }
  return KernelError(message: prefix + ": " + operation + ": " + detail)
}

function zlibError(operation: String, status: Int): KernelError {
  return zlibErrorWithPrefix(prefix: "gzip.compress", operation: operation, status: status)
}

// Both failures are retained if cleanup fails after a primary error.
function withCleanup(result: Result<Bytes, KernelError>, status: Int): Result<Bytes, KernelError> {
  if (status == zOk) {
    return result
  }
  let error = zlibError(operation: "deflateEnd", status: status)
  return match result {
    Ok(_) => Err(error),
    Err(primary) => Err(KernelError(message: primary.message + "; " + error.message)),
  }
}

function withErrorDetail(primary: KernelError, extra: String): KernelError {
  return KernelError(message: primary.message + "; " + extra)
}

/// Whether zlib may report an unfinished stream when a compressor is released.
type DeflateEnd =
  | IncompleteAllowed
  | CompleteRequired

function destroyCompressor(compressor: =Compressor, end: DeflateEnd): Result<Int, KernelError> {
  let Compressor(library, =stream, =deflateFn, =endFn, =scratch) = compressor
  let ended = callEnd(fn: *endFn, stream: *stream).value
  endStream(of: stream)
  endDeflate(fn: deflateFn)
  endFinish(fn: endFn)
  releaseBuffer(buffer: scratch)
  let closed = closeLibrary(library: library).value
  let endOk = ended == zOk || (end == IncompleteAllowed && ended == zDataError)
  if (endOk && closed == 0) {
    return Ok(0)
  }
  if (!endOk && closed != 0) {
    return Err(withErrorDetail(
      primary: zlibErrorWithPrefix(prefix: "gzip.compress", operation: "deflateEnd", status: ended),
      extra: "dlclose failed for system zlib",
    ))
  }
  if (!endOk) {
    return Err(zlibErrorWithPrefix(prefix: "gzip.compress", operation: "deflateEnd", status: ended))
  }
  return Err(KernelError(message: "gzip.compress: dlclose failed for system zlib"))
}

function destroyDecompressor(decompressor: =Decompressor): Result<Int, KernelError> {
  let Decompressor(library, =stream, =inflateFn, =endFn, =scratch, _, _, _) = decompressor
  let ended = callEnd(fn: *endFn, stream: *stream).value
  endStream(of: stream)
  endInflate(fn: inflateFn)
  endFinish(fn: endFn)
  releaseBuffer(buffer: scratch)
  let closed = closeLibrary(library: library).value
  if (ended == zOk && closed == 0) {
    return Ok(0)
  }
  if (ended != zOk && closed != 0) {
    return Err(withErrorDetail(
      primary: zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflateEnd", status: ended),
      extra: "dlclose failed for system zlib",
    ))
  }
  if (ended != zOk) {
    return Err(zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflateEnd", status: ended))
  }
  return Err(KernelError(message: "gzip.decompress: dlclose failed for system zlib"))
}

function failCompressor(compressor: =Compressor, primary: KernelError): KernelError {
  return match destroyCompressor(compressor: compressor, end: IncompleteAllowed) {
    Ok(_) => primary,
    Err(cleanup) => withErrorDetail(primary: primary, extra: cleanup.message),
  }
}

function failDecompressor(decompressor: =Decompressor, primary: KernelError): KernelError {
  return match destroyDecompressor(decompressor: decompressor) {
    Ok(_) => primary,
    Err(cleanup) => withErrorDetail(primary: primary, extra: cleanup.message),
  }
}

/// Produce one complete gzip member. Reject input above 64 MiB before loading
/// zlib or allocating host buffers. Output capacity is selected by deflateBound.
export function compress(bytes: Bytes, level: Int): Result<Bytes, KernelError> {
  let length = byteModule.length(of: bytes)
  try requireInputLength(value: length)
  let result = match open(candidates: libraryCandidates) {
    Err(error) => Err(error),
    Ok(library) => {
      let compressed = match loadSymbols(library: library) {
        Err(error) => Err(error),
        Ok(symbols) => {
          let =versionFn = versionFunction(of: symbols.version)
          let =initFn = initFunction(of: symbols.init)
          let =boundFn = boundFunction(of: symbols.bound)
          let =deflateFn = deflateFunction(of: symbols.deflate)
          let =endFn = finishFunction(of: symbols.end)
          let version = callVersion(fn: *versionFn)
          let =stream = makeStream()
          // zeroed zalloc/zfree/opaque deliberately select zlib's malloc/free allocator.
          let initialized = if (version == noVersion) {
            produce -6
          } else {
            produce callInit(
              fn: *initFn, stream: *stream, level: CInt(value: level),
              method: CInt(value: zDeflated), windowBits: CInt(value: gzipWindowBits),
              memLevel: CInt(value: memoryLevel), strategy: CInt(value: zDefaultStrategy),
              version: version, streamBytes: streamSize,
            ).value
          }
          let result = if (initialized != zOk) {
            // zlib leaves state NULL on init failure; deflateEnd must still be called.
            let ended = callEnd(fn: *endFn, stream: *stream).value
            let primary = Err(zlibError(operation: "deflateInit2_", status: initialized))
            produce if (ended == zStreamError) { produce primary } else { produce withCleanup(result: primary, status: ended) }
          } else {
            let bound = callBound(fn: *boundFn, stream: *stream, inputLength: CULong(value: length)).value
            if (bound < 18 || bound > 4294967295) {
              let ended = callEnd(fn: *endFn, stream: *stream).value
              produce withCleanup(result: Err(KernelError(message: "gzip.compress: deflateBound is outside the output ABI range")), status: ended)
            } else {
              produce match allocateBuffer(capacity: length) {
                Err(error) => {
                  let ended = callEnd(fn: *endFn, stream: *stream).value
                  produce withCleanup(result: Err(error), status: ended)
                },
                Ok(=input) => match allocateBuffer(capacity: bound) {
                  Err(error) => {
                    let ended = callEnd(fn: *endFn, stream: *stream).value
                    releaseBuffer(buffer: input)
                    produce withCleanup(result: Err(error), status: ended)
                  },
                  Ok(=output) => {
                    let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
                    let Buffer(=outputStorage, =outputReservation, outputCapacity) = output
                    let inputPointer = copy(destination: *inputStorage, source: *bytes, count: HostSize(value: length))
                    let outputPointer = filledPointer(destination: *outputStorage, value: CInt(value: 0), count: HostSize(value: 1))
                    setInput(of: *stream, to: inputPointer)
                    setInputLength(of: *stream, to: CUInt(value: length))
                    setOutput(of: *stream, to: outputPointer)
                    setOutputLength(of: *stream, to: CUInt(value: bound))
                    let status = callDeflate(fn: *deflateFn, stream: *stream, flush: CInt(value: zFinish)).value
                    let written = writtenBytes(of: *stream).value
                    let remaining = remainingInput(of: *stream).value
                    let ended = callEnd(fn: *endFn, stream: *stream).value
                    releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
                    if (status != zStreamEnd || remaining != 0 || written < 18 || written > bound || ended != zOk) {
                      releaseBuffer(buffer: Buffer(storage: outputStorage, reservation: outputReservation, capacity: outputCapacity))
                      produce if (status != zStreamEnd) {
                        produce withCleanup(result: Err(zlibError(operation: "deflate(Z_FINISH)", status: status)), status: ended)
                      } else if (remaining != 0 || written < 18 || written > bound) {
                        produce withCleanup(result: Err(KernelError(message: "gzip.compress: zlib returned an incomplete or invalid gzip member")), status: ended)
                      } else {
                        produce Err(zlibError(operation: "deflateEnd", status: ended))
                      }
                    } else {
                      fill(destination: *outputStorage atBytes written, value: CInt(value: 0), count: HostSize(value: 1))
                      produce Ok(byteModule.adoptStorage(storage: outputStorage, initializedBytes: written, reservation: outputReservation))
                    }
                  },
                },
              }
            }
          }
          endStream(of: stream)
          endVersion(fn: versionFn)
          endInit(fn: initFn)
          endBound(fn: boundFn)
          endDeflate(fn: deflateFn)
          endFinish(fn: endFn)
          produce result
        },
      }
      let closed = closeLibrary(library: library).value
      produce if (closed == 0) {
        produce compressed
      } else {
        produce match compressed {
          Ok(_) => Err(KernelError(message: "gzip.compress: dlclose failed for system zlib")),
          Err(primary) => Err(KernelError(message: primary.message + "; dlclose failed for system zlib")),
        }
      }
    },
  }
  return result
}

/// Start a linear streaming compressor for gzip (31), zlib (15), or raw deflate (-15).
export function startCompress(level: Int, windowBits: Int): Result<=Compressor, KernelError> {
  return match openWithPrefix(candidates: libraryCandidates, prefix: "gzip.compress") {
    Err(error) => Err(error),
    Ok(library) => match loadDeflateStreamSymbols(library: library) {
      Err(error) => {
        let closed = closeLibrary(library: library).value
        produce Err(if (closed == 0) {
          produce error
        } else {
          produce withErrorDetail(primary: error, extra: "dlclose failed for system zlib")
        })
      },
      Ok(symbols) => {
        let =versionFn = versionFunction(of: symbols.version)
        let =initFn = initFunction(of: symbols.init)
        let =deflateFn = deflateFunction(of: symbols.deflate)
        let =endFn = finishFunction(of: symbols.end)
        let version = callVersion(fn: *versionFn)
        endVersion(fn: versionFn)
        let =stream = makeStream()
        let initialized = if (version == noVersion) {
          produce -6
        } else {
          produce callInit(
            fn: *initFn, stream: *stream, level: CInt(value: level),
            method: CInt(value: zDeflated), windowBits: CInt(value: windowBits),
            memLevel: CInt(value: memoryLevel), strategy: CInt(value: zDefaultStrategy),
            version: version, streamBytes: streamSize,
          ).value
        }
        endInit(fn: initFn)
        if (initialized != zOk) {
          let ended = callEnd(fn: *endFn, stream: *stream).value
          endStream(of: stream)
          endDeflate(fn: deflateFn)
          endFinish(fn: endFn)
          let closed = closeLibrary(library: library).value
          let primary = zlibErrorWithPrefix(prefix: "gzip.compress", operation: "deflateInit2_", status: initialized)
          let withEnd = if (ended == zOk || ended == zStreamError) {
            produce primary
          } else {
            produce withErrorDetail(
              primary: primary,
              extra: zlibErrorWithPrefix(prefix: "gzip.compress", operation: "deflateEnd", status: ended).message,
            )
          }
          produce Err(if (closed == 0) {
            produce withEnd
          } else {
            produce withErrorDetail(primary: withEnd, extra: "dlclose failed for system zlib")
          })
        } else {
          produce match allocateBufferWithPrefix(capacity: defaultScratchBytes, prefix: "gzip.compress") {
            Err(error) => {
              let ended = callEnd(fn: *endFn, stream: *stream).value
              endStream(of: stream)
              endDeflate(fn: deflateFn)
              endFinish(fn: endFn)
              let closed = closeLibrary(library: library).value
              let withEnd = if (ended == zOk || ended == zDataError) {
                produce error
              } else {
                produce withErrorDetail(
                  primary: error,
                  extra: zlibErrorWithPrefix(prefix: "gzip.compress", operation: "deflateEnd", status: ended).message,
                )
              }
              produce Err(if (closed == 0) {
                produce withEnd
              } else {
                produce withErrorDetail(primary: withEnd, extra: "dlclose failed for system zlib")
              })
            },
            Ok(=scratch) => Ok(Compressor(
              library: library,
              stream: stream,
              deflateFn: deflateFn,
              endFn: endFn,
              scratch: scratch,
            )),
          }
        }
      },
    },
  }
}

function drainDeflatePush(
  compressor: =Compressor,
  flush: Int,
  chunks: List<Bytes>,
): =DrainCompressResult {
  let Compressor(library, =stream, =deflateFn, =endFn, =scratch) = compressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let availBefore = remainingInput(of: *stream).value
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutput(of: *stream, to: outputPointer)
  setOutputLength(of: *stream, to: CUInt(value: scratchCapacity))
  let status = callDeflate(fn: *deflateFn, stream: *stream, flush: CInt(value: flush)).value
  let availAfter = remainingInput(of: *stream).value
  let outAfter = remainingOutput(of: *stream).value
  let produced = exactSub(left: scratchCapacity, right: outAfter, message: "gzip deflate output count underflow")
  if (status == zBufError && availBefore == 0 && produced == 0) {
    let =nextCompressor = Compressor(
      library: library,
      stream: stream,
      deflateFn: deflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return DrainCompressOk(compressor: nextCompressor, chunks: chunks)
  }
  if (status != zOk) {
    let =failedCompressor = Compressor(
      library: library,
      stream: stream,
      deflateFn: deflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return DrainCompressFailed(error: failCompressor(
      compressor: failedCompressor,
      primary: zlibErrorWithPrefix(
        prefix: "gzip.compress",
        operation: if (flush == zSyncFlush) {
          produce "deflate(Z_SYNC_FLUSH)"
        } else {
          produce "deflate(Z_NO_FLUSH)"
        },
        status: status,
      ),
    ))
  }
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBufferWithPrefix(capacity: produced, prefix: "gzip.compress") {
      Err(error) => Err(error),
      Ok(=destination) => {
        let Buffer(=destStorage, =destReservation, _) = destination
        copyStorage(destination: *destStorage, source: *scratchStorage, count: HostSize(value: produced))
        fill(destination: *destStorage atBytes produced, value: CInt(value: 0), count: HostSize(value: 1))
        produce Ok(byteModule.adoptStorage(storage: destStorage, initializedBytes: produced, reservation: destReservation))
      },
    }
  }
  return match copied {
    Err(error) => {
      let =failedCompressor = Compressor(
        library: library,
        stream: stream,
        deflateFn: deflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      produce DrainCompressFailed(error: failCompressor(compressor: failedCompressor, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let =nextCompressor = Compressor(
        library: library,
        stream: stream,
        deflateFn: deflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      if (availAfter > 0 || outAfter == 0) {
        if (availAfter == availBefore && produced == 0) {
          produce DrainCompressFailed(error: failCompressor(
            compressor: nextCompressor,
            primary: KernelError(message: "gzip.compress: deflate made no progress"),
          ))
        } else {
          produce drainDeflatePush(compressor: nextCompressor, flush: flush, chunks: nextChunks)
        }
      } else {
        produce DrainCompressOk(compressor: nextCompressor, chunks: nextChunks)
      }
    },
  }
}

function clearCompressorInput(compressor: =Compressor): =Compressor {
  let Compressor(library, =stream, =deflateFn, =endFn, =scratch) = compressor
  setInput(of: *stream, to: noPointer)
  setInputLength(of: *stream, to: CUInt(value: 0))
  return Compressor(
    library: library,
    stream: stream,
    deflateFn: deflateFn,
    endFn: endFn,
    scratch: scratch,
  )
}

function pushCompressSlices(
  compressor: =Compressor,
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  chunks: List<Bytes>,
): =CompressStep {
  if (offset >= totalLength) {
    return KernelCompressedChunk(
      compressor: compressor,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    )
  }
  let remaining = exactSub(left: totalLength, right: offset, message: "gzip compress slice remaining underflow")
  let pieceLength = if (remaining > inputSliceBytes) { produce inputSliceBytes } else { produce remaining }
  let piece = if (offset == 0 && pieceLength == totalLength) {
    produce chunk
  } else {
    produce byteModule.slice(
      of: chunk,
      from: offset,
      to: exactAdd(left: offset, right: pieceLength, message: "gzip compress slice end overflow"),
    )
  }
  return match allocateBufferWithPrefix(capacity: pieceLength, prefix: "gzip.compress") {
    Err(error) => KernelCompressFailed(error: failCompressor(compressor: compressor, primary: error)),
    Ok(=input) => {
      let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
      let inputPointer = copy(destination: *inputStorage, source: *piece, count: HostSize(value: pieceLength))
      let Compressor(library, =stream, =deflateFn, =endFn, =scratch) = compressor
      setInput(of: *stream, to: inputPointer)
      setInputLength(of: *stream, to: CUInt(value: pieceLength))
      let =armed = Compressor(
        library: library,
        stream: stream,
        deflateFn: deflateFn,
        endFn: endFn,
        scratch: scratch,
      )
      produce match drainDeflatePush(compressor: armed, flush: zNoFlush, chunks: chunks) {
        DrainCompressFailed(error) => {
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce KernelCompressFailed(error: error)
        },
        DrainCompressOk(=nextCompressor, nextChunks) => {
          let =cleared = clearCompressorInput(compressor: nextCompressor)
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce pushCompressSlices(
            compressor: cleared,
            chunk: chunk,
            offset: exactAdd(left: offset, right: pieceLength, message: "gzip compress offset overflow"),
            totalLength: totalLength,
            chunks: nextChunks,
          )
        },
      }
    },
  }
}

/// Feed one chunk into a streaming compressor. On error the compressor is
/// cleanly finalized and closed.
export function pushCompress(compressor: =Compressor, chunk: Bytes): =CompressStep {
  let length = byteModule.length(of: chunk)
  if (length == 0) {
    return KernelCompressedChunk(compressor: compressor, output: byteModule.empty)
  }
  return pushCompressSlices(
    compressor: compressor,
    chunk: chunk,
    offset: 0,
    totalLength: length,
    chunks: [],
  )
}

/// Emit everything compressed so far, ending on a byte boundary with an empty
/// stored block (`00 00 ff ff`). The stream stays open.
export function flushCompress(compressor: =Compressor): =CompressStep {
  return match drainDeflatePush(compressor: compressor, flush: zSyncFlush, chunks: []) {
    DrainCompressFailed(error) => KernelCompressFailed(error: error),
    DrainCompressOk(=flushed, chunks) => KernelCompressedChunk(
      compressor: flushed,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    ),
  }
}

function drainDeflateFinish(
  compressor: =Compressor,
  chunks: List<Bytes>,
): Result<Bytes, KernelError> {
  let Compressor(library, =stream, =deflateFn, =endFn, =scratch) = compressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  setInput(of: *stream, to: noPointer)
  setInputLength(of: *stream, to: CUInt(value: 0))
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutput(of: *stream, to: outputPointer)
  setOutputLength(of: *stream, to: CUInt(value: scratchCapacity))
  let status = callDeflate(fn: *deflateFn, stream: *stream, flush: CInt(value: zFinish)).value
  let outAfter = remainingOutput(of: *stream).value
  let produced = exactSub(left: scratchCapacity, right: outAfter, message: "gzip finish output count underflow")
  if (status != zOk && status != zStreamEnd && !(status == zBufError && produced > 0)) {
    let =failed = Compressor(
      library: library,
      stream: stream,
      deflateFn: deflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return Err(failCompressor(
      compressor: failed,
      primary: zlibErrorWithPrefix(prefix: "gzip.compress", operation: "deflate(Z_FINISH)", status: status),
    ))
  }
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBufferWithPrefix(capacity: produced, prefix: "gzip.compress") {
      Err(error) => Err(error),
      Ok(=destination) => {
        let Buffer(=destStorage, =destReservation, _) = destination
        copyStorage(destination: *destStorage, source: *scratchStorage, count: HostSize(value: produced))
        fill(destination: *destStorage atBytes produced, value: CInt(value: 0), count: HostSize(value: 1))
        produce Ok(byteModule.adoptStorage(storage: destStorage, initializedBytes: produced, reservation: destReservation))
      },
    }
  }
  return match copied {
    Err(error) => {
      let =failed = Compressor(
        library: library,
        stream: stream,
        deflateFn: deflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      produce Err(failCompressor(compressor: failed, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let =nextCompressor = Compressor(
        library: library,
        stream: stream,
        deflateFn: deflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      if (status == zStreamEnd) {
        produce match destroyCompressor(compressor: nextCompressor, end: CompleteRequired) {
          Ok(_) => Ok(byteModule.concatAll(chunks: list.reverse(of: nextChunks))),
          Err(error) => Err(error),
        }
      } else {
        produce drainDeflateFinish(compressor: nextCompressor, chunks: nextChunks)
      }
    },
  }
}

/// Finish a streaming compressor (flushes Z_FINISH, emits trailer, cleans up).
export function finishCompress(compressor: =Compressor): Result<Bytes, KernelError> {
  return drainDeflateFinish(compressor: compressor, chunks: [])
}

/// Abort a streaming compressor and release all native resources.
export function abortCompress(compressor: =Compressor): void {
  match destroyCompressor(compressor: compressor, end: IncompleteAllowed) {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// One-shot compression for any supported zlib windowBits format.
export function compressWithFormat(bytes: Bytes, level: Int, windowBits: Int): Result<Bytes, KernelError> {
  try requireInputLength(value: byteModule.length(of: bytes))
  return match startCompress(level: level, windowBits: windowBits) {
    Err(error) => Err(error),
    Ok(=compressor) => match pushCompress(compressor: compressor, chunk: bytes) {
      KernelCompressFailed(error) => Err(error),
      KernelCompressedChunk(=nextCompressor, head) => match finishCompress(compressor: nextCompressor) {
        Err(error) => Err(error),
        Ok(tail) => Ok(if (byteModule.length(of: head) == 0) {
          produce tail
        } else if (byteModule.length(of: tail) == 0) {
          produce head
        } else {
          produce byteModule.concat(left: head, right: tail)
        }),
      },
    },
  }
}

/// Start a linear streaming decompressor with mandatory output cap.
export function startDecompress(windowBits: Int, maximumOutputBytes: Int): Result<=Decompressor, KernelError> {
  if (maximumOutputBytes < 0) {
    return Err(KernelError(message: "gzip.decompress: maximumOutputBytes must be non-negative"))
  }
  let scratchCapacity = if (maximumOutputBytes >= defaultScratchBytes) {
    produce defaultScratchBytes
  } else {
    produce exactAdd(left: maximumOutputBytes, right: 1, message: "gzip decompress scratch size overflow")
  }
  return match openWithPrefix(candidates: libraryCandidates, prefix: "gzip.decompress") {
    Err(error) => Err(error),
    Ok(library) => match loadInflateStreamSymbols(library: library) {
      Err(error) => {
        let closed = closeLibrary(library: library).value
        produce Err(if (closed == 0) {
          produce error
        } else {
          produce withErrorDetail(primary: error, extra: "dlclose failed for system zlib")
        })
      },
      Ok(symbols) => {
        let =versionFn = versionFunction(of: symbols.version)
        let =initFn = inflateInitFunction(of: symbols.init)
        let =inflateFn = inflateFunction(of: symbols.inflate)
        let =endFn = finishFunction(of: symbols.end)
        let version = callVersion(fn: *versionFn)
        endVersion(fn: versionFn)
        let =stream = makeStream()
        let initialized = if (version == noVersion) {
          produce -6
        } else {
          produce callInflateInit(
            fn: *initFn, stream: *stream, windowBits: CInt(value: windowBits),
            version: version, streamBytes: streamSize,
          ).value
        }
        endInflateInit(fn: initFn)
        if (initialized != zOk) {
          let ended = callEnd(fn: *endFn, stream: *stream).value
          endStream(of: stream)
          endInflate(fn: inflateFn)
          endFinish(fn: endFn)
          let closed = closeLibrary(library: library).value
          let primary = zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflateInit2_", status: initialized)
          let withEnd = if (ended == zOk || ended == zStreamError) {
            produce primary
          } else {
            produce withErrorDetail(
              primary: primary,
              extra: zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflateEnd", status: ended).message,
            )
          }
          produce Err(if (closed == 0) {
            produce withEnd
          } else {
            produce withErrorDetail(primary: withEnd, extra: "dlclose failed for system zlib")
          })
        } else {
          produce match allocateBufferWithPrefix(capacity: scratchCapacity, prefix: "gzip.decompress") {
            Err(error) => {
              let ended = callEnd(fn: *endFn, stream: *stream).value
              endStream(of: stream)
              endInflate(fn: inflateFn)
              endFinish(fn: endFn)
              let closed = closeLibrary(library: library).value
              let withEnd = if (ended == zOk) {
                produce error
              } else {
                produce withErrorDetail(
                  primary: error,
                  extra: zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflateEnd", status: ended).message,
                )
              }
              produce Err(if (closed == 0) {
                produce withEnd
              } else {
                produce withErrorDetail(primary: withEnd, extra: "dlclose failed for system zlib")
              })
            },
            Ok(=scratch) => Ok(Decompressor(
              library: library,
              stream: stream,
              inflateFn: inflateFn,
              endFn: endFn,
              scratch: scratch,
              maximumOutputBytes: maximumOutputBytes,
              totalOutputBytes: 0,
              phase: StreamEmpty,
            )),
          }
        }
      },
    },
  }
}

/// Whether the caller holds input beyond the current slice.
type RemainingInput =
  | MoreSlices
  | LastSlice

function drainInflatePush(
  decompressor: =Decompressor,
  remaining: RemainingInput,
  chunks: List<Bytes>,
): =DrainInflateResult {
  let Decompressor(
    library,
    =stream,
    =inflateFn,
    =endFn,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    phase,
  ) = decompressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let availBefore = remainingInput(of: *stream).value
  let remainingBudget = exactSub(
    left: maximumOutputBytes,
    right: totalOutputBytes,
    message: "gzip decompress output budget underflow",
  )
  let stepCapacity = if (remainingBudget >= scratchCapacity) {
    produce scratchCapacity
  } else {
    produce exactAdd(left: remainingBudget, right: 1, message: "gzip decompress step capacity overflow")
  }
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutput(of: *stream, to: outputPointer)
  setOutputLength(of: *stream, to: CUInt(value: stepCapacity))
  let status = callInflate(fn: *inflateFn, stream: *stream, flush: CInt(value: zNoFlush)).value
  let availAfter = remainingInput(of: *stream).value
  let outAfter = remainingOutput(of: *stream).value
  let produced = exactSub(left: stepCapacity, right: outAfter, message: "gzip inflate output count underflow")
  if (status == zBufError && availBefore == 0 && produced == 0) {
    let =nextDecompressor = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: phase,
    )
    return DrainInflateOk(decompressor: nextDecompressor, chunks: chunks)
  }
  if (status != zOk && status != zStreamEnd) {
    let =failed = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: phase,
    )
    return DrainInflateFailed(error: failDecompressor(
      decompressor: failed,
      primary: zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflate", status: status),
    ))
  }
  if (produced > remainingBudget) {
    let =failed = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: phase,
    )
    return DrainInflateFailed(error: failDecompressor(
      decompressor: failed,
      primary: KernelError(message: "gzip.decompress: output exceeded maximumOutputBytes (" + int.toString(of: maximumOutputBytes) + ")"),
    ))
  }
  if (status == zStreamEnd && (availAfter > 0 || remaining == MoreSlices)) {
    let =failed = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: StreamFinished,
    )
    return DrainInflateFailed(error: failDecompressor(
      decompressor: failed,
      primary: KernelError(message: "gzip.decompress: trailing data after end of compressed stream"),
    ))
  }
  let nextTotal = exactAdd(left: totalOutputBytes, right: produced, message: "gzip decompress total output overflow")
  let nextFinished = status == zStreamEnd
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBufferWithPrefix(capacity: produced, prefix: "gzip.decompress") {
      Err(error) => Err(error),
      Ok(=destination) => {
        let Buffer(=destStorage, =destReservation, _) = destination
        copyStorage(destination: *destStorage, source: *scratchStorage, count: HostSize(value: produced))
        fill(destination: *destStorage atBytes produced, value: CInt(value: 0), count: HostSize(value: 1))
        produce Ok(byteModule.adoptStorage(storage: destStorage, initializedBytes: produced, reservation: destReservation))
      },
    }
  }
  return match copied {
    Err(error) => {
      let =failed = Decompressor(
        library: library,
        stream: stream,
        inflateFn: inflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        phase: nextFinished ? StreamFinished : phase,
      )
      produce DrainInflateFailed(error: failDecompressor(decompressor: failed, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let =nextDecompressor = Decompressor(
        library: library,
        stream: stream,
        inflateFn: inflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        phase: nextFinished ? StreamFinished : phase,
      )
      if (nextFinished) {
        produce DrainInflateOk(decompressor: nextDecompressor, chunks: nextChunks)
      } else if (availAfter > 0 || outAfter == 0) {
        if (availAfter == availBefore && produced == 0) {
          produce DrainInflateFailed(error: failDecompressor(
            decompressor: nextDecompressor,
            primary: KernelError(message: "gzip.decompress: inflate made no progress"),
          ))
        } else {
          produce drainInflatePush(decompressor: nextDecompressor, remaining: remaining, chunks: nextChunks)
        }
      } else {
        produce DrainInflateOk(decompressor: nextDecompressor, chunks: nextChunks)
      }
    },
  }
}

function clearDecompressorInput(decompressor: =Decompressor): =Decompressor {
  let Decompressor(
    library,
    =stream,
    =inflateFn,
    =endFn,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    phase,
  ) = decompressor
  setInput(of: *stream, to: noPointer)
  setInputLength(of: *stream, to: CUInt(value: 0))
  return Decompressor(
    library: library,
    stream: stream,
    inflateFn: inflateFn,
    endFn: endFn,
    scratch: scratch,
    maximumOutputBytes: maximumOutputBytes,
    totalOutputBytes: totalOutputBytes,
    phase: phase,
  )
}

function pushDecompressSlices(
  decompressor: =Decompressor,
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  chunks: List<Bytes>,
): =DecompressStep {
  if (offset >= totalLength) {
    return KernelDecompressedChunk(
      decompressor: decompressor,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    )
  }
  let Decompressor(
    library,
    =stream,
    =inflateFn,
    =endFn,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    phase,
  ) = decompressor
  if (phase == StreamFinished) {
    let =failed = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: scratch,
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: StreamFinished,
    )
    return KernelDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: KernelError(message: "gzip.decompress: trailing data after end of compressed stream"),
    ))
  }
  let remaining = exactSub(left: totalLength, right: offset, message: "gzip decompress slice remaining underflow")
  let pieceLength = if (remaining > inputSliceBytes) { produce inputSliceBytes } else { produce remaining }
  let nextOffset = exactAdd(left: offset, right: pieceLength, message: "gzip decompress slice end overflow")
  let following = nextOffset < totalLength ? MoreSlices : LastSlice
  let piece = if (offset == 0 && pieceLength == totalLength) {
    produce chunk
  } else {
    produce byteModule.slice(of: chunk, from: offset, to: nextOffset)
  }
  return match allocateBufferWithPrefix(capacity: pieceLength, prefix: "gzip.decompress") {
    Err(error) => {
      let =failed = Decompressor(
        library: library,
        stream: stream,
        inflateFn: inflateFn,
        endFn: endFn,
        scratch: scratch,
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: totalOutputBytes,
        phase: StreamStarted,
      )
      produce KernelDecompressFailed(error: failDecompressor(decompressor: failed, primary: error))
    },
    Ok(=input) => {
      let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
      let inputPointer = copy(destination: *inputStorage, source: *piece, count: HostSize(value: pieceLength))
      setInput(of: *stream, to: inputPointer)
      setInputLength(of: *stream, to: CUInt(value: pieceLength))
      let =armed = Decompressor(
        library: library,
        stream: stream,
        inflateFn: inflateFn,
        endFn: endFn,
        scratch: scratch,
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: totalOutputBytes,
        phase: StreamStarted,
      )
      produce match drainInflatePush(decompressor: armed, remaining: following, chunks: chunks) {
        DrainInflateFailed(error) => {
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce KernelDecompressFailed(error: error)
        },
        DrainInflateOk(=nextDecompressor, nextChunks) => {
          let =cleared = clearDecompressorInput(decompressor: nextDecompressor)
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce pushDecompressSlices(
            decompressor: cleared,
            chunk: chunk,
            offset: nextOffset,
            totalLength: totalLength,
            chunks: nextChunks,
          )
        },
      }
    },
  }
}

/// Feed one chunk into a streaming decompressor, enforcing maximumOutputBytes
/// on every inflate iteration and rejecting trailing garbage after stream end.
export function pushDecompress(decompressor: =Decompressor, chunk: Bytes): =DecompressStep {
  let length = byteModule.length(of: chunk)
  if (length == 0) {
    return KernelDecompressedChunk(decompressor: decompressor, output: byteModule.empty)
  }
  return pushDecompressSlices(
    decompressor: decompressor,
    chunk: chunk,
    offset: 0,
    totalLength: length,
    chunks: [],
  )
}

function drainInflateFinish(
  decompressor: =Decompressor,
  chunks: List<Bytes>,
): Result<Bytes, KernelError> {
  let Decompressor(
    library,
    =stream,
    =inflateFn,
    =endFn,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    phase,
  ) = decompressor
  if (phase == StreamFinished) {
    let =done = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: scratch,
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: StreamFinished,
    )
    return match destroyDecompressor(decompressor: done) {
      Ok(_) => Ok(byteModule.concatAll(chunks: list.reverse(of: chunks))),
      Err(error) => Err(error),
    }
  }
  if (phase == StreamEmpty) {
    let =emptyFail = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: scratch,
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: StreamEmpty,
    )
    return Err(failDecompressor(
      decompressor: emptyFail,
      primary: KernelError(message: "gzip.decompress: truncated or empty compressed stream"),
    ))
  }
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let remainingBudget = exactSub(
    left: maximumOutputBytes,
    right: totalOutputBytes,
    message: "gzip decompress finish budget underflow",
  )
  let stepCapacity = if (remainingBudget >= scratchCapacity) {
    produce scratchCapacity
  } else {
    produce exactAdd(left: remainingBudget, right: 1, message: "gzip decompress finish step overflow")
  }
  setInput(of: *stream, to: noPointer)
  setInputLength(of: *stream, to: CUInt(value: 0))
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutput(of: *stream, to: outputPointer)
  setOutputLength(of: *stream, to: CUInt(value: stepCapacity))
  let status = callInflate(fn: *inflateFn, stream: *stream, flush: CInt(value: zFinish)).value
  let outAfter = remainingOutput(of: *stream).value
  let produced = exactSub(left: stepCapacity, right: outAfter, message: "gzip inflate finish output underflow")
  if (status != zOk && status != zStreamEnd && !(status == zBufError && produced > 0)) {
    let =failed = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: phase,
    )
    let primary = if (status == zBufError) {
      produce KernelError(message: "gzip.decompress: truncated or incomplete compressed stream")
    } else {
      produce zlibErrorWithPrefix(prefix: "gzip.decompress", operation: "inflate(Z_FINISH)", status: status)
    }
    return Err(failDecompressor(decompressor: failed, primary: primary))
  }
  if (produced > remainingBudget) {
    let =failed = Decompressor(
      library: library,
      stream: stream,
      inflateFn: inflateFn,
      endFn: endFn,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      phase: phase,
    )
    return Err(failDecompressor(
      decompressor: failed,
      primary: KernelError(message: "gzip.decompress: output exceeded maximumOutputBytes (" + int.toString(of: maximumOutputBytes) + ")"),
    ))
  }
  let nextTotal = exactAdd(left: totalOutputBytes, right: produced, message: "gzip decompress finish total overflow")
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBufferWithPrefix(capacity: produced, prefix: "gzip.decompress") {
      Err(error) => Err(error),
      Ok(=destination) => {
        let Buffer(=destStorage, =destReservation, _) = destination
        copyStorage(destination: *destStorage, source: *scratchStorage, count: HostSize(value: produced))
        fill(destination: *destStorage atBytes produced, value: CInt(value: 0), count: HostSize(value: 1))
        produce Ok(byteModule.adoptStorage(storage: destStorage, initializedBytes: produced, reservation: destReservation))
      },
    }
  }
  return match copied {
    Err(error) => {
      let =failed = Decompressor(
        library: library,
        stream: stream,
        inflateFn: inflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        phase: status == zStreamEnd ? StreamFinished : phase,
      )
      produce Err(failDecompressor(decompressor: failed, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let =nextDecompressor = Decompressor(
        library: library,
        stream: stream,
        inflateFn: inflateFn,
        endFn: endFn,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        phase: status == zStreamEnd ? StreamFinished : phase,
      )
      if (status == zStreamEnd) {
        produce match destroyDecompressor(decompressor: nextDecompressor) {
          Ok(_) => Ok(byteModule.concatAll(chunks: list.reverse(of: nextChunks))),
          Err(error) => Err(error),
        }
      } else if (produced == 0) {
        produce Err(failDecompressor(
          decompressor: nextDecompressor,
          primary: KernelError(message: "gzip.decompress: truncated or incomplete compressed stream"),
        ))
      } else {
        produce drainInflateFinish(decompressor: nextDecompressor, chunks: nextChunks)
      }
    },
  }
}

/// Finish a streaming decompressor, verifying Z_STREAM_END was reached.
export function finishDecompress(decompressor: =Decompressor): Result<Bytes, KernelError> {
  return drainInflateFinish(decompressor: decompressor, chunks: [])
}

/// Abort a streaming decompressor and release all native resources.
export function abortDecompress(decompressor: =Decompressor): void {
  match destroyDecompressor(decompressor: decompressor) {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// One-shot decompression with mandatory output bound.
export function decompressWithFormat(
  bytes: Bytes,
  windowBits: Int,
  maximumOutputBytes: Int,
): Result<Bytes, KernelError> {
  return match startDecompress(windowBits: windowBits, maximumOutputBytes: maximumOutputBytes) {
    Err(error) => Err(error),
    Ok(=decompressor) => match pushDecompress(decompressor: decompressor, chunk: bytes) {
      KernelDecompressFailed(error) => Err(error),
      KernelDecompressedChunk(=nextDecompressor, head) => match finishDecompress(decompressor: nextDecompressor) {
        Err(error) => Err(error),
        Ok(tail) => Ok(if (byteModule.length(of: head) == 0) {
          produce tail
        } else if (byteModule.length(of: tail) == 0) {
          produce head
        } else {
          produce byteModule.concat(left: head, right: tail)
        }),
      },
    },
  }
}

// Shared by the production boundary and the native negative-space test, so
// over-limit rejection can be exercised without materializing a huge input.
function requireInputLength(value: Int): Result<void, KernelError> {
  if (value < 0 || value > maximumInputBytes) {
    return Err(KernelError(message: "gzip.compress: input must fit within 64 MiB"))
  }
  return Ok(void)
}
