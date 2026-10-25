// RFC 1952 gzip members over the runtime-loaded system zlib ABI. No zlib
// headers or link-time dependency. All buffer owners outlive deflateEnd.
import "uno:bytes" as byteModule
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:managed_storage" as managedStorage
import { type =Storage, type =Reservation, NullStorage, PresentStorage } from "uno:managed_storage"

export type KernelError = KernelError(message: String)

let maximumInputBytes: Int = 67108864
let zDeflated: Int = 8
let gzipWindowBits: Int = 31
let memoryLevel: Int = 8
let zDefaultStrategy: Int = 0
let zFinish: Int = 4
let zOk: Int = 0
let zStreamEnd: Int = 1
let zStreamError: Int = -2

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
  constant "RTLD_NOW" as loadImmediately: CInt
  constant "RTLD_LOCAL" as keepLocal: CInt

  // zlib's stable public z_stream layout (zlib.h). Pointer fields are opaque
  // observations; their storage owners remain live until deflateEnd. The ABI
  // handshake below supplies the loaded version and this layout's actual size.
  storage "struct z_stream_s" as =Stream {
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
    get "total_out" as writtenBytes(of: *Stream): CULong
    end as endStream(of: =Stream): void
  }

  constant "(int)sizeof(struct z_stream_s)" as streamSize: CInt

  function type "const char *(*)(void)" as =VersionFunction {
    symbol as versionFunction(of: Symbol): =VersionFunction
    call as callVersion(fn: *=VersionFunction): Version
    end as endVersion(fn: =VersionFunction): void
  }
  function type "int (*)(struct z_stream_s *, int, int, int, int, int, const char *, int)" as =InitFunction {
    symbol as initFunction(of: Symbol): =InitFunction
    call as callInit(fn: *=InitFunction, stream: *Stream, level: CInt, method: CInt, windowBits: CInt, memLevel: CInt, strategy: CInt, version: Version, streamBytes: CInt): CInt
    end as endInit(fn: =InitFunction): void
  }
  function type "unsigned long (*)(struct z_stream_s *, unsigned long)" as =BoundFunction {
    symbol as boundFunction(of: Symbol): =BoundFunction
    call as callBound(fn: *=BoundFunction, stream: *Stream, inputLength: CULong): CULong
    end as endBound(fn: =BoundFunction): void
  }
  function type "int (*)(struct z_stream_s *, int)" as =DeflateFunction {
    symbol as deflateFunction(of: Symbol): =DeflateFunction
    call as callDeflate(fn: *=DeflateFunction, stream: *Stream, flush: CInt): CInt
    end as endDeflate(fn: =DeflateFunction): void
  }
  function type "int (*)(struct z_stream_s *)" as =EndFunction {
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
  function "memset" as fill(destination: *Storage, value: CInt, count: HostSize): Pointer
}

type Symbols = Symbols(version: Symbol, init: Symbol, bound: Symbol, deflate: Symbol, end: Symbol)
type =Buffer = Buffer(storage: =Storage, reservation: =Reservation, capacity: Int)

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

function open(candidates: List<String>): Result<Library, KernelError> {
  return match candidates {
    [] => Err(KernelError(message: "gzip.compress: system zlib is unavailable")),
    [candidate, ...rest] => {
      loaderError()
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
            produce Err(KernelError(message: "gzip.compress: dlclose failed for rejected zlib candidate"))
          } else {
            produce open(candidates: rest)
          }
        } else {
          produce open(candidates: rest)
        }
      }
    },
  }
}

function symbol(library: Library, name: String): Result<Symbol, KernelError> {
  loaderError()
  let found = findSymbol(library: library, name: *name)
  let error = loaderError()
  return if (found != noSymbol && error == noLoaderError) {
    produce Ok(found)
  } else {
    produce Err(KernelError(message: "gzip.compress: system zlib is missing symbol " + name))
  }
}

function loadSymbols(library: Library): Result<Symbols, KernelError> {
  let version = try symbol(library: library, name: "zlibVersion")
  let init = try symbol(library: library, name: "deflateInit2_")
  let bound = try symbol(library: library, name: "deflateBound")
  let deflate = try symbol(library: library, name: "deflate")
  let end = try symbol(library: library, name: "deflateEnd")
  return Ok(Symbols(version: version, init: init, bound: bound, deflate: deflate, end: end))
}

function allocateBuffer(capacity: Int): Result<=Buffer, KernelError> {
  let allocated = match capacity + 1 {
    Ok(value) => value,
    Err(_) => panic("gzip buffer allocation overflow"),
  }
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =storage = allocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      release(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(KernelError(message: "gzip.compress: host buffer allocation failed"))
    },
    PresentStorage(=present) => Ok(Buffer(storage: present, reservation: reservation, capacity: capacity)),
  }
}

function releaseBuffer(buffer: =Buffer): void {
  let Buffer(=storage, =reservation, _) = buffer
  release(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function zlibError(operation: String, status: Int): KernelError {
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
  return KernelError(message: "gzip.compress: " + operation + ": " + detail)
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


/// Produce one complete gzip member. Reject input above 64 MiB before loading
/// zlib or allocating host buffers. Output capacity is selected by deflateBound.
export function compress(bytes: Bytes, level: Int): Result<Bytes, KernelError> {
  let length = try inputLength(value: byteModule.length(of: bytes))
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
                    let outputPointer = fill(destination: *outputStorage, value: CInt(value: 0), count: HostSize(value: 1))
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

// Shared by the production boundary and the native negative-space test, so
// over-limit rejection can be exercised without materializing a huge input.
export function inputLength(value: Int): Result<Int, KernelError> {
  if (value < 0 || value > maximumInputBytes) {
    return Err(KernelError(message: "gzip.compress: input must fit within 64 MiB"))
  }
  return Ok(value)
}
