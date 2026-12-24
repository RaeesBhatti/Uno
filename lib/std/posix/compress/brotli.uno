// Brotli (RFC 7932) one-shot and linear streaming compression/decompression
// over the runtime-loaded system libbrotlienc/libbrotlidec ABI. No brotli
// headers or link-time dependency. The reusable scratch buffer outlives destroy
// calls; per-push input slices are cleared (availIn = 0, nextIn = NULL) before release.
import "uno:bytes" as byteModule
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import { type =Storage, type =Reservation, NullStorage, PresentStorage } from "uno:ffi/storage"

export type BrotliError = BrotliError(message: String)

let inputSliceBytes: Int = 1048576
let defaultScratchBytes: Int = 65536
let minimumQuality: Int = 0
let maximumQuality: Int = 11
let brotliParamQuality: Int = 1
let brotliOpProcess: Int = 0
let brotliOpFinish: Int = 2
let brotliDecodeError: Int = 0
let brotliDecodeSuccess: Int = 1
let brotliDecodeNeedsMoreInput: Int = 2
let brotliDecodeNeedsMoreOutput: Int = 3

extern "<stdint.h>" for posix {}

extern "<dlfcn.h>" for posix {
  type "int" as CInt(value: Int)
  type "uint32_t" as CU32(value: Int)
  type "size_t" as HostSize(value: Int)
  type "size_t *" as SizePtr
  type "void *" as Library
  type "void *" as Symbol
  type "char *" as LoaderError
  type "const char *" as ErrorName
  type "void *" as Pointer
  type "void *" as EncoderState
  type "void *" as DecoderState

  view "const uint8_t *" as ConstByteView {
    interpret as constByteView(of: Pointer): ConstByteView
  }
  mutable view "uint8_t *" as ByteView {
    interpret as byteView(of: Pointer): ByteView
  }

  constant "NULL" as noLibrary: Library
  constant "NULL" as noSymbol: Symbol
  constant "NULL" as noLoaderError: LoaderError
  constant "NULL" as noErrorName: ErrorName
  constant "NULL" as noPointer: Pointer
  constant "NULL" as noSizePtr: SizePtr
  constant "NULL" as noConstByteView: ConstByteView
  constant "NULL" as noEncoderState: EncoderState
  constant "NULL" as noDecoderState: DecoderState
  constant "RTLD_NOW" as loadImmediately: CInt
  constant "RTLD_LOCAL" as keepLocal: CInt

  storage "size_t" as =SizeSlot {
    zeroed as makeSizeSlot(): =SizeSlot
    set value as setSizeSlot(of: *SizeSlot, to: HostSize): void
    get value as getSizeSlot(of: *SizeSlot): HostSize
    end as endSizeSlot(of: =SizeSlot): void
  }

  storage "const uint8_t *" as =ConstBytePtrSlot {
    zeroed as makeConstBytePtrSlot(): =ConstBytePtrSlot
    set value as setConstBytePtr(of: *ConstBytePtrSlot, to: ConstByteView): void
    end as endConstBytePtrSlot(of: =ConstBytePtrSlot): void
  }

  storage "uint8_t *" as =BytePtrSlot {
    zeroed as makeBytePtrSlot(): =BytePtrSlot
    set value as setBytePtr(of: *BytePtrSlot, to: ByteView): void
    end as endBytePtrSlot(of: =BytePtrSlot): void
  }

  function type "void *(*)(void *, void *, void *)" as =EncoderCreateFn {
    symbol as encoderCreateFn(of: Symbol): =EncoderCreateFn
    call as callEncoderCreate(fn: *=EncoderCreateFn, alloc: Pointer, free: Pointer, opaque: Pointer): EncoderState
    end as endEncoderCreate(fn: =EncoderCreateFn): void
  }
  function type "void (*)(void *)" as =EncoderDestroyFn {
    symbol as encoderDestroyFn(of: Symbol): =EncoderDestroyFn
    call as callEncoderDestroy(fn: *=EncoderDestroyFn, state: EncoderState): void
    end as endEncoderDestroy(fn: =EncoderDestroyFn): void
  }
  function type "int (*)(void *, int, uint32_t)" as =EncoderSetParamFn {
    symbol as encoderSetParamFn(of: Symbol): =EncoderSetParamFn
    call as callEncoderSetParam(fn: *=EncoderSetParamFn, state: EncoderState, param: CInt, value: CU32): CInt
    end as endEncoderSetParam(fn: =EncoderSetParamFn): void
  }
  function type "int (*)(void *, int, size_t *, const uint8_t **, size_t *, uint8_t **, size_t *)" as =EncoderCompressFn {
    symbol as encoderCompressFn(of: Symbol): =EncoderCompressFn
    call as callEncoderCompress(
      fn: *=EncoderCompressFn,
      state: EncoderState,
      op: CInt,
      availIn: *SizeSlot,
      nextIn: *ConstBytePtrSlot,
      availOut: *SizeSlot,
      nextOut: *BytePtrSlot,
      totalOut: SizePtr,
    ): CInt
    end as endEncoderCompress(fn: =EncoderCompressFn): void
  }
  function type "int (*)(void *)" as =EncoderQueryFn {
    symbol as encoderQueryFn(of: Symbol): =EncoderQueryFn
    call as callEncoderQuery(fn: *=EncoderQueryFn, state: EncoderState): CInt
    end as endEncoderQuery(fn: =EncoderQueryFn): void
  }

  function type "void *(*)(void *, void *, void *)" as =DecoderCreateFn {
    symbol as decoderCreateFn(of: Symbol): =DecoderCreateFn
    call as callDecoderCreate(fn: *=DecoderCreateFn, alloc: Pointer, free: Pointer, opaque: Pointer): DecoderState
    end as endDecoderCreate(fn: =DecoderCreateFn): void
  }
  function type "void (*)(void *)" as =DecoderDestroyFn {
    symbol as decoderDestroyFn(of: Symbol): =DecoderDestroyFn
    call as callDecoderDestroy(fn: *=DecoderDestroyFn, state: DecoderState): void
    end as endDecoderDestroy(fn: =DecoderDestroyFn): void
  }
  function type "int (*)(void *, size_t *, const uint8_t **, size_t *, uint8_t **, size_t *)" as =DecoderDecompressFn {
    symbol as decoderDecompressFn(of: Symbol): =DecoderDecompressFn
    call as callDecoderDecompress(
      fn: *=DecoderDecompressFn,
      state: DecoderState,
      availIn: *SizeSlot,
      nextIn: *ConstBytePtrSlot,
      availOut: *SizeSlot,
      nextOut: *BytePtrSlot,
      totalOut: SizePtr,
    ): CInt
    end as endDecoderDecompress(fn: =DecoderDecompressFn): void
  }
  function type "int (*)(void *)" as =DecoderQueryFn {
    symbol as decoderQueryFn(of: Symbol): =DecoderQueryFn
    call as callDecoderQuery(fn: *=DecoderQueryFn, state: DecoderState): CInt
    end as endDecoderQuery(fn: =DecoderQueryFn): void
  }
  function type "const char *(*)(int)" as =DecoderErrorStringFn {
    symbol as decoderErrorStringFn(of: Symbol): =DecoderErrorStringFn
    call as callDecoderErrorString(fn: *=DecoderErrorStringFn, code: CInt): ErrorName
    end as endDecoderErrorString(fn: =DecoderErrorStringFn): void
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
  function "memcpy" as copyBytes(destination: *Storage, source: *Bytes, count: HostSize): Pointer
  function "memcpy" as copyStorage(destination: *Storage, source: *Storage, count: HostSize): void
  function "memcpy" as copyErrorName(destination: *Storage, source: ErrorName, count: HostSize): void
  function "strlen" as errorNameLength(name: ErrorName): HostSize
  function "memset" as fill(destination: *Storage, value: CInt, count: HostSize): void
  function "memset" as filledPointer(destination: *Storage, value: CInt, count: HostSize): Pointer
}

type EncoderSymbols = EncoderSymbols(
  create: Symbol,
  destroy: Symbol,
  setParam: Symbol,
  compressStream: Symbol,
  hasMoreOutput: Symbol,
  isFinished: Symbol,
)

type DecoderSymbols = DecoderSymbols(
  create: Symbol,
  destroy: Symbol,
  decompressStream: Symbol,
  isFinished: Symbol,
  getErrorCode: Symbol,
  errorString: Symbol,
)

type =Buffer = Buffer(storage: =Storage, reservation: =Reservation, capacity: Int)

export type =BrotliCompressor = BrotliCompressor(
  private library: Library,
  private state: EncoderState,
  private compressFn: =EncoderCompressFn,
  private destroyFn: =EncoderDestroyFn,
  private hasMoreFn: =EncoderQueryFn,
  private isFinishedFn: =EncoderQueryFn,
  private availIn: =SizeSlot,
  private nextIn: =ConstBytePtrSlot,
  private availOut: =SizeSlot,
  private nextOut: =BytePtrSlot,
  private scratch: =Buffer,
)

export type =BrotliCompressStep =
  | BrotliCompressedChunk(compressor: =BrotliCompressor, output: Bytes)
  | BrotliCompressFailed(error: BrotliError)

export type =BrotliDecompressor = BrotliDecompressor(
  private library: Library,
  private state: DecoderState,
  private decompressFn: =DecoderDecompressFn,
  private destroyFn: =DecoderDestroyFn,
  private isFinishedFn: =DecoderQueryFn,
  private getErrorCodeFn: =DecoderQueryFn,
  private errorStringFn: =DecoderErrorStringFn,
  private availIn: =SizeSlot,
  private nextIn: =ConstBytePtrSlot,
  private availOut: =SizeSlot,
  private nextOut: =BytePtrSlot,
  private scratch: =Buffer,
  private maximumOutputBytes: Int,
  private totalOutputBytes: Int,
  private finished: Bool,
  private sawInput: Bool,
)

export type =BrotliDecompressStep =
  | BrotliDecompressedChunk(decompressor: =BrotliDecompressor, output: Bytes)
  | BrotliDecompressFailed(error: BrotliError)

type =DrainCompressResult =
  | DrainCompressOk(compressor: =BrotliCompressor, chunks: List<Bytes>)
  | DrainCompressFailed(error: BrotliError)

type =DrainDecompressResult =
  | DrainDecompressOk(decompressor: =BrotliDecompressor, chunks: List<Bytes>)
  | DrainDecompressFailed(error: BrotliError)

let encoderLibraryCandidates: List<String> = [
  "/opt/homebrew/opt/brotli/lib/libbrotlienc.1.dylib",
  "/opt/homebrew/lib/libbrotlienc.1.dylib",
  "/usr/local/opt/brotli/lib/libbrotlienc.1.dylib",
  "/usr/local/lib/libbrotlienc.1.dylib",
  "/usr/lib/libbrotlienc.1.dylib",
  "libbrotlienc.1.dylib",
  "libbrotlienc.dylib",
  "libbrotlienc.so.1",
  "libbrotlienc.so",
]

let decoderLibraryCandidates: List<String> = [
  "/opt/homebrew/opt/brotli/lib/libbrotlidec.1.dylib",
  "/opt/homebrew/lib/libbrotlidec.1.dylib",
  "/usr/local/opt/brotli/lib/libbrotlidec.1.dylib",
  "/usr/local/lib/libbrotlidec.1.dylib",
  "/usr/lib/libbrotlidec.1.dylib",
  "libbrotlidec.1.dylib",
  "libbrotlidec.dylib",
  "libbrotlidec.so.1",
  "libbrotlidec.so",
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

function withErrorDetail(primary: BrotliError, extra: String): BrotliError {
  return BrotliError(message: primary.message + "; " + extra)
}

/// `dlerror` forgets the failure it reports, so one read leaves only the next
/// loader call's own failure pending.
function clearLoaderError(): void {
  return match loaderError() == noLoaderError {
    true => void,
    false => void,
  }
}

function openLibraryCandidates(
  candidates: List<String>,
  prefix: String,
  libraryLabel: String,
): Result<Library, BrotliError> {
  return match candidates {
    [] => Err(BrotliError(message: prefix + ": system " + libraryLabel + " is unavailable")),
    [candidate, ...rest] => {
      clearLoaderError()
      let mode = match loadImmediately.value + keepLocal.value {
        Ok(value) => CInt(value: value),
        Err(_) => panic("brotli loader flags overflow"),
      }
      let library = openLibrary(path: *candidate, mode: mode)
      let error = loaderError()
      if (library != noLibrary && error == noLoaderError) {
        produce Ok(library)
      } else {
        if (library != noLibrary) {
          let status = closeLibrary(library: library).value
          if (status != 0) {
            produce Err(BrotliError(message: prefix + ": dlclose failed for rejected " + libraryLabel + " candidate"))
          } else {
            produce openLibraryCandidates(candidates: rest, prefix: prefix, libraryLabel: libraryLabel)
          }
        } else {
          produce openLibraryCandidates(candidates: rest, prefix: prefix, libraryLabel: libraryLabel)
        }
      }
    },
  }
}

function loadSymbol(
  library: Library,
  name: String,
  prefix: String,
  libraryLabel: String,
): Result<Symbol, BrotliError> {
  clearLoaderError()
  let found = findSymbol(library: library, name: *name)
  let error = loaderError()
  return if (found != noSymbol && error == noLoaderError) {
    produce Ok(found)
  } else {
    produce Err(BrotliError(message: prefix + ": system " + libraryLabel + " is missing symbol " + name))
  }
}

function loadEncoderSymbols(library: Library): Result<EncoderSymbols, BrotliError> {
  let create = try loadSymbol(library: library, name: "BrotliEncoderCreateInstance", prefix: "brotli.compress", libraryLabel: "libbrotlienc")
  let destroy = try loadSymbol(library: library, name: "BrotliEncoderDestroyInstance", prefix: "brotli.compress", libraryLabel: "libbrotlienc")
  let setParam = try loadSymbol(library: library, name: "BrotliEncoderSetParameter", prefix: "brotli.compress", libraryLabel: "libbrotlienc")
  let compressStream = try loadSymbol(library: library, name: "BrotliEncoderCompressStream", prefix: "brotli.compress", libraryLabel: "libbrotlienc")
  let hasMoreOutput = try loadSymbol(library: library, name: "BrotliEncoderHasMoreOutput", prefix: "brotli.compress", libraryLabel: "libbrotlienc")
  let isFinished = try loadSymbol(library: library, name: "BrotliEncoderIsFinished", prefix: "brotli.compress", libraryLabel: "libbrotlienc")
  return Ok(EncoderSymbols(
    create: create,
    destroy: destroy,
    setParam: setParam,
    compressStream: compressStream,
    hasMoreOutput: hasMoreOutput,
    isFinished: isFinished,
  ))
}

function loadDecoderSymbols(library: Library): Result<DecoderSymbols, BrotliError> {
  let create = try loadSymbol(library: library, name: "BrotliDecoderCreateInstance", prefix: "brotli.decompress", libraryLabel: "libbrotlidec")
  let destroy = try loadSymbol(library: library, name: "BrotliDecoderDestroyInstance", prefix: "brotli.decompress", libraryLabel: "libbrotlidec")
  let decompressStream = try loadSymbol(library: library, name: "BrotliDecoderDecompressStream", prefix: "brotli.decompress", libraryLabel: "libbrotlidec")
  let isFinished = try loadSymbol(library: library, name: "BrotliDecoderIsFinished", prefix: "brotli.decompress", libraryLabel: "libbrotlidec")
  let getErrorCode = try loadSymbol(library: library, name: "BrotliDecoderGetErrorCode", prefix: "brotli.decompress", libraryLabel: "libbrotlidec")
  let errorString = try loadSymbol(library: library, name: "BrotliDecoderErrorString", prefix: "brotli.decompress", libraryLabel: "libbrotlidec")
  return Ok(DecoderSymbols(
    create: create,
    destroy: destroy,
    decompressStream: decompressStream,
    isFinished: isFinished,
    getErrorCode: getErrorCode,
    errorString: errorString,
  ))
}

function allocateBuffer(capacity: Int, prefix: String): Result<=Buffer, BrotliError> {
  let allocated = exactAdd(left: capacity, right: 1, message: "brotli buffer allocation overflow")
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =storage = allocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      release(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(BrotliError(message: prefix + ": host buffer allocation failed"))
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

function readErrorName(name: ErrorName, code: Int): String {
  if (name == noErrorName) {
    return "brotli error code " + int.toString(of: code)
  }
  let length = errorNameLength(name: name).value
  if (length <= 0) {
    return "brotli error code " + int.toString(of: code)
  }
  return match allocateBuffer(capacity: length, prefix: "brotli") {
    Err(_) => "brotli error code " + int.toString(of: code),
    Ok(=buffer) => {
      let Buffer(=storage, =reservation, _) = buffer
      copyErrorName(destination: *storage, source: name, count: HostSize(value: length))
      fill(destination: *storage atBytes length, value: CInt(value: 0), count: HostSize(value: 1))
      let copied = byteModule.adoptStorage(storage: storage, initializedBytes: length, reservation: reservation)
      produce match byteModule.toUtf8(of: copied) {
        Some(text) => text,
        None => "brotli error code " + int.toString(of: code),
      }
    },
  }
}

function destroyCompressor(compressor: =BrotliCompressor): Result<Int, BrotliError> {
  let BrotliCompressor(
    library,
    state,
    =compressFn,
    =destroyFn,
    =hasMoreFn,
    =isFinishedFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
  ) = compressor
  callEncoderDestroy(fn: *destroyFn, state: state)
  endEncoderCompress(fn: compressFn)
  endEncoderDestroy(fn: destroyFn)
  endEncoderQuery(fn: hasMoreFn)
  endEncoderQuery(fn: isFinishedFn)
  endSizeSlot(of: availIn)
  endConstBytePtrSlot(of: nextIn)
  endSizeSlot(of: availOut)
  endBytePtrSlot(of: nextOut)
  releaseBuffer(buffer: scratch)
  let closed = closeLibrary(library: library).value
  return if (closed == 0) {
    produce Ok(0)
  } else {
    produce Err(BrotliError(message: "brotli.compress: dlclose failed for system libbrotlienc"))
  }
}

function destroyDecompressor(decompressor: =BrotliDecompressor): Result<Int, BrotliError> {
  let BrotliDecompressor(
    library,
    state,
    =decompressFn,
    =destroyFn,
    =isFinishedFn,
    =getErrorCodeFn,
    =errorStringFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
    _,
    _,
    _,
    _,
  ) = decompressor
  callDecoderDestroy(fn: *destroyFn, state: state)
  endDecoderDecompress(fn: decompressFn)
  endDecoderDestroy(fn: destroyFn)
  endDecoderQuery(fn: isFinishedFn)
  endDecoderQuery(fn: getErrorCodeFn)
  endDecoderErrorString(fn: errorStringFn)
  endSizeSlot(of: availIn)
  endConstBytePtrSlot(of: nextIn)
  endSizeSlot(of: availOut)
  endBytePtrSlot(of: nextOut)
  releaseBuffer(buffer: scratch)
  let closed = closeLibrary(library: library).value
  return if (closed == 0) {
    produce Ok(0)
  } else {
    produce Err(BrotliError(message: "brotli.decompress: dlclose failed for system libbrotlidec"))
  }
}

function failCompressor(compressor: =BrotliCompressor, primary: BrotliError): BrotliError {
  return match destroyCompressor(compressor: compressor) {
    Ok(_) => primary,
    Err(cleanup) => withErrorDetail(primary: primary, extra: cleanup.message),
  }
}

function failDecompressor(decompressor: =BrotliDecompressor, primary: BrotliError): BrotliError {
  return match destroyDecompressor(decompressor: decompressor) {
    Ok(_) => primary,
    Err(cleanup) => withErrorDetail(primary: primary, extra: cleanup.message),
  }
}

/// Start a linear streaming Brotli compressor at an explicit quality (0..11).
export function startCompress(quality: Int): Result<=BrotliCompressor, BrotliError> {
  if (quality < minimumQuality || quality > maximumQuality) {
    return Err(BrotliError(message: "brotli.compress: quality must be between 0 and 11"))
  }
  return match openLibraryCandidates(
    candidates: encoderLibraryCandidates,
    prefix: "brotli.compress",
    libraryLabel: "libbrotlienc",
  ) {
    Err(error) => Err(error),
    Ok(library) => match loadEncoderSymbols(library: library) {
      Err(error) => {
        let closed = closeLibrary(library: library).value
        produce Err(if (closed == 0) {
          produce error
        } else {
          produce withErrorDetail(primary: error, extra: "dlclose failed for system libbrotlienc")
        })
      },
      Ok(symbols) => {
        let =createFn = encoderCreateFn(of: symbols.create)
        let =destroyFn = encoderDestroyFn(of: symbols.destroy)
        let =setParamFn = encoderSetParamFn(of: symbols.setParam)
        let =compressFn = encoderCompressFn(of: symbols.compressStream)
        let =hasMoreFn = encoderQueryFn(of: symbols.hasMoreOutput)
        let =isFinishedFn = encoderQueryFn(of: symbols.isFinished)
        let state = callEncoderCreate(fn: *createFn, alloc: noPointer, free: noPointer, opaque: noPointer)
        endEncoderCreate(fn: createFn)
        if (state == noEncoderState) {
          endEncoderSetParam(fn: setParamFn)
          endEncoderCompress(fn: compressFn)
          endEncoderDestroy(fn: destroyFn)
          endEncoderQuery(fn: hasMoreFn)
          endEncoderQuery(fn: isFinishedFn)
          let closed = closeLibrary(library: library).value
          let primary = BrotliError(message: "brotli.compress: BrotliEncoderCreateInstance failed")
          produce Err(if (closed == 0) {
            produce primary
          } else {
            produce withErrorDetail(primary: primary, extra: "dlclose failed for system libbrotlienc")
          })
        } else {
          let setOk = callEncoderSetParam(
            fn: *setParamFn,
            state: state,
            param: CInt(value: brotliParamQuality),
            value: CU32(value: quality),
          ).value
          endEncoderSetParam(fn: setParamFn)
          if (setOk == 0) {
            callEncoderDestroy(fn: *destroyFn, state: state)
            endEncoderCompress(fn: compressFn)
            endEncoderDestroy(fn: destroyFn)
            endEncoderQuery(fn: hasMoreFn)
            endEncoderQuery(fn: isFinishedFn)
            let closed = closeLibrary(library: library).value
            let primary = BrotliError(message: "brotli.compress: BrotliEncoderSetParameter(BROTLI_PARAM_QUALITY) failed")
            produce Err(if (closed == 0) {
              produce primary
            } else {
              produce withErrorDetail(primary: primary, extra: "dlclose failed for system libbrotlienc")
            })
          } else {
            produce match allocateBuffer(capacity: defaultScratchBytes, prefix: "brotli.compress") {
              Err(error) => {
                callEncoderDestroy(fn: *destroyFn, state: state)
                endEncoderCompress(fn: compressFn)
                endEncoderDestroy(fn: destroyFn)
                endEncoderQuery(fn: hasMoreFn)
                endEncoderQuery(fn: isFinishedFn)
                let closed = closeLibrary(library: library).value
                produce Err(if (closed == 0) {
                  produce error
                } else {
                  produce withErrorDetail(primary: error, extra: "dlclose failed for system libbrotlienc")
                })
              },
              Ok(=scratch) => {
                let =availIn = makeSizeSlot()
                let =nextIn = makeConstBytePtrSlot()
                let =availOut = makeSizeSlot()
                let =nextOut = makeBytePtrSlot()
                produce Ok(BrotliCompressor(
                  library: library,
                  state: state,
                  compressFn: compressFn,
                  destroyFn: destroyFn,
                  hasMoreFn: hasMoreFn,
                  isFinishedFn: isFinishedFn,
                  availIn: availIn,
                  nextIn: nextIn,
                  availOut: availOut,
                  nextOut: nextOut,
                  scratch: scratch,
                ))
              },
            }
          }
        }
      },
    },
  }
}

function drainCompressPush(
  compressor: =BrotliCompressor,
  chunks: List<Bytes>,
): =DrainCompressResult {
  let BrotliCompressor(
    library,
    state,
    =compressFn,
    =destroyFn,
    =hasMoreFn,
    =isFinishedFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
  ) = compressor
  let availBefore = getSizeSlot(of: *availIn).value
  let hasMoreBefore = callEncoderQuery(fn: *hasMoreFn, state: state).value != 0
  if (availBefore == 0 && !hasMoreBefore) {
    let =done = BrotliCompressor(
      library: library,
      state: state,
      compressFn: compressFn,
      destroyFn: destroyFn,
      hasMoreFn: hasMoreFn,
      isFinishedFn: isFinishedFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: scratch,
    )
    return DrainCompressOk(compressor: done, chunks: chunks)
  }
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setSizeSlot(of: *availOut, to: HostSize(value: scratchCapacity))
  setBytePtr(of: *nextOut, to: byteView(of: outputPointer))
  let ok = callEncoderCompress(
    fn: *compressFn,
    state: state,
    op: CInt(value: brotliOpProcess),
    availIn: *availIn,
    nextIn: *nextIn,
    availOut: *availOut,
    nextOut: *nextOut,
    totalOut: noSizePtr,
  ).value
  if (ok == 0) {
    let =failed = BrotliCompressor(
      library: library,
      state: state,
      compressFn: compressFn,
      destroyFn: destroyFn,
      hasMoreFn: hasMoreFn,
      isFinishedFn: isFinishedFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return DrainCompressFailed(error: failCompressor(
      compressor: failed,
      primary: BrotliError(message: "brotli.compress: BrotliEncoderCompressStream(PROCESS) failed"),
    ))
  }
  let availAfter = getSizeSlot(of: *availIn).value
  let outAfter = getSizeSlot(of: *availOut).value
  let produced = exactSub(left: scratchCapacity, right: outAfter, message: "brotli compress output count underflow")
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBuffer(capacity: produced, prefix: "brotli.compress") {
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
      let =failed = BrotliCompressor(
        library: library,
        state: state,
        compressFn: compressFn,
        destroyFn: destroyFn,
        hasMoreFn: hasMoreFn,
        isFinishedFn: isFinishedFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      produce DrainCompressFailed(error: failCompressor(compressor: failed, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let hasMoreAfter = callEncoderQuery(fn: *hasMoreFn, state: state).value != 0
      let =nextCompressor = BrotliCompressor(
        library: library,
        state: state,
        compressFn: compressFn,
        destroyFn: destroyFn,
        hasMoreFn: hasMoreFn,
        isFinishedFn: isFinishedFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      if (availAfter > 0 || hasMoreAfter) {
        if (availAfter == availBefore && produced == 0 && !hasMoreAfter) {
          produce DrainCompressFailed(error: failCompressor(
            compressor: nextCompressor,
            primary: BrotliError(message: "brotli.compress: BrotliEncoderCompressStream made no progress"),
          ))
        } else {
          produce drainCompressPush(compressor: nextCompressor, chunks: nextChunks)
        }
      } else {
        produce DrainCompressOk(compressor: nextCompressor, chunks: nextChunks)
      }
    },
  }
}

function clearCompressorInput(compressor: =BrotliCompressor): =BrotliCompressor {
  let BrotliCompressor(
    library,
    state,
    =compressFn,
    =destroyFn,
    =hasMoreFn,
    =isFinishedFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
  ) = compressor
  setSizeSlot(of: *availIn, to: HostSize(value: 0))
  setConstBytePtr(of: *nextIn, to: noConstByteView)
  return BrotliCompressor(
    library: library,
    state: state,
    compressFn: compressFn,
    destroyFn: destroyFn,
    hasMoreFn: hasMoreFn,
    isFinishedFn: isFinishedFn,
    availIn: availIn,
    nextIn: nextIn,
    availOut: availOut,
    nextOut: nextOut,
    scratch: scratch,
  )
}

function pushCompressSlices(
  compressor: =BrotliCompressor,
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  chunks: List<Bytes>,
): =BrotliCompressStep {
  if (offset >= totalLength) {
    return BrotliCompressedChunk(
      compressor: compressor,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    )
  }
  let remaining = exactSub(left: totalLength, right: offset, message: "brotli compress slice remaining underflow")
  let pieceLength = if (remaining > inputSliceBytes) { produce inputSliceBytes } else { produce remaining }
  let nextOffset = exactAdd(left: offset, right: pieceLength, message: "brotli compress slice end overflow")
  let piece = if (offset == 0 && pieceLength == totalLength) {
    produce chunk
  } else {
    produce byteModule.slice(of: chunk, from: offset, to: nextOffset)
  }
  return match allocateBuffer(capacity: pieceLength, prefix: "brotli.compress") {
    Err(error) => BrotliCompressFailed(error: failCompressor(compressor: compressor, primary: error)),
    Ok(=input) => {
      let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
      let inputPointer = copyBytes(destination: *inputStorage, source: *piece, count: HostSize(value: pieceLength))
      let BrotliCompressor(
        library,
        state,
        =compressFn,
        =destroyFn,
        =hasMoreFn,
        =isFinishedFn,
        =availIn,
        =nextIn,
        =availOut,
        =nextOut,
        =scratch,
      ) = compressor
      setSizeSlot(of: *availIn, to: HostSize(value: pieceLength))
      setConstBytePtr(of: *nextIn, to: constByteView(of: inputPointer))
      let =armed = BrotliCompressor(
        library: library,
        state: state,
        compressFn: compressFn,
        destroyFn: destroyFn,
        hasMoreFn: hasMoreFn,
        isFinishedFn: isFinishedFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: scratch,
      )
      produce match drainCompressPush(compressor: armed, chunks: chunks) {
        DrainCompressFailed(error) => {
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce BrotliCompressFailed(error: error)
        },
        DrainCompressOk(=nextCompressor, nextChunks) => {
          let =cleared = clearCompressorInput(compressor: nextCompressor)
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce pushCompressSlices(
            compressor: cleared,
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

/// Push a chunk into a streaming Brotli compressor.
export function pushCompress(compressor: =BrotliCompressor, chunk: Bytes): =BrotliCompressStep {
  let length = byteModule.length(of: chunk)
  if (length == 0) {
    return BrotliCompressedChunk(compressor: compressor, output: byteModule.empty)
  }
  return pushCompressSlices(
    compressor: compressor,
    chunk: chunk,
    offset: 0,
    totalLength: length,
    chunks: [],
  )
}

function drainCompressFinish(
  compressor: =BrotliCompressor,
  chunks: List<Bytes>,
  emptySteps: Int,
): Result<Bytes, BrotliError> {
  let BrotliCompressor(
    library,
    state,
    =compressFn,
    =destroyFn,
    =hasMoreFn,
    =isFinishedFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
  ) = compressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  setSizeSlot(of: *availIn, to: HostSize(value: 0))
  setConstBytePtr(of: *nextIn, to: noConstByteView)
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setSizeSlot(of: *availOut, to: HostSize(value: scratchCapacity))
  setBytePtr(of: *nextOut, to: byteView(of: outputPointer))
  let ok = callEncoderCompress(
    fn: *compressFn,
    state: state,
    op: CInt(value: brotliOpFinish),
    availIn: *availIn,
    nextIn: *nextIn,
    availOut: *availOut,
    nextOut: *nextOut,
    totalOut: noSizePtr,
  ).value
  if (ok == 0) {
    let =failed = BrotliCompressor(
      library: library,
      state: state,
      compressFn: compressFn,
      destroyFn: destroyFn,
      hasMoreFn: hasMoreFn,
      isFinishedFn: isFinishedFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return Err(failCompressor(
      compressor: failed,
      primary: BrotliError(message: "brotli.compress: BrotliEncoderCompressStream(FINISH) failed"),
    ))
  }
  let outAfter = getSizeSlot(of: *availOut).value
  let produced = exactSub(left: scratchCapacity, right: outAfter, message: "brotli finish output count underflow")
  let finished = callEncoderQuery(fn: *isFinishedFn, state: state).value != 0
  let hasMore = callEncoderQuery(fn: *hasMoreFn, state: state).value != 0
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBuffer(capacity: produced, prefix: "brotli.compress") {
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
      let =failed = BrotliCompressor(
        library: library,
        state: state,
        compressFn: compressFn,
        destroyFn: destroyFn,
        hasMoreFn: hasMoreFn,
        isFinishedFn: isFinishedFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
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
      let =nextCompressor = BrotliCompressor(
        library: library,
        state: state,
        compressFn: compressFn,
        destroyFn: destroyFn,
        hasMoreFn: hasMoreFn,
        isFinishedFn: isFinishedFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      if (finished && !hasMore) {
        produce match destroyCompressor(compressor: nextCompressor) {
          Ok(_) => Ok(byteModule.concatAll(chunks: list.reverse(of: nextChunks))),
          Err(error) => Err(error),
        }
      } else {
        let nextEmpty = if (produced == 0 && !hasMore) {
          produce exactAdd(left: emptySteps, right: 1, message: "brotli finish stall counter overflow")
        } else {
          produce 0
        }
        if (nextEmpty > 8) {
          produce Err(failCompressor(
            compressor: nextCompressor,
            primary: BrotliError(message: "brotli.compress: BrotliEncoderCompressStream(FINISH) made no progress"),
          ))
        } else {
          produce drainCompressFinish(compressor: nextCompressor, chunks: nextChunks, emptySteps: nextEmpty)
        }
      }
    },
  }
}

/// Finish the Brotli stream, flush remaining compressed bytes, and free resources.
export function finishCompress(compressor: =BrotliCompressor): Result<Bytes, BrotliError> {
  return drainCompressFinish(compressor: compressor, chunks: [], emptySteps: 0)
}

/// Abort a streaming Brotli compressor and release all native resources.
export function abortCompress(compressor: =BrotliCompressor): void {
  match destroyCompressor(compressor: compressor) {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// One-shot Brotli compression at an explicit quality (0..11).
export function compress(bytes: Bytes, quality: Int): Result<Bytes, BrotliError> {
  return match startCompress(quality: quality) {
    Err(error) => Err(error),
    Ok(=compressor) => match pushCompress(compressor: compressor, chunk: bytes) {
      BrotliCompressFailed(error) => Err(error),
      BrotliCompressedChunk(=nextCompressor, head) => match finishCompress(compressor: nextCompressor) {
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

/// Start a linear streaming Brotli decompressor with a mandatory output bound.
export function startDecompress(maximumOutputBytes: Int): Result<=BrotliDecompressor, BrotliError> {
  if (maximumOutputBytes < 0) {
    return Err(BrotliError(message: "brotli.decompress: maximumOutputBytes must be non-negative"))
  }
  let scratchCapacity = if (maximumOutputBytes >= defaultScratchBytes) {
    produce defaultScratchBytes
  } else {
    produce exactAdd(left: maximumOutputBytes, right: 1, message: "brotli decompress scratch size overflow")
  }
  return match openLibraryCandidates(
    candidates: decoderLibraryCandidates,
    prefix: "brotli.decompress",
    libraryLabel: "libbrotlidec",
  ) {
    Err(error) => Err(error),
    Ok(library) => match loadDecoderSymbols(library: library) {
      Err(error) => {
        let closed = closeLibrary(library: library).value
        produce Err(if (closed == 0) {
          produce error
        } else {
          produce withErrorDetail(primary: error, extra: "dlclose failed for system libbrotlidec")
        })
      },
      Ok(symbols) => {
        let =createFn = decoderCreateFn(of: symbols.create)
        let =destroyFn = decoderDestroyFn(of: symbols.destroy)
        let =decompressFn = decoderDecompressFn(of: symbols.decompressStream)
        let =isFinishedFn = decoderQueryFn(of: symbols.isFinished)
        let =getErrorCodeFn = decoderQueryFn(of: symbols.getErrorCode)
        let =errorStringFn = decoderErrorStringFn(of: symbols.errorString)
        let state = callDecoderCreate(fn: *createFn, alloc: noPointer, free: noPointer, opaque: noPointer)
        endDecoderCreate(fn: createFn)
        if (state == noDecoderState) {
          endDecoderDecompress(fn: decompressFn)
          endDecoderDestroy(fn: destroyFn)
          endDecoderQuery(fn: isFinishedFn)
          endDecoderQuery(fn: getErrorCodeFn)
          endDecoderErrorString(fn: errorStringFn)
          let closed = closeLibrary(library: library).value
          let primary = BrotliError(message: "brotli.decompress: BrotliDecoderCreateInstance failed")
          produce Err(if (closed == 0) {
            produce primary
          } else {
            produce withErrorDetail(primary: primary, extra: "dlclose failed for system libbrotlidec")
          })
        } else {
          produce match allocateBuffer(capacity: scratchCapacity, prefix: "brotli.decompress") {
            Err(error) => {
              callDecoderDestroy(fn: *destroyFn, state: state)
              endDecoderDecompress(fn: decompressFn)
              endDecoderDestroy(fn: destroyFn)
              endDecoderQuery(fn: isFinishedFn)
              endDecoderQuery(fn: getErrorCodeFn)
              endDecoderErrorString(fn: errorStringFn)
              let closed = closeLibrary(library: library).value
              produce Err(if (closed == 0) {
                produce error
              } else {
                produce withErrorDetail(primary: error, extra: "dlclose failed for system libbrotlidec")
              })
            },
            Ok(=scratch) => {
              let =availIn = makeSizeSlot()
              let =nextIn = makeConstBytePtrSlot()
              let =availOut = makeSizeSlot()
              let =nextOut = makeBytePtrSlot()
              produce Ok(BrotliDecompressor(
                library: library,
                state: state,
                decompressFn: decompressFn,
                destroyFn: destroyFn,
                isFinishedFn: isFinishedFn,
                getErrorCodeFn: getErrorCodeFn,
                errorStringFn: errorStringFn,
                availIn: availIn,
                nextIn: nextIn,
                availOut: availOut,
                nextOut: nextOut,
                scratch: scratch,
                maximumOutputBytes: maximumOutputBytes,
                totalOutputBytes: 0,
                finished: false,
                sawInput: false,
              ))
            },
          }
        }
      },
    },
  }
}

function drainDecompressPush(
  decompressor: =BrotliDecompressor,
  hasMoreSlices: Bool,
  chunks: List<Bytes>,
): =DrainDecompressResult {
  let BrotliDecompressor(
    library,
    state,
    =decompressFn,
    =destroyFn,
    =isFinishedFn,
    =getErrorCodeFn,
    =errorStringFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    finished,
    sawInput,
  ) = decompressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let availBefore = getSizeSlot(of: *availIn).value
  let remainingBudget = exactSub(
    left: maximumOutputBytes,
    right: totalOutputBytes,
    message: "brotli decompress output budget underflow",
  )
  let stepCapacity = if (remainingBudget >= scratchCapacity) {
    produce scratchCapacity
  } else {
    produce exactAdd(left: remainingBudget, right: 1, message: "brotli decompress step capacity overflow")
  }
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setSizeSlot(of: *availOut, to: HostSize(value: stepCapacity))
  setBytePtr(of: *nextOut, to: byteView(of: outputPointer))
  let result = callDecoderDecompress(
    fn: *decompressFn,
    state: state,
    availIn: *availIn,
    nextIn: *nextIn,
    availOut: *availOut,
    nextOut: *nextOut,
    totalOut: noSizePtr,
  ).value
  if (result == brotliDecodeError) {
    let code = callDecoderQuery(fn: *getErrorCodeFn, state: state).value
    let reason = readErrorName(
      name: callDecoderErrorString(fn: *errorStringFn, code: CInt(value: code)),
      code: code,
    )
    let =failed = BrotliDecompressor(
      library: library,
      state: state,
      decompressFn: decompressFn,
      destroyFn: destroyFn,
      isFinishedFn: isFinishedFn,
      getErrorCodeFn: getErrorCodeFn,
      errorStringFn: errorStringFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      finished: finished,
      sawInput: sawInput,
    )
    return DrainDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: BrotliError(message: "brotli.decompress: BrotliDecoderDecompressStream: " + reason),
    ))
  }
  let availAfter = getSizeSlot(of: *availIn).value
  let outAfter = getSizeSlot(of: *availOut).value
  let produced = exactSub(left: stepCapacity, right: outAfter, message: "brotli decompress output count underflow")
  if (produced > remainingBudget) {
    let =failed = BrotliDecompressor(
      library: library,
      state: state,
      decompressFn: decompressFn,
      destroyFn: destroyFn,
      isFinishedFn: isFinishedFn,
      getErrorCodeFn: getErrorCodeFn,
      errorStringFn: errorStringFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      finished: finished,
      sawInput: sawInput,
    )
    return DrainDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: BrotliError(message: "brotli.decompress: output exceeded maximumOutputBytes (" + int.toString(of: maximumOutputBytes) + ")"),
    ))
  }
  let isComplete = result == brotliDecodeSuccess
  if (isComplete && (availAfter > 0 || hasMoreSlices)) {
    let =failed = BrotliDecompressor(
      library: library,
      state: state,
      decompressFn: decompressFn,
      destroyFn: destroyFn,
      isFinishedFn: isFinishedFn,
      getErrorCodeFn: getErrorCodeFn,
      errorStringFn: errorStringFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      finished: true,
      sawInput: sawInput,
    )
    return DrainDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: BrotliError(message: "brotli.decompress: trailing data after end of brotli stream"),
    ))
  }
  let nextTotal = exactAdd(left: totalOutputBytes, right: produced, message: "brotli decompress total output overflow")
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBuffer(capacity: produced, prefix: "brotli.decompress") {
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
      let =failed = BrotliDecompressor(
        library: library,
        state: state,
        decompressFn: decompressFn,
        destroyFn: destroyFn,
        isFinishedFn: isFinishedFn,
        getErrorCodeFn: getErrorCodeFn,
        errorStringFn: errorStringFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        finished: isComplete,
        sawInput: sawInput,
      )
      produce DrainDecompressFailed(error: failDecompressor(decompressor: failed, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let =nextDecompressor = BrotliDecompressor(
        library: library,
        state: state,
        decompressFn: decompressFn,
        destroyFn: destroyFn,
        isFinishedFn: isFinishedFn,
        getErrorCodeFn: getErrorCodeFn,
        errorStringFn: errorStringFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        finished: isComplete,
        sawInput: sawInput,
      )
      if (isComplete) {
        produce DrainDecompressOk(decompressor: nextDecompressor, chunks: nextChunks)
      } else if (result == brotliDecodeNeedsMoreOutput) {
        produce drainDecompressPush(
          decompressor: nextDecompressor,
          hasMoreSlices: hasMoreSlices,
          chunks: nextChunks,
        )
      } else if (result == brotliDecodeNeedsMoreInput) {
        if (availAfter > 0) {
          if (availAfter == availBefore && produced == 0) {
            produce DrainDecompressFailed(error: failDecompressor(
              decompressor: nextDecompressor,
              primary: BrotliError(message: "brotli.decompress: BrotliDecoderDecompressStream made no progress"),
            ))
          } else {
            produce drainDecompressPush(
              decompressor: nextDecompressor,
              hasMoreSlices: hasMoreSlices,
              chunks: nextChunks,
            )
          }
        } else {
          produce DrainDecompressOk(decompressor: nextDecompressor, chunks: nextChunks)
        }
      } else {
        produce DrainDecompressFailed(error: failDecompressor(
          decompressor: nextDecompressor,
          primary: BrotliError(message: "brotli.decompress: unknown BrotliDecoderResult " + int.toString(of: result)),
        ))
      }
    },
  }
}

function clearDecompressorInput(decompressor: =BrotliDecompressor): =BrotliDecompressor {
  let BrotliDecompressor(
    library,
    state,
    =decompressFn,
    =destroyFn,
    =isFinishedFn,
    =getErrorCodeFn,
    =errorStringFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    finished,
    sawInput,
  ) = decompressor
  setSizeSlot(of: *availIn, to: HostSize(value: 0))
  setConstBytePtr(of: *nextIn, to: noConstByteView)
  return BrotliDecompressor(
    library: library,
    state: state,
    decompressFn: decompressFn,
    destroyFn: destroyFn,
    isFinishedFn: isFinishedFn,
    getErrorCodeFn: getErrorCodeFn,
    errorStringFn: errorStringFn,
    availIn: availIn,
    nextIn: nextIn,
    availOut: availOut,
    nextOut: nextOut,
    scratch: scratch,
    maximumOutputBytes: maximumOutputBytes,
    totalOutputBytes: totalOutputBytes,
    finished: finished,
    sawInput: sawInput,
  )
}

function pushDecompressSlices(
  decompressor: =BrotliDecompressor,
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  chunks: List<Bytes>,
): =BrotliDecompressStep {
  if (offset >= totalLength) {
    return BrotliDecompressedChunk(
      decompressor: decompressor,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    )
  }
  let BrotliDecompressor(
    library,
    state,
    =decompressFn,
    =destroyFn,
    =isFinishedFn,
    =getErrorCodeFn,
    =errorStringFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    finished,
    _,
  ) = decompressor
  if (finished) {
    let =failed = BrotliDecompressor(
      library: library,
      state: state,
      decompressFn: decompressFn,
      destroyFn: destroyFn,
      isFinishedFn: isFinishedFn,
      getErrorCodeFn: getErrorCodeFn,
      errorStringFn: errorStringFn,
      availIn: availIn,
      nextIn: nextIn,
      availOut: availOut,
      nextOut: nextOut,
      scratch: scratch,
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      finished: true,
      sawInput: true,
    )
    return BrotliDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: BrotliError(message: "brotli.decompress: trailing data after end of brotli stream"),
    ))
  }
  let remaining = exactSub(left: totalLength, right: offset, message: "brotli decompress slice remaining underflow")
  let pieceLength = if (remaining > inputSliceBytes) { produce inputSliceBytes } else { produce remaining }
  let nextOffset = exactAdd(left: offset, right: pieceLength, message: "brotli decompress slice end overflow")
  let hasMoreSlices = nextOffset < totalLength
  let piece = if (offset == 0 && pieceLength == totalLength) {
    produce chunk
  } else {
    produce byteModule.slice(of: chunk, from: offset, to: nextOffset)
  }
  return match allocateBuffer(capacity: pieceLength, prefix: "brotli.decompress") {
    Err(error) => {
      let =failed = BrotliDecompressor(
        library: library,
        state: state,
        decompressFn: decompressFn,
        destroyFn: destroyFn,
        isFinishedFn: isFinishedFn,
        getErrorCodeFn: getErrorCodeFn,
        errorStringFn: errorStringFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: scratch,
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: totalOutputBytes,
        finished: false,
        sawInput: true,
      )
      produce BrotliDecompressFailed(error: failDecompressor(decompressor: failed, primary: error))
    },
    Ok(=input) => {
      let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
      let inputPointer = copyBytes(destination: *inputStorage, source: *piece, count: HostSize(value: pieceLength))
      setSizeSlot(of: *availIn, to: HostSize(value: pieceLength))
      setConstBytePtr(of: *nextIn, to: constByteView(of: inputPointer))
      let =armed = BrotliDecompressor(
        library: library,
        state: state,
        decompressFn: decompressFn,
        destroyFn: destroyFn,
        isFinishedFn: isFinishedFn,
        getErrorCodeFn: getErrorCodeFn,
        errorStringFn: errorStringFn,
        availIn: availIn,
        nextIn: nextIn,
        availOut: availOut,
        nextOut: nextOut,
        scratch: scratch,
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: totalOutputBytes,
        finished: false,
        sawInput: true,
      )
      produce match drainDecompressPush(
        decompressor: armed,
        hasMoreSlices: hasMoreSlices,
        chunks: chunks,
      ) {
        DrainDecompressFailed(error) => {
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce BrotliDecompressFailed(error: error)
        },
        DrainDecompressOk(=nextDecompressor, nextChunks) => {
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

/// Push a chunk into a streaming Brotli decompressor, enforcing
/// `maximumOutputBytes` on every step and rejecting trailing data.
export function pushDecompress(decompressor: =BrotliDecompressor, chunk: Bytes): =BrotliDecompressStep {
  let length = byteModule.length(of: chunk)
  if (length == 0) {
    return BrotliDecompressedChunk(decompressor: decompressor, output: byteModule.empty)
  }
  return pushDecompressSlices(
    decompressor: decompressor,
    chunk: chunk,
    offset: 0,
    totalLength: length,
    chunks: [],
  )
}

/// Verify the Brotli stream finished cleanly and release all native resources.
export function finishDecompress(decompressor: =BrotliDecompressor): Result<Bytes, BrotliError> {
  let BrotliDecompressor(
    library,
    state,
    =decompressFn,
    =destroyFn,
    =isFinishedFn,
    =getErrorCodeFn,
    =errorStringFn,
    =availIn,
    =nextIn,
    =availOut,
    =nextOut,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    finished,
    sawInput,
  ) = decompressor
  let decoderDone = callDecoderQuery(fn: *isFinishedFn, state: state).value != 0
  let =rebuilt = BrotliDecompressor(
    library: library,
    state: state,
    decompressFn: decompressFn,
    destroyFn: destroyFn,
    isFinishedFn: isFinishedFn,
    getErrorCodeFn: getErrorCodeFn,
    errorStringFn: errorStringFn,
    availIn: availIn,
    nextIn: nextIn,
    availOut: availOut,
    nextOut: nextOut,
    scratch: scratch,
    maximumOutputBytes: maximumOutputBytes,
    totalOutputBytes: totalOutputBytes,
    finished: finished,
    sawInput: sawInput,
  )
  if (!sawInput) {
    return Err(failDecompressor(
      decompressor: rebuilt,
      primary: BrotliError(message: "brotli.decompress: truncated or empty brotli stream"),
    ))
  }
  if (!finished || !decoderDone) {
    return Err(failDecompressor(
      decompressor: rebuilt,
      primary: BrotliError(message: "brotli.decompress: truncated or incomplete brotli stream"),
    ))
  }
  return match destroyDecompressor(decompressor: rebuilt) {
    Ok(_) => Ok(byteModule.empty),
    Err(error) => Err(error),
  }
}

/// Abort a streaming Brotli decompressor and release all native resources.
export function abortDecompress(decompressor: =BrotliDecompressor): void {
  match destroyDecompressor(decompressor: decompressor) {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// One-shot Brotli decompression with a mandatory output bound.
export function decompress(bytes: Bytes, maximumOutputBytes: Int): Result<Bytes, BrotliError> {
  return match startDecompress(maximumOutputBytes: maximumOutputBytes) {
    Err(error) => Err(error),
    Ok(=decompressor) => match pushDecompress(decompressor: decompressor, chunk: bytes) {
      BrotliDecompressFailed(error) => Err(error),
      BrotliDecompressedChunk(=nextDecompressor, head) => match finishDecompress(decompressor: nextDecompressor) {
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
