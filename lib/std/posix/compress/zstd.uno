// Zstandard (RFC 8878) one-shot and linear streaming compression/decompression
// over the runtime-loaded system libzstd ABI. No zstd headers or link-time
// dependency. The reusable scratch buffer outlives ZSTD_freeCCtx/ZSTD_freeDCtx;
// per-push input slices are cleared (src = NULL, size = 0, pos = 0) before release.
import "uno:bytes" as byteModule
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import { type =Storage, type =Reservation, NullStorage, PresentStorage } from "uno:ffi/storage"

export type ZstdError = ZstdError(message: String)

let inputSliceBytes: Int = 1048576
let defaultScratchBytes: Int = 65536
let zstdParamCompressionLevel: Int = 100
let zstdEndContinue: Int = 0
let zstdEndFrame: Int = 2
let minimumLevel: Int = 1
let maximumLevel: Int = 22

extern "<dlfcn.h>" for posix {
  type "int" as CInt(value: Int)
  type "unsigned int" as CUInt(value: Int)
  type "size_t" as HostSize(value: Int)
  type "void *" as Library
  type "void *" as Symbol
  type "char *" as LoaderError
  type "const char *" as ErrorName
  type "void *" as Pointer
  type "void *" as CCtx
  type "void *" as DCtx

  view "const void *" as ConstPointer {
    interpret as constPointer(of: Pointer): ConstPointer
  }

  constant "NULL" as noLibrary: Library
  constant "NULL" as noSymbol: Symbol
  constant "NULL" as noLoaderError: LoaderError
  constant "NULL" as noErrorName: ErrorName
  constant "NULL" as noConstPointer: ConstPointer
  constant "NULL" as noCCtx: CCtx
  constant "NULL" as noDCtx: DCtx
  constant "RTLD_NOW" as loadImmediately: CInt
  constant "RTLD_LOCAL" as keepLocal: CInt

  // Public zstd streaming buffer layouts (zstd.h).
  storage "struct ZSTD_inBuffer_s" as =InBuffer {
    layout {
      "src": ConstPointer,
      "size": HostSize,
      "pos": HostSize,
    }
    zeroed as makeInBuffer(): =InBuffer
    set "src" as setInSrc(of: *InBuffer, to: ConstPointer): void
    set "size" as setInSize(of: *InBuffer, to: HostSize): void
    set "pos" as setInPos(of: *InBuffer, to: HostSize): void
    get "pos" as getInPos(of: *InBuffer): HostSize
    end as endInBuffer(of: =InBuffer): void
  }

  storage "struct ZSTD_outBuffer_s" as =OutBuffer {
    layout {
      "dst": Pointer,
      "size": HostSize,
      "pos": HostSize,
    }
    zeroed as makeOutBuffer(): =OutBuffer
    set "dst" as setOutDst(of: *OutBuffer, to: Pointer): void
    set "size" as setOutSize(of: *OutBuffer, to: HostSize): void
    set "pos" as setOutPos(of: *OutBuffer, to: HostSize): void
    get "pos" as getOutPos(of: *OutBuffer): HostSize
    end as endOutBuffer(of: =OutBuffer): void
  }

  function type "void *(*)(void)" as =CreateCCtxFn {
    symbol as createCCtxFn(of: Symbol): =CreateCCtxFn
    call as callCreateCCtx(fn: *=CreateCCtxFn): CCtx
    end as endCreateCCtx(fn: =CreateCCtxFn): void
  }
  function type "size_t (*)(void *)" as =FreeCCtxFn {
    symbol as freeCCtxFn(of: Symbol): =FreeCCtxFn
    call as callFreeCCtx(fn: *=FreeCCtxFn, cctx: CCtx): HostSize
    end as endFreeCCtx(fn: =FreeCCtxFn): void
  }
  function type "size_t (*)(void *, int, int)" as =SetParamFn {
    symbol as setParamFn(of: Symbol): =SetParamFn
    call as callSetParam(fn: *=SetParamFn, cctx: CCtx, param: CInt, value: CInt): HostSize
    end as endSetParam(fn: =SetParamFn): void
  }
  function type "size_t (*)(void *, struct ZSTD_outBuffer_s *, struct ZSTD_inBuffer_s *, int)" as =CompressStreamFn {
    symbol as compressStreamFn(of: Symbol): =CompressStreamFn
    call as callCompressStream(fn: *=CompressStreamFn, cctx: CCtx, output: *OutBuffer, input: *InBuffer, endOp: CInt): HostSize
    end as endCompressStream(fn: =CompressStreamFn): void
  }
  function type "void *(*)(void)" as =CreateDCtxFn {
    symbol as createDCtxFn(of: Symbol): =CreateDCtxFn
    call as callCreateDCtx(fn: *=CreateDCtxFn): DCtx
    end as endCreateDCtx(fn: =CreateDCtxFn): void
  }
  function type "size_t (*)(void *)" as =FreeDCtxFn {
    symbol as freeDCtxFn(of: Symbol): =FreeDCtxFn
    call as callFreeDCtx(fn: *=FreeDCtxFn, dctx: DCtx): HostSize
    end as endFreeDCtx(fn: =FreeDCtxFn): void
  }
  function type "size_t (*)(void *, struct ZSTD_outBuffer_s *, struct ZSTD_inBuffer_s *)" as =DecompressStreamFn {
    symbol as decompressStreamFn(of: Symbol): =DecompressStreamFn
    call as callDecompressStream(fn: *=DecompressStreamFn, dctx: DCtx, output: *OutBuffer, input: *InBuffer): HostSize
    end as endDecompressStream(fn: =DecompressStreamFn): void
  }
  function type "unsigned int (*)(size_t)" as =IsErrorFn {
    symbol as isErrorFn(of: Symbol): =IsErrorFn
    call as callIsError(fn: *=IsErrorFn, code: HostSize): CUInt
    end as endIsError(fn: =IsErrorFn): void
  }
  function type "const char *(*)(size_t)" as =GetErrorNameFn {
    symbol as getErrorNameFn(of: Symbol): =GetErrorNameFn
    call as callGetErrorName(fn: *=GetErrorNameFn, code: HostSize): ErrorName
    end as endGetErrorName(fn: =GetErrorNameFn): void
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

type CompressSymbols = CompressSymbols(
  create: Symbol,
  free: Symbol,
  setParam: Symbol,
  compressStream: Symbol,
  isError: Symbol,
  getErrorName: Symbol,
)

type DecompressSymbols = DecompressSymbols(
  create: Symbol,
  free: Symbol,
  decompressStream: Symbol,
  isError: Symbol,
  getErrorName: Symbol,
)

type =Buffer = Buffer(storage: =Storage, reservation: =Reservation, capacity: Int)

export type =ZstdCompressor = ZstdCompressor(
  private library: Library,
  private cctx: CCtx,
  private compressFn: =CompressStreamFn,
  private freeFn: =FreeCCtxFn,
  private isErrorFn: =IsErrorFn,
  private getErrorNameFn: =GetErrorNameFn,
  private inBuf: =InBuffer,
  private outBuf: =OutBuffer,
  private scratch: =Buffer,
)

export type =ZstdCompressStep =
  | ZstdCompressedChunk(compressor: =ZstdCompressor, output: Bytes)
  | ZstdCompressFailed(error: ZstdError)

export type =ZstdDecompressor = ZstdDecompressor(
  private library: Library,
  private dctx: DCtx,
  private decompressFn: =DecompressStreamFn,
  private freeFn: =FreeDCtxFn,
  private isErrorFn: =IsErrorFn,
  private getErrorNameFn: =GetErrorNameFn,
  private inBuf: =InBuffer,
  private outBuf: =OutBuffer,
  private scratch: =Buffer,
  private maximumOutputBytes: Int,
  private totalOutputBytes: Int,
  private frameComplete: Bool,
  private sawInput: Bool,
  private magicMatched: Int,
)

export type =ZstdDecompressStep =
  | ZstdDecompressedChunk(decompressor: =ZstdDecompressor, output: Bytes)
  | ZstdDecompressFailed(error: ZstdError)

type =DrainCompressResult =
  | DrainCompressOk(compressor: =ZstdCompressor, chunks: List<Bytes>)
  | DrainCompressFailed(error: ZstdError)

type =DrainDecompressResult =
  | DrainDecompressOk(decompressor: =ZstdDecompressor, chunks: List<Bytes>)
  | DrainDecompressFailed(error: ZstdError)

let libraryCandidates: List<String> = [
  "/opt/homebrew/opt/zstd/lib/libzstd.1.dylib",
  "/opt/homebrew/lib/libzstd.1.dylib",
  "/usr/local/opt/zstd/lib/libzstd.1.dylib",
  "/usr/local/lib/libzstd.1.dylib",
  "/usr/lib/libzstd.1.dylib",
  "libzstd.1.dylib",
  "libzstd.dylib",
  "libzstd.so.1",
  "libzstd.so",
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

function withErrorDetail(primary: ZstdError, extra: String): ZstdError {
  return ZstdError(message: primary.message + "; " + extra)
}

/// `dlerror` forgets the failure it reports, so one read leaves only the next
/// loader call's own failure pending.
function clearLoaderError(): void {
  return match loaderError() == noLoaderError {
    true => void,
    false => void,
  }
}

function openLibraryCandidates(candidates: List<String>, prefix: String): Result<Library, ZstdError> {
  return match candidates {
    [] => Err(ZstdError(message: prefix + ": system libzstd is unavailable")),
    [candidate, ...rest] => {
      clearLoaderError()
      let mode = match loadImmediately.value + keepLocal.value {
        Ok(value) => CInt(value: value),
        Err(_) => panic("zstd loader flags overflow"),
      }
      let library = openLibrary(path: *candidate, mode: mode)
      let error = loaderError()
      if (library != noLibrary && error == noLoaderError) {
        produce Ok(library)
      } else {
        if (library != noLibrary) {
          let status = closeLibrary(library: library).value
          if (status != 0) {
            produce Err(ZstdError(message: prefix + ": dlclose failed for rejected libzstd candidate"))
          } else {
            produce openLibraryCandidates(candidates: rest, prefix: prefix)
          }
        } else {
          produce openLibraryCandidates(candidates: rest, prefix: prefix)
        }
      }
    },
  }
}

function loadSymbol(library: Library, name: String, prefix: String): Result<Symbol, ZstdError> {
  clearLoaderError()
  let found = findSymbol(library: library, name: *name)
  let error = loaderError()
  return if (found != noSymbol && error == noLoaderError) {
    produce Ok(found)
  } else {
    produce Err(ZstdError(message: prefix + ": system libzstd is missing symbol " + name))
  }
}

function loadCompressSymbols(library: Library): Result<CompressSymbols, ZstdError> {
  let create = try loadSymbol(library: library, name: "ZSTD_createCCtx", prefix: "zstd.compress")
  let free = try loadSymbol(library: library, name: "ZSTD_freeCCtx", prefix: "zstd.compress")
  let setParam = try loadSymbol(library: library, name: "ZSTD_CCtx_setParameter", prefix: "zstd.compress")
  let compressStream = try loadSymbol(library: library, name: "ZSTD_compressStream2", prefix: "zstd.compress")
  let isError = try loadSymbol(library: library, name: "ZSTD_isError", prefix: "zstd.compress")
  let getErrorName = try loadSymbol(library: library, name: "ZSTD_getErrorName", prefix: "zstd.compress")
  return Ok(CompressSymbols(
    create: create,
    free: free,
    setParam: setParam,
    compressStream: compressStream,
    isError: isError,
    getErrorName: getErrorName,
  ))
}

function loadDecompressSymbols(library: Library): Result<DecompressSymbols, ZstdError> {
  let create = try loadSymbol(library: library, name: "ZSTD_createDCtx", prefix: "zstd.decompress")
  let free = try loadSymbol(library: library, name: "ZSTD_freeDCtx", prefix: "zstd.decompress")
  let decompressStream = try loadSymbol(library: library, name: "ZSTD_decompressStream", prefix: "zstd.decompress")
  let isError = try loadSymbol(library: library, name: "ZSTD_isError", prefix: "zstd.decompress")
  let getErrorName = try loadSymbol(library: library, name: "ZSTD_getErrorName", prefix: "zstd.decompress")
  return Ok(DecompressSymbols(
    create: create,
    free: free,
    decompressStream: decompressStream,
    isError: isError,
    getErrorName: getErrorName,
  ))
}

function allocateBuffer(capacity: Int, prefix: String): Result<=Buffer, ZstdError> {
  let allocated = exactAdd(left: capacity, right: 1, message: "zstd buffer allocation overflow")
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =storage = allocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      release(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(ZstdError(message: prefix + ": host buffer allocation failed"))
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

function readErrorName(name: ErrorName): String {
  if (name == noErrorName) {
    return "unknown zstd error"
  }
  let length = errorNameLength(name: name).value
  if (length <= 0) {
    return "unknown zstd error"
  }
  return match allocateBuffer(capacity: length, prefix: "zstd") {
    Err(_) => "zstd error",
    Ok(=buffer) => {
      let Buffer(=storage, =reservation, _) = buffer
      copyErrorName(destination: *storage, source: name, count: HostSize(value: length))
      fill(destination: *storage atBytes length, value: CInt(value: 0), count: HostSize(value: 1))
      let copied = byteModule.adoptStorage(storage: storage, initializedBytes: length, reservation: reservation)
      produce match byteModule.toUtf8(of: copied) {
        Some(text) => text,
        None => "non-UTF-8 zstd error",
      }
    },
  }
}

function destroyCompressor(compressor: =ZstdCompressor): Result<Int, ZstdError> {
  let ZstdCompressor(
    library,
    cctx,
    =compressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
  ) = compressor
  let freeStatus = callFreeCCtx(fn: *freeFn, cctx: cctx)
  let freeFailed = callIsError(fn: *isErrorFn, code: freeStatus).value != 0
  let freeMessage = if (freeFailed) {
    produce readErrorName(name: callGetErrorName(fn: *getErrorNameFn, code: freeStatus))
  } else {
    produce ""
  }
  endCompressStream(fn: compressFn)
  endFreeCCtx(fn: freeFn)
  endIsError(fn: isErrorFn)
  endGetErrorName(fn: getErrorNameFn)
  endInBuffer(of: inBuf)
  endOutBuffer(of: outBuf)
  releaseBuffer(buffer: scratch)
  let closed = closeLibrary(library: library).value
  if (!freeFailed && closed == 0) {
    return Ok(0)
  }
  if (freeFailed && closed != 0) {
    return Err(ZstdError(message: "zstd.compress: ZSTD_freeCCtx: " + freeMessage + "; dlclose failed for system libzstd"))
  }
  if (freeFailed) {
    return Err(ZstdError(message: "zstd.compress: ZSTD_freeCCtx: " + freeMessage))
  }
  return Err(ZstdError(message: "zstd.compress: dlclose failed for system libzstd"))
}

function destroyDecompressor(decompressor: =ZstdDecompressor): Result<Int, ZstdError> {
  let ZstdDecompressor(
    library,
    dctx,
    =decompressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
    _,
    _,
    _,
    _,
    _,
  ) = decompressor
  let freeStatus = callFreeDCtx(fn: *freeFn, dctx: dctx)
  let freeFailed = callIsError(fn: *isErrorFn, code: freeStatus).value != 0
  let freeMessage = if (freeFailed) {
    produce readErrorName(name: callGetErrorName(fn: *getErrorNameFn, code: freeStatus))
  } else {
    produce ""
  }
  endDecompressStream(fn: decompressFn)
  endFreeDCtx(fn: freeFn)
  endIsError(fn: isErrorFn)
  endGetErrorName(fn: getErrorNameFn)
  endInBuffer(of: inBuf)
  endOutBuffer(of: outBuf)
  releaseBuffer(buffer: scratch)
  let closed = closeLibrary(library: library).value
  if (!freeFailed && closed == 0) {
    return Ok(0)
  }
  if (freeFailed && closed != 0) {
    return Err(ZstdError(message: "zstd.decompress: ZSTD_freeDCtx: " + freeMessage + "; dlclose failed for system libzstd"))
  }
  if (freeFailed) {
    return Err(ZstdError(message: "zstd.decompress: ZSTD_freeDCtx: " + freeMessage))
  }
  return Err(ZstdError(message: "zstd.decompress: dlclose failed for system libzstd"))
}

function failCompressor(compressor: =ZstdCompressor, primary: ZstdError): ZstdError {
  return match destroyCompressor(compressor: compressor) {
    Ok(_) => primary,
    Err(cleanup) => withErrorDetail(primary: primary, extra: cleanup.message),
  }
}

function failDecompressor(decompressor: =ZstdDecompressor, primary: ZstdError): ZstdError {
  return match destroyDecompressor(decompressor: decompressor) {
    Ok(_) => primary,
    Err(cleanup) => withErrorDetail(primary: primary, extra: cleanup.message),
  }
}

/// Start a linear streaming Zstandard compressor at an explicit level (1..22).
export function startCompress(level: Int): Result<=ZstdCompressor, ZstdError> {
  if (level < minimumLevel || level > maximumLevel) {
    return Err(ZstdError(message: "zstd.compress: compression level must be between 1 and 22"))
  }
  return match openLibraryCandidates(candidates: libraryCandidates, prefix: "zstd.compress") {
    Err(error) => Err(error),
    Ok(library) => match loadCompressSymbols(library: library) {
      Err(error) => {
        let closed = closeLibrary(library: library).value
        produce Err(if (closed == 0) {
          produce error
        } else {
          produce withErrorDetail(primary: error, extra: "dlclose failed for system libzstd")
        })
      },
      Ok(symbols) => {
        let =createFn = createCCtxFn(of: symbols.create)
        let =freeFn = freeCCtxFn(of: symbols.free)
        let =setParamFn = setParamFn(of: symbols.setParam)
        let =compressFn = compressStreamFn(of: symbols.compressStream)
        let =isErrorFn = isErrorFn(of: symbols.isError)
        let =getErrorNameFn = getErrorNameFn(of: symbols.getErrorName)
        let cctx = callCreateCCtx(fn: *createFn)
        endCreateCCtx(fn: createFn)
        if (cctx == noCCtx) {
          endSetParam(fn: setParamFn)
          endCompressStream(fn: compressFn)
          endFreeCCtx(fn: freeFn)
          endIsError(fn: isErrorFn)
          endGetErrorName(fn: getErrorNameFn)
          let closed = closeLibrary(library: library).value
          let primary = ZstdError(message: "zstd.compress: ZSTD_createCCtx failed")
          produce Err(if (closed == 0) {
            produce primary
          } else {
            produce withErrorDetail(primary: primary, extra: "dlclose failed for system libzstd")
          })
        } else {
          let paramResult = callSetParam(
            fn: *setParamFn,
            cctx: cctx,
            param: CInt(value: zstdParamCompressionLevel),
            value: CInt(value: level),
          )
          endSetParam(fn: setParamFn)
          if (callIsError(fn: *isErrorFn, code: paramResult).value != 0) {
            let reason = readErrorName(name: callGetErrorName(fn: *getErrorNameFn, code: paramResult))
            let freed = callIsError(fn: *isErrorFn, code: callFreeCCtx(fn: *freeFn, cctx: cctx)).value == 0
            endCompressStream(fn: compressFn)
            endFreeCCtx(fn: freeFn)
            endIsError(fn: isErrorFn)
            endGetErrorName(fn: getErrorNameFn)
            let closed = closeLibrary(library: library).value
            let rejected = ZstdError(message: "zstd.compress: ZSTD_CCtx_setParameter: " + reason)
            let primary = freed ? rejected : withErrorDetail(primary: rejected, extra: "ZSTD_freeCCtx failed")
            produce Err(if (closed == 0) {
              produce primary
            } else {
              produce withErrorDetail(primary: primary, extra: "dlclose failed for system libzstd")
            })
          } else {
            produce match allocateBuffer(capacity: defaultScratchBytes, prefix: "zstd.compress") {
              Err(error) => {
                let freed = callIsError(fn: *isErrorFn, code: callFreeCCtx(fn: *freeFn, cctx: cctx)).value == 0
                endCompressStream(fn: compressFn)
                endFreeCCtx(fn: freeFn)
                endIsError(fn: isErrorFn)
                endGetErrorName(fn: getErrorNameFn)
                let primary = freed ? error : withErrorDetail(primary: error, extra: "ZSTD_freeCCtx failed")
                let closed = closeLibrary(library: library).value
                produce Err(if (closed == 0) {
                  produce primary
                } else {
                  produce withErrorDetail(primary: primary, extra: "dlclose failed for system libzstd")
                })
              },
              Ok(=scratch) => {
                let =inBuf = makeInBuffer()
                let =outBuf = makeOutBuffer()
                produce Ok(ZstdCompressor(
                  library: library,
                  cctx: cctx,
                  compressFn: compressFn,
                  freeFn: freeFn,
                  isErrorFn: isErrorFn,
                  getErrorNameFn: getErrorNameFn,
                  inBuf: inBuf,
                  outBuf: outBuf,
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
  compressor: =ZstdCompressor,
  inputLength: Int,
  chunks: List<Bytes>,
): =DrainCompressResult {
  let ZstdCompressor(
    library,
    cctx,
    =compressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
  ) = compressor
  let posBefore = getInPos(of: *inBuf).value
  if (posBefore >= inputLength) {
    let =done = ZstdCompressor(
      library: library,
      cctx: cctx,
      compressFn: compressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: scratch,
    )
    return DrainCompressOk(compressor: done, chunks: chunks)
  }
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutDst(of: *outBuf, to: outputPointer)
  setOutSize(of: *outBuf, to: HostSize(value: scratchCapacity))
  setOutPos(of: *outBuf, to: HostSize(value: 0))
  let status = callCompressStream(
    fn: *compressFn,
    cctx: cctx,
    output: *outBuf,
    input: *inBuf,
    endOp: CInt(value: zstdEndContinue),
  )
  if (callIsError(fn: *isErrorFn, code: status).value != 0) {
    let reason = readErrorName(name: callGetErrorName(fn: *getErrorNameFn, code: status))
    let =failed = ZstdCompressor(
      library: library,
      cctx: cctx,
      compressFn: compressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return DrainCompressFailed(error: failCompressor(
      compressor: failed,
      primary: ZstdError(message: "zstd.compress: ZSTD_compressStream2: " + reason),
    ))
  }
  let posAfter = getInPos(of: *inBuf).value
  let produced = getOutPos(of: *outBuf).value
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBuffer(capacity: produced, prefix: "zstd.compress") {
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
      let =failed = ZstdCompressor(
        library: library,
        cctx: cctx,
        compressFn: compressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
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
      let =nextCompressor = ZstdCompressor(
        library: library,
        cctx: cctx,
        compressFn: compressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      if (posAfter < inputLength) {
        if (posAfter == posBefore && produced == 0) {
          produce DrainCompressFailed(error: failCompressor(
            compressor: nextCompressor,
            primary: ZstdError(message: "zstd.compress: ZSTD_compressStream2 made no progress"),
          ))
        } else {
          produce drainCompressPush(compressor: nextCompressor, inputLength: inputLength, chunks: nextChunks)
        }
      } else {
        produce DrainCompressOk(compressor: nextCompressor, chunks: nextChunks)
      }
    },
  }
}

function clearCompressorInput(compressor: =ZstdCompressor): =ZstdCompressor {
  let ZstdCompressor(
    library,
    cctx,
    =compressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
  ) = compressor
  setInSrc(of: *inBuf, to: noConstPointer)
  setInSize(of: *inBuf, to: HostSize(value: 0))
  setInPos(of: *inBuf, to: HostSize(value: 0))
  return ZstdCompressor(
    library: library,
    cctx: cctx,
    compressFn: compressFn,
    freeFn: freeFn,
    isErrorFn: isErrorFn,
    getErrorNameFn: getErrorNameFn,
    inBuf: inBuf,
    outBuf: outBuf,
    scratch: scratch,
  )
}

function pushCompressSlices(
  compressor: =ZstdCompressor,
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  chunks: List<Bytes>,
): =ZstdCompressStep {
  if (offset >= totalLength) {
    return ZstdCompressedChunk(
      compressor: compressor,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    )
  }
  let remaining = exactSub(left: totalLength, right: offset, message: "zstd compress slice remaining underflow")
  let pieceLength = if (remaining > inputSliceBytes) { produce inputSliceBytes } else { produce remaining }
  let nextOffset = exactAdd(left: offset, right: pieceLength, message: "zstd compress slice end overflow")
  let piece = if (offset == 0 && pieceLength == totalLength) {
    produce chunk
  } else {
    produce byteModule.slice(of: chunk, from: offset, to: nextOffset)
  }
  return match allocateBuffer(capacity: pieceLength, prefix: "zstd.compress") {
    Err(error) => ZstdCompressFailed(error: failCompressor(compressor: compressor, primary: error)),
    Ok(=input) => {
      let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
      let inputPointer = copyBytes(destination: *inputStorage, source: *piece, count: HostSize(value: pieceLength))
      let ZstdCompressor(
        library,
        cctx,
        =compressFn,
        =freeFn,
        =isErrorFn,
        =getErrorNameFn,
        =inBuf,
        =outBuf,
        =scratch,
      ) = compressor
      setInSrc(of: *inBuf, to: constPointer(of: inputPointer))
      setInSize(of: *inBuf, to: HostSize(value: pieceLength))
      setInPos(of: *inBuf, to: HostSize(value: 0))
      let =armed = ZstdCompressor(
        library: library,
        cctx: cctx,
        compressFn: compressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
        scratch: scratch,
      )
      produce match drainCompressPush(compressor: armed, inputLength: pieceLength, chunks: chunks) {
        DrainCompressFailed(error) => {
          releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
          produce ZstdCompressFailed(error: error)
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

/// Push a chunk into a streaming Zstandard compressor.
export function pushCompress(compressor: =ZstdCompressor, chunk: Bytes): =ZstdCompressStep {
  let length = byteModule.length(of: chunk)
  if (length == 0) {
    return ZstdCompressedChunk(compressor: compressor, output: byteModule.empty)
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
  compressor: =ZstdCompressor,
  chunks: List<Bytes>,
): Result<Bytes, ZstdError> {
  let ZstdCompressor(
    library,
    cctx,
    =compressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
  ) = compressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  setInSrc(of: *inBuf, to: noConstPointer)
  setInSize(of: *inBuf, to: HostSize(value: 0))
  setInPos(of: *inBuf, to: HostSize(value: 0))
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutDst(of: *outBuf, to: outputPointer)
  setOutSize(of: *outBuf, to: HostSize(value: scratchCapacity))
  setOutPos(of: *outBuf, to: HostSize(value: 0))
  let remaining = callCompressStream(
    fn: *compressFn,
    cctx: cctx,
    output: *outBuf,
    input: *inBuf,
    endOp: CInt(value: zstdEndFrame),
  )
  if (callIsError(fn: *isErrorFn, code: remaining).value != 0) {
    let reason = readErrorName(name: callGetErrorName(fn: *getErrorNameFn, code: remaining))
    let =failed = ZstdCompressor(
      library: library,
      cctx: cctx,
      compressFn: compressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
    )
    return Err(failCompressor(
      compressor: failed,
      primary: ZstdError(message: "zstd.compress: ZSTD_compressStream2(ZSTD_e_end): " + reason),
    ))
  }
  let produced = getOutPos(of: *outBuf).value
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBuffer(capacity: produced, prefix: "zstd.compress") {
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
      let =failed = ZstdCompressor(
        library: library,
        cctx: cctx,
        compressFn: compressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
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
      let =nextCompressor = ZstdCompressor(
        library: library,
        cctx: cctx,
        compressFn: compressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      )
      if (remaining.value == 0) {
        produce match destroyCompressor(compressor: nextCompressor) {
          Ok(_) => Ok(byteModule.concatAll(chunks: list.reverse(of: nextChunks))),
          Err(error) => Err(error),
        }
      } else if (produced == 0) {
        produce Err(failCompressor(
          compressor: nextCompressor,
          primary: ZstdError(message: "zstd.compress: ZSTD_compressStream2(ZSTD_e_end) made no progress"),
        ))
      } else {
        produce drainCompressFinish(compressor: nextCompressor, chunks: nextChunks)
      }
    },
  }
}

/// Finish the Zstandard frame, flush remaining compressed bytes, and free resources.
export function finishCompress(compressor: =ZstdCompressor): Result<Bytes, ZstdError> {
  return drainCompressFinish(compressor: compressor, chunks: [])
}

/// Abort a streaming Zstandard compressor and release all native resources.
export function abortCompress(compressor: =ZstdCompressor): void {
  match destroyCompressor(compressor: compressor) {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// One-shot Zstandard compression at an explicit level (1..22).
export function compress(bytes: Bytes, level: Int): Result<Bytes, ZstdError> {
  return match startCompress(level: level) {
    Err(error) => Err(error),
    Ok(=compressor) => match pushCompress(compressor: compressor, chunk: bytes) {
      ZstdCompressFailed(error) => Err(error),
      ZstdCompressedChunk(=nextCompressor, head) => match finishCompress(compressor: nextCompressor) {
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

/// Start a linear streaming Zstandard decompressor with a mandatory output bound.
export function startDecompress(maximumOutputBytes: Int): Result<=ZstdDecompressor, ZstdError> {
  if (maximumOutputBytes < 0) {
    return Err(ZstdError(message: "zstd.decompress: maximumOutputBytes must be non-negative"))
  }
  let scratchCapacity = if (maximumOutputBytes >= defaultScratchBytes) {
    produce defaultScratchBytes
  } else {
    produce exactAdd(left: maximumOutputBytes, right: 1, message: "zstd decompress scratch size overflow")
  }
  return match openLibraryCandidates(candidates: libraryCandidates, prefix: "zstd.decompress") {
    Err(error) => Err(error),
    Ok(library) => match loadDecompressSymbols(library: library) {
      Err(error) => {
        let closed = closeLibrary(library: library).value
        produce Err(if (closed == 0) {
          produce error
        } else {
          produce withErrorDetail(primary: error, extra: "dlclose failed for system libzstd")
        })
      },
      Ok(symbols) => {
        let =createFn = createDCtxFn(of: symbols.create)
        let =freeFn = freeDCtxFn(of: symbols.free)
        let =decompressFn = decompressStreamFn(of: symbols.decompressStream)
        let =isErrorFn = isErrorFn(of: symbols.isError)
        let =getErrorNameFn = getErrorNameFn(of: symbols.getErrorName)
        let dctx = callCreateDCtx(fn: *createFn)
        endCreateDCtx(fn: createFn)
        if (dctx == noDCtx) {
          endDecompressStream(fn: decompressFn)
          endFreeDCtx(fn: freeFn)
          endIsError(fn: isErrorFn)
          endGetErrorName(fn: getErrorNameFn)
          let closed = closeLibrary(library: library).value
          let primary = ZstdError(message: "zstd.decompress: ZSTD_createDCtx failed")
          produce Err(if (closed == 0) {
            produce primary
          } else {
            produce withErrorDetail(primary: primary, extra: "dlclose failed for system libzstd")
          })
        } else {
          produce match allocateBuffer(capacity: scratchCapacity, prefix: "zstd.decompress") {
            Err(error) => {
              let freed = callIsError(fn: *isErrorFn, code: callFreeDCtx(fn: *freeFn, dctx: dctx)).value == 0
              endDecompressStream(fn: decompressFn)
              endFreeDCtx(fn: freeFn)
              endIsError(fn: isErrorFn)
              endGetErrorName(fn: getErrorNameFn)
              let primary = freed ? error : withErrorDetail(primary: error, extra: "ZSTD_freeDCtx failed")
              let closed = closeLibrary(library: library).value
              produce Err(if (closed == 0) {
                produce primary
              } else {
                produce withErrorDetail(primary: primary, extra: "dlclose failed for system libzstd")
              })
            },
            Ok(=scratch) => {
              let =inBuf = makeInBuffer()
              let =outBuf = makeOutBuffer()
              produce Ok(ZstdDecompressor(
                library: library,
                dctx: dctx,
                decompressFn: decompressFn,
                freeFn: freeFn,
                isErrorFn: isErrorFn,
                getErrorNameFn: getErrorNameFn,
                inBuf: inBuf,
                outBuf: outBuf,
                scratch: scratch,
                maximumOutputBytes: maximumOutputBytes,
                totalOutputBytes: 0,
                frameComplete: false,
                sawInput: false,
                magicMatched: 0,
              ))
            },
          }
        }
      },
    },
  }
}

function validateFrameMagic(
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  matched: Int,
): Result<Int, ZstdError> {
  if (matched >= 4 || offset >= totalLength) {
    return Ok(matched)
  }
  let byte = match byteModule.readU8(of: chunk, at: offset) {
    Ok(v) => v,
    Err(_) => panic("zstd magic byte index out of range"),
  }
  let expected = if (matched == 0) {
    produce 40
  } else if (matched == 1) {
    produce 181
  } else if (matched == 2) {
    produce 47
  } else {
    produce 253
  }
  if (byte != expected) {
    if (matched == 0 && byte >= 80 && byte <= 95) {
      return Err(ZstdError(message: "zstd.decompress: skippable zstd frames are not supported"))
    }
    return Err(ZstdError(message: "zstd.decompress: invalid zstd frame magic"))
  }
  return validateFrameMagic(
    chunk: chunk,
    offset: exactAdd(left: offset, right: 1, message: "zstd magic offset overflow"),
    totalLength: totalLength,
    matched: exactAdd(left: matched, right: 1, message: "zstd magic count overflow"),
  )
}

function clearDecompressorInput(decompressor: =ZstdDecompressor): =ZstdDecompressor {
  let ZstdDecompressor(
    library,
    dctx,
    =decompressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    frameComplete,
    sawInput,
    magicMatched,
  ) = decompressor
  setInSrc(of: *inBuf, to: noConstPointer)
  setInSize(of: *inBuf, to: HostSize(value: 0))
  setInPos(of: *inBuf, to: HostSize(value: 0))
  return ZstdDecompressor(
    library: library,
    dctx: dctx,
    decompressFn: decompressFn,
    freeFn: freeFn,
    isErrorFn: isErrorFn,
    getErrorNameFn: getErrorNameFn,
    inBuf: inBuf,
    outBuf: outBuf,
    scratch: scratch,
    maximumOutputBytes: maximumOutputBytes,
    totalOutputBytes: totalOutputBytes,
    frameComplete: frameComplete,
    sawInput: sawInput,
    magicMatched: magicMatched,
  )
}

function drainDecompressPush(
  decompressor: =ZstdDecompressor,
  inputLength: Int,
  hasMoreSlices: Bool,
  chunks: List<Bytes>,
): =DrainDecompressResult {
  let ZstdDecompressor(
    library,
    dctx,
    =decompressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    frameComplete,
    sawInput,
    magicMatched,
  ) = decompressor
  let Buffer(=scratchStorage, =scratchReservation, scratchCapacity) = scratch
  let posBefore = getInPos(of: *inBuf).value
  let remainingBudget = exactSub(
    left: maximumOutputBytes,
    right: totalOutputBytes,
    message: "zstd decompress output budget underflow",
  )
  let stepCapacity = if (remainingBudget >= scratchCapacity) {
    produce scratchCapacity
  } else {
    produce exactAdd(left: remainingBudget, right: 1, message: "zstd decompress step capacity overflow")
  }
  let outputPointer = filledPointer(destination: *scratchStorage, value: CInt(value: 0), count: HostSize(value: 0))
  setOutDst(of: *outBuf, to: outputPointer)
  setOutSize(of: *outBuf, to: HostSize(value: stepCapacity))
  setOutPos(of: *outBuf, to: HostSize(value: 0))
  let status = callDecompressStream(
    fn: *decompressFn,
    dctx: dctx,
    output: *outBuf,
    input: *inBuf,
  )
  if (callIsError(fn: *isErrorFn, code: status).value != 0) {
    let reason = readErrorName(name: callGetErrorName(fn: *getErrorNameFn, code: status))
    let =failed = ZstdDecompressor(
      library: library,
      dctx: dctx,
      decompressFn: decompressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      frameComplete: frameComplete,
      sawInput: sawInput,
      magicMatched: magicMatched,
    )
    return DrainDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: ZstdError(message: "zstd.decompress: ZSTD_decompressStream: " + reason),
    ))
  }
  let posAfter = getInPos(of: *inBuf).value
  let produced = getOutPos(of: *outBuf).value
  if (produced > remainingBudget) {
    let =failed = ZstdDecompressor(
      library: library,
      dctx: dctx,
      decompressFn: decompressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      frameComplete: frameComplete,
      sawInput: sawInput,
      magicMatched: magicMatched,
    )
    return DrainDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: ZstdError(message: "zstd.decompress: output exceeded maximumOutputBytes (" + int.toString(of: maximumOutputBytes) + ")"),
    ))
  }
  let isComplete = status.value == 0
  if (isComplete && (posAfter < inputLength || hasMoreSlices)) {
    let =failed = ZstdDecompressor(
      library: library,
      dctx: dctx,
      decompressFn: decompressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      frameComplete: true,
      sawInput: sawInput,
      magicMatched: magicMatched,
    )
    return DrainDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: ZstdError(message: "zstd.decompress: trailing data after end of zstd frame"),
    ))
  }
  let nextTotal = exactAdd(left: totalOutputBytes, right: produced, message: "zstd decompress total output overflow")
  let copied = if (produced == 0) {
    produce Ok(byteModule.empty)
  } else {
    produce match allocateBuffer(capacity: produced, prefix: "zstd.decompress") {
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
      let =failed = ZstdDecompressor(
        library: library,
        dctx: dctx,
        decompressFn: decompressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        frameComplete: isComplete,
        sawInput: sawInput,
        magicMatched: magicMatched,
      )
      produce DrainDecompressFailed(error: failDecompressor(decompressor: failed, primary: error))
    },
    Ok(piece) => {
      let nextChunks = if (produced > 0) {
        produce list.prepend(item: piece, onto: chunks)
      } else {
        produce chunks
      }
      let =nextDecompressor = ZstdDecompressor(
        library: library,
        dctx: dctx,
        decompressFn: decompressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
        scratch: Buffer(storage: scratchStorage, reservation: scratchReservation, capacity: scratchCapacity),
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: nextTotal,
        frameComplete: isComplete,
        sawInput: sawInput,
        magicMatched: magicMatched,
      )
      if (isComplete) {
        produce DrainDecompressOk(decompressor: nextDecompressor, chunks: nextChunks)
      } else if (posAfter < inputLength) {
        if (posAfter == posBefore && produced == 0) {
          produce DrainDecompressFailed(error: failDecompressor(
            decompressor: nextDecompressor,
            primary: ZstdError(message: "zstd.decompress: ZSTD_decompressStream made no progress"),
          ))
        } else {
          produce drainDecompressPush(
            decompressor: nextDecompressor,
            inputLength: inputLength,
            hasMoreSlices: hasMoreSlices,
            chunks: nextChunks,
          )
        }
      } else if (produced == stepCapacity) {
        // Output buffer filled completely; drain any remaining internal buffer.
        produce drainDecompressPush(
          decompressor: nextDecompressor,
          inputLength: inputLength,
          hasMoreSlices: hasMoreSlices,
          chunks: nextChunks,
        )
      } else {
        produce DrainDecompressOk(decompressor: nextDecompressor, chunks: nextChunks)
      }
    },
  }
}

function pushDecompressSlices(
  decompressor: =ZstdDecompressor,
  chunk: Bytes,
  offset: Int,
  totalLength: Int,
  chunks: List<Bytes>,
): =ZstdDecompressStep {
  if (offset >= totalLength) {
    return ZstdDecompressedChunk(
      decompressor: decompressor,
      output: byteModule.concatAll(chunks: list.reverse(of: chunks)),
    )
  }
  let ZstdDecompressor(
    library,
    dctx,
    =decompressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    frameComplete,
    _,
    magicMatched,
  ) = decompressor
  if (frameComplete) {
    let =failed = ZstdDecompressor(
      library: library,
      dctx: dctx,
      decompressFn: decompressFn,
      freeFn: freeFn,
      isErrorFn: isErrorFn,
      getErrorNameFn: getErrorNameFn,
      inBuf: inBuf,
      outBuf: outBuf,
      scratch: scratch,
      maximumOutputBytes: maximumOutputBytes,
      totalOutputBytes: totalOutputBytes,
      frameComplete: true,
      sawInput: true,
      magicMatched: magicMatched,
    )
    return ZstdDecompressFailed(error: failDecompressor(
      decompressor: failed,
      primary: ZstdError(message: "zstd.decompress: trailing data after end of zstd frame"),
    ))
  }
  let remaining = exactSub(left: totalLength, right: offset, message: "zstd decompress slice remaining underflow")
  let pieceLength = if (remaining > inputSliceBytes) { produce inputSliceBytes } else { produce remaining }
  let nextOffset = exactAdd(left: offset, right: pieceLength, message: "zstd decompress slice end overflow")
  let hasMoreSlices = nextOffset < totalLength
  let piece = if (offset == 0 && pieceLength == totalLength) {
    produce chunk
  } else {
    produce byteModule.slice(of: chunk, from: offset, to: nextOffset)
  }
  return match validateFrameMagic(chunk: piece, offset: 0, totalLength: pieceLength, matched: magicMatched) {
    Err(error) => {
      let =failed = ZstdDecompressor(
        library: library,
        dctx: dctx,
        decompressFn: decompressFn,
        freeFn: freeFn,
        isErrorFn: isErrorFn,
        getErrorNameFn: getErrorNameFn,
        inBuf: inBuf,
        outBuf: outBuf,
        scratch: scratch,
        maximumOutputBytes: maximumOutputBytes,
        totalOutputBytes: totalOutputBytes,
        frameComplete: false,
        sawInput: true,
        magicMatched: magicMatched,
      )
      produce ZstdDecompressFailed(error: failDecompressor(decompressor: failed, primary: error))
    },
    Ok(nextMagicMatched) => match allocateBuffer(capacity: pieceLength, prefix: "zstd.decompress") {
      Err(error) => {
        let =failed = ZstdDecompressor(
          library: library,
          dctx: dctx,
          decompressFn: decompressFn,
          freeFn: freeFn,
          isErrorFn: isErrorFn,
          getErrorNameFn: getErrorNameFn,
          inBuf: inBuf,
          outBuf: outBuf,
          scratch: scratch,
          maximumOutputBytes: maximumOutputBytes,
          totalOutputBytes: totalOutputBytes,
          frameComplete: false,
          sawInput: true,
          magicMatched: nextMagicMatched,
        )
        produce ZstdDecompressFailed(error: failDecompressor(decompressor: failed, primary: error))
      },
      Ok(=input) => {
        let Buffer(=inputStorage, =inputReservation, inputCapacity) = input
        let inputPointer = copyBytes(destination: *inputStorage, source: *piece, count: HostSize(value: pieceLength))
        setInSrc(of: *inBuf, to: constPointer(of: inputPointer))
        setInSize(of: *inBuf, to: HostSize(value: pieceLength))
        setInPos(of: *inBuf, to: HostSize(value: 0))
        let =armed = ZstdDecompressor(
          library: library,
          dctx: dctx,
          decompressFn: decompressFn,
          freeFn: freeFn,
          isErrorFn: isErrorFn,
          getErrorNameFn: getErrorNameFn,
          inBuf: inBuf,
          outBuf: outBuf,
          scratch: scratch,
          maximumOutputBytes: maximumOutputBytes,
          totalOutputBytes: totalOutputBytes,
          frameComplete: false,
          sawInput: true,
          magicMatched: nextMagicMatched,
        )
        produce match drainDecompressPush(
          decompressor: armed,
          inputLength: pieceLength,
          hasMoreSlices: hasMoreSlices,
          chunks: chunks,
        ) {
          DrainDecompressFailed(error) => {
            releaseBuffer(buffer: Buffer(storage: inputStorage, reservation: inputReservation, capacity: inputCapacity))
            produce ZstdDecompressFailed(error: error)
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
    },
  }
}

/// Push a chunk into a streaming Zstandard decompressor, enforcing
/// `maximumOutputBytes` on every step and rejecting trailing data.
export function pushDecompress(decompressor: =ZstdDecompressor, chunk: Bytes): =ZstdDecompressStep {
  let length = byteModule.length(of: chunk)
  if (length == 0) {
    return ZstdDecompressedChunk(decompressor: decompressor, output: byteModule.empty)
  }
  return pushDecompressSlices(
    decompressor: decompressor,
    chunk: chunk,
    offset: 0,
    totalLength: length,
    chunks: [],
  )
}

/// Verify the Zstandard frame finished cleanly and release all native resources.
export function finishDecompress(decompressor: =ZstdDecompressor): Result<Bytes, ZstdError> {
  let ZstdDecompressor(
    library,
    dctx,
    =decompressFn,
    =freeFn,
    =isErrorFn,
    =getErrorNameFn,
    =inBuf,
    =outBuf,
    =scratch,
    maximumOutputBytes,
    totalOutputBytes,
    frameComplete,
    sawInput,
    magicMatched,
  ) = decompressor
  let =rebuilt = ZstdDecompressor(
    library: library,
    dctx: dctx,
    decompressFn: decompressFn,
    freeFn: freeFn,
    isErrorFn: isErrorFn,
    getErrorNameFn: getErrorNameFn,
    inBuf: inBuf,
    outBuf: outBuf,
    scratch: scratch,
    maximumOutputBytes: maximumOutputBytes,
    totalOutputBytes: totalOutputBytes,
    frameComplete: frameComplete,
    sawInput: sawInput,
    magicMatched: magicMatched,
  )
  if (!sawInput) {
    return Err(failDecompressor(
      decompressor: rebuilt,
      primary: ZstdError(message: "zstd.decompress: truncated or empty zstd stream"),
    ))
  }
  if (!frameComplete) {
    return Err(failDecompressor(
      decompressor: rebuilt,
      primary: ZstdError(message: "zstd.decompress: truncated or incomplete zstd frame"),
    ))
  }
  return match destroyDecompressor(decompressor: rebuilt) {
    Ok(_) => Ok(byteModule.empty),
    Err(error) => Err(error),
  }
}

/// Abort a streaming Zstandard decompressor and release all native resources.
export function abortDecompress(decompressor: =ZstdDecompressor): void {
  match destroyDecompressor(decompressor: decompressor) {
    Ok(_) => void,
    Err(_) => void,
  }
  return void
}

/// One-shot Zstandard decompression with a mandatory output bound.
export function decompress(bytes: Bytes, maximumOutputBytes: Int): Result<Bytes, ZstdError> {
  return match startDecompress(maximumOutputBytes: maximumOutputBytes) {
    Err(error) => Err(error),
    Ok(=decompressor) => match pushDecompress(decompressor: decompressor, chunk: bytes) {
      ZstdDecompressFailed(error) => Err(error),
      ZstdDecompressedChunk(=nextDecompressor, head) => match finishDecompress(decompressor: nextDecompressor) {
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
