// POSIX HTTP transfer worker and its managed start/join owner.
//
// Every function reachable from a `thread callback` below is compiler-proved
// host-only. Values are imported scalar/pointer observations, all mutable
// memory belongs to the linear context owner retained by TransferTask, and no
// managed Uno value, allocation, panic, async operation, or unwind path can
// enter the worker thread.

import "uno:string"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "posix:clock" as clock
import { type RawDescriptor } from "posix:descriptor"
import "posix:stream" as stream
import { type =ReadStream, type =WriteStream } from "posix:stream"

extern "<stddef.h>" for posix {}
extern "<stdint.h>" for posix {}
extern "<poll.h>" for posix {}
extern "<arpa/inet.h>" for posix {}
extern "<dlfcn.h>" for posix {}
extern "<errno.h>" for posix {}
extern "<pthread.h>" for posix {}
extern "<signal.h>" for posix {}
extern "<stdlib.h>" for posix {}
extern "<string.h>" for posix {}
extern "<strings.h>" for posix {}
extern "<unistd.h>" for posix {}
extern "<time.h>" for posix {}

extern "<curl/curl.h>" for posix {
  type "int" as CInt(value: Int)
  type "long" as CLong(value: Int)
  type "int64_t" as HostI64(value: Int)
  type "curl_off_t" as CurlOffset(value: Int)
  type "CURLcode" as CurlCode(value: Int)
  type "CURLoption" as CurlOption(value: Int)
  type "CURLINFO" as CurlInfo(value: Int)
  type "size_t" as HostSize(value: Int)
  type "ssize_t" as HostSignedSize(value: Int)
  type "uint32_t" as HostU32(value: Int)
  type "unsigned char" as HostByte(value: Int)
  type "char" as HostChar(value: Int)
  type "time_t" as HostTime(value: Int)
  type "nfds_t" as HostDescriptorCount(value: Int)
  type "short" as HostShort(value: Int)
  type "void *" as VoidPointer
  type "void *" as DynamicSymbol
  type "CURL *" as CurlPointer
  type "struct curl_slist *" as CurlListPointer
  mutable view "char *" as CharView {
    get value as readChar(of: CharView): HostChar
    set value as writeChar(of: CharView, to: HostChar): void
    offset as charOffset(of: CharView, by: HostSize): CharView
  }

  mutable view "unsigned char *" as ByteView {
    interpret as byteView(of: VoidPointer): ByteView
    set value as writeByte(of: ByteView, to: HostByte): void
    offset as byteOffset(of: ByteView, by: HostSize): ByteView
  }

  mutable view "uint32_t *" as WordView {
    interpret as wordView(of: VoidPointer): WordView
    set value as writeWord(of: WordView, to: HostU32): void
  }

  mutable view "int64_t *" as I64View {
    get value as readI64(of: I64View): HostI64
  }

  mutable view "long *" as LongView {
    get value as readLong(of: LongView): CLong
  }

  mutable view "struct pollfd *" as PollView {
    get "revents" as pollReturned(of: PollView): HostShort
    set "fd" as setPollDescriptor(of: PollView, to: CInt): void
    set "events" as setPollEvents(of: PollView, to: HostShort): void
    set "revents" as clearPollReturned(of: PollView, to: HostShort): void
    offset as pollOffset(of: PollView, by: HostSize): PollView
  }

  view "struct timespec *" as TimespecView {
    get "tv_sec" as clockSeconds(of: TimespecView): HostTime
    get "tv_nsec" as clockNanoseconds(of: TimespecView): CLong
  }

  constant "NULL" as nullVoid: VoidPointer
  constant "NULL" as nullCurl: CurlPointer
  constant "NULL" as nullCurlList: CurlListPointer
  constant "NULL" as nullChar: CharView
  constant "LIBCURL_VERSION_NUM" as compiledCurlVersion: CInt


  mutable view "struct uno_http_transfer_context *" as TaskView {
    interpret as taskView(of: VoidPointer): TaskView
    get "body_descriptor" as bodyDescriptor(of: TaskView): CInt
    get "event_descriptor" as eventDescriptor(of: TaskView): CInt
    get "cancel_descriptor" as cancelDescriptor(of: TaskView): CInt

    get "easy" as easyHandle(of: TaskView): CurlPointer
    get "headers" as headers(of: TaskView): CurlListPointer
    get "proxy_headers" as proxyHeaders(of: TaskView): CurlListPointer
    get "easy_cleanup_symbol" as easyCleanupSymbol(of: TaskView): DynamicSymbol
    get "easy_setopt_symbol" as easySetoptSymbol(of: TaskView): DynamicSymbol
    get "easy_perform_symbol" as easyPerformSymbol(of: TaskView): DynamicSymbol
    get "easy_getinfo_symbol" as easyGetinfoSymbol(of: TaskView): DynamicSymbol
    get "list_free_symbol" as listFreeSymbol(of: TaskView): DynamicSymbol

    get "method" as method(of: TaskView): CharView
    get "url" as url(of: TaskView): CharView
    get "proxy_url" as proxyUrl(of: TaskView): CharView
    get "user_agent" as userAgent(of: TaskView): CharView
    get "ca_bundle" as caBundle(of: TaskView): CharView
    get "http_prefix" as httpPrefix(of: TaskView): CharView
    get "location_prefix" as locationPrefix(of: TaskView): CharView
    get "crlf" as crlf(of: TaskView): CharView
    get "lf" as lf(of: TaskView): CharView
    get "post" as post(of: TaskView): CharView
    get "empty" as emptyChars(of: TaskView): CharView

    get "response_headers" as responseHeaders(of: TaskView): ByteView
    get "event_kind" as eventKind(of: TaskView): ByteView
    get "event_word" as eventWord(of: TaskView): VoidPointer
    get "arithmetic" as arithmetic(of: TaskView): I64View
    get "status_output" as statusOutput(of: TaskView): LongView
    get "poll_items" as pollItems(of: TaskView): PollView
    get "clock_output" as clockOutput(of: TaskView): TimespecView

    get "content_length" as contentLength(of: TaskView): HostI64
    get "method_length" as methodLength(of: TaskView): HostSize
    get "deadline_nanoseconds" as deadlineNanoseconds(of: TaskView): HostI64
    get "timeout_milliseconds" as timeoutMilliseconds(of: TaskView): CLong
    get "maximum_request_bytes" as maximumRequestBytes(of: TaskView): HostSize
    get "maximum_response_bytes" as maximumResponseBytes(of: TaskView): HostSize
    get "maximum_response_header_bytes" as maximumResponseHeaderBytes(of: TaskView): HostSize
    get "maximum_redirects" as maximumRedirects(of: TaskView): CLong
    get "decompress_response" as decompressResponse(of: TaskView): CInt

    get "uploaded_bytes" as uploadedBytes(of: TaskView): HostSize
    get "downloaded_bytes" as downloadedBytes(of: TaskView): HostSize
    get "response_header_bytes" as responseHeaderBytes(of: TaskView): HostSize
    get "status" as responseStatus(of: TaskView): CLong
    get "curl_code" as curlCode(of: TaskView): CInt
    get "error_code" as errorCode(of: TaskView): CInt
    get "final_head_sent" as finalHeadSent(of: TaskView): CInt
    get "response_has_location" as responseHasLocation(of: TaskView): CInt
    get "suppress_response_body" as suppressResponseBody(of: TaskView): CInt
    get "body_close_error" as bodyCloseError(of: TaskView): CInt
    get "event_close_error" as eventCloseError(of: TaskView): CInt
    get "cancel_close_error" as cancelCloseError(of: TaskView): CInt

    set "uploaded_bytes" as setUploadedBytes(of: TaskView, to: HostSize): void
    set "downloaded_bytes" as setDownloadedBytes(of: TaskView, to: HostSize): void
    set "response_header_bytes" as setResponseHeaderBytes(of: TaskView, to: HostSize): void
    set "status" as setResponseStatus(of: TaskView, to: CLong): void
    set "curl_code" as setCurlCode(of: TaskView, to: CInt): void
    set "error_code" as setErrorCode(of: TaskView, to: CInt): void
    set "final_head_sent" as setFinalHeadSent(of: TaskView, to: CInt): void
    set "response_has_location" as setResponseHasLocation(of: TaskView, to: CInt): void
    set "suppress_response_body" as setSuppressResponseBody(of: TaskView, to: CInt): void
    set "body_close_error" as setBodyCloseError(of: TaskView, to: CInt): void
    set "event_close_error" as setEventCloseError(of: TaskView, to: CInt): void
    set "cancel_close_error" as setCancelCloseError(of: TaskView, to: CInt): void
  }

  storage "char" array as =CharStorage {
    zeroed as makeChars(capacity: Int): =CharStorage
    address as charsAddress(of: *CharStorage): CharView
    end as endChars(of: =CharStorage): void
  }

  storage "unsigned char" array as =ByteStorage {
    zeroed as makeBytes(capacity: Int): =ByteStorage
    address as bytesAddress(of: *ByteStorage): ByteView
    end as endBytes(of: =ByteStorage): void
  }

  storage "uint32_t" as =WordStorage {
    zeroed as makeWord(): =WordStorage
    address as wordAddress(of: *WordStorage): VoidPointer
    end as endWord(of: =WordStorage): void
  }

  storage "int64_t" as =I64Storage {
    zeroed as makeI64(): =I64Storage
    address as i64Address(of: *I64Storage): I64View
    end as endI64(of: =I64Storage): void
  }

  storage "long" as =LongStorage {
    zeroed as makeLong(): =LongStorage
    address as longAddress(of: *LongStorage): LongView
    end as endLong(of: =LongStorage): void
  }

  storage "struct pollfd[2]" as =PollStorage {
    zeroed as makePollStorage(): =PollStorage
    address as pollAddress(of: *PollStorage): PollView
    end as endPollStorage(of: =PollStorage): void
  }

  storage "struct timespec" as =TimespecStorage {
    zeroed as makeTimespec(): =TimespecStorage
    address as timespecAddress(of: *TimespecStorage): TimespecView
    end as endTimespec(of: =TimespecStorage): void
  }

  mutable view "sigset_t *" as MutableSignalSet {
    interpret as mutableSignalSet(of: VoidPointer): MutableSignalSet
  }

  view "const sigset_t *" as SignalSet {
    interpret as signalSet(of: VoidPointer): SignalSet
  }

  storage "sigset_t" as =SignalSetStorage {
    zeroed as makeSignalSetStorage(): =SignalSetStorage
    address as signalSetAddress(of: *SignalSetStorage): VoidPointer
    end as endSignalSetStorage(of: =SignalSetStorage): void
  }

  storage "struct uno_http_transfer_context" as =TaskStorage {
    layout {
      "body_descriptor": RawDescriptor,
      "event_descriptor": RawDescriptor,
      "cancel_descriptor": RawDescriptor,
      "easy": CurlPointer,
      "headers": CurlListPointer,
      "proxy_headers": CurlListPointer,
      "easy_cleanup_symbol": DynamicSymbol,
      "easy_setopt_symbol": DynamicSymbol,
      "easy_perform_symbol": DynamicSymbol,
      "easy_getinfo_symbol": DynamicSymbol,
      "list_free_symbol": DynamicSymbol,
      "method": CharView,
      "url": CharView,
      "proxy_url": CharView,
      "user_agent": CharView,
      "ca_bundle": CharView,
      "http_prefix": CharView,
      "location_prefix": CharView,
      "crlf": CharView,
      "lf": CharView,
      "post": CharView,
      "empty": CharView,
      "response_headers": ByteView,
      "event_kind": ByteView,
      "event_word": VoidPointer,
      "arithmetic": I64View,
      "status_output": LongView,
      "poll_items": PollView,
      "clock_output": TimespecView,
      "content_length": HostI64,
      "method_length": HostSize,
      "deadline_nanoseconds": HostI64,
      "timeout_milliseconds": CLong,
      "maximum_request_bytes": HostSize,
      "maximum_response_bytes": HostSize,
      "maximum_response_header_bytes": HostSize,
      "maximum_redirects": CLong,
      "decompress_response": CInt,
      "uploaded_bytes": HostSize,
      "downloaded_bytes": HostSize,
      "response_header_bytes": HostSize,
      "status": CLong,
      "curl_code": CInt,
      "error_code": CInt,
      "final_head_sent": CInt,
      "response_has_location": CInt,
      "suppress_response_body": CInt,
      "body_close_error": CInt,
      "event_close_error": CInt,
      "cancel_close_error": CInt,
    }
    zeroed as makeTaskStorage(): =TaskStorage
    address as taskAddress(of: *TaskStorage): VoidPointer
    set "body_descriptor" as initializeBodyDescriptor(of: *TaskStorage, to: RawDescriptor): void
    set "event_descriptor" as initializeEventDescriptor(of: *TaskStorage, to: RawDescriptor): void
    set "cancel_descriptor" as initializeCancelDescriptor(of: *TaskStorage, to: RawDescriptor): void
    set "easy" as storeEasy(of: *TaskStorage, to: CurlPointer): void
    set "headers" as initializeHeaders(of: *TaskStorage, to: CurlListPointer): void
    set "proxy_headers" as initializeProxyHeaders(of: *TaskStorage, to: CurlListPointer): void
    set "easy_cleanup_symbol" as initializeEasyCleanupSymbol(of: *TaskStorage, to: DynamicSymbol): void
    set "easy_setopt_symbol" as initializeEasySetoptSymbol(of: *TaskStorage, to: DynamicSymbol): void
    set "easy_perform_symbol" as initializeEasyPerformSymbol(of: *TaskStorage, to: DynamicSymbol): void
    set "easy_getinfo_symbol" as initializeEasyGetinfoSymbol(of: *TaskStorage, to: DynamicSymbol): void
    set "list_free_symbol" as initializeListFreeSymbol(of: *TaskStorage, to: DynamicSymbol): void
    set "method" as initializeMethod(of: *TaskStorage, to: CharView): void
    set "url" as initializeUrl(of: *TaskStorage, to: CharView): void
    set "proxy_url" as initializeProxyUrl(of: *TaskStorage, to: CharView): void
    set "user_agent" as initializeUserAgent(of: *TaskStorage, to: CharView): void
    set "ca_bundle" as initializeCaBundle(of: *TaskStorage, to: CharView): void
    set "http_prefix" as initializeHttpPrefix(of: *TaskStorage, to: CharView): void
    set "location_prefix" as initializeLocationPrefix(of: *TaskStorage, to: CharView): void
    set "crlf" as initializeCrlf(of: *TaskStorage, to: CharView): void
    set "lf" as initializeLf(of: *TaskStorage, to: CharView): void
    set "post" as initializePost(of: *TaskStorage, to: CharView): void
    set "empty" as initializeEmpty(of: *TaskStorage, to: CharView): void
    set "response_headers" as initializeResponseHeaders(of: *TaskStorage, to: ByteView): void
    set "event_kind" as initializeEventKind(of: *TaskStorage, to: ByteView): void
    set "event_word" as initializeEventWord(of: *TaskStorage, to: VoidPointer): void
    set "arithmetic" as initializeArithmetic(of: *TaskStorage, to: I64View): void
    set "status_output" as initializeStatusOutput(of: *TaskStorage, to: LongView): void
    set "poll_items" as initializePollItems(of: *TaskStorage, to: PollView): void
    set "clock_output" as initializeClockOutput(of: *TaskStorage, to: TimespecView): void
    set "content_length" as initializeContentLength(of: *TaskStorage, to: HostI64): void
    set "method_length" as initializeMethodLength(of: *TaskStorage, to: HostSize): void
    set "deadline_nanoseconds" as initializeDeadline(of: *TaskStorage, to: HostI64): void
    set "timeout_milliseconds" as initializeTimeout(of: *TaskStorage, to: CLong): void
    set "maximum_request_bytes" as initializeMaximumRequest(of: *TaskStorage, to: HostSize): void
    set "maximum_response_bytes" as initializeMaximumResponse(of: *TaskStorage, to: HostSize): void
    set "maximum_response_header_bytes" as initializeMaximumHeaders(of: *TaskStorage, to: HostSize): void
    set "maximum_redirects" as initializeMaximumRedirects(of: *TaskStorage, to: CLong): void
    set "decompress_response" as initializeDecompress(of: *TaskStorage, to: CInt): void
    get "body_close_error" as storedBodyCloseError(of: *TaskStorage): CInt
    get "event_close_error" as storedEventCloseError(of: *TaskStorage): CInt
    get "cancel_close_error" as storedCancelCloseError(of: *TaskStorage): CInt
    end as endTaskStorage(of: =TaskStorage): void
  }

  type "pthread_t" as ThreadIdentity
  type "const pthread_attr_t *" as ThreadAttributes
  type "void **" as ThreadOutputPointer
  constant "NULL" as defaultThreadAttributes: ThreadAttributes
  constant "NULL" as noThreadOutput: ThreadOutputPointer

  storage "pthread_t" as =ThreadStorage {
    zeroed as makeThreadStorage(): =ThreadStorage
    get value as createdThread(of: *ThreadStorage): ThreadIdentity
    end as endThreadStorage(of: =ThreadStorage): void
  }

  storage "int[2]" as =PipeStorage {
    zeroed as makePipeStorage(): =PipeStorage
    get 0 as pipeRead(of: *PipeStorage): RawDescriptor
    get 1 as pipeWrite(of: *PipeStorage): RawDescriptor
    end as endPipeStorage(of: =PipeStorage): void
  }

  type "void *" as DynamicLibrary
  type "char *" as DynamicError
  constant "NULL" as nullLibrary: DynamicLibrary
  constant "NULL" as nullSymbol: DynamicSymbol
  constant "NULL" as nullDynamicError: DynamicError
  constant "RTLD_NOW" as loadNow: CInt
  constant "RTLD_LOCAL" as loadLocal: CInt
  constant "CURL_GLOBAL_DEFAULT" as curlGlobalDefault: CInt
  constant "CURL_VERSION_THREADSAFE" as curlThreadSafeFeature: CInt

  type "CURLversion" as CurlVersion(value: Int)
  view "curl_version_info_data *" as CurlVersionView {
    get "version_num" as curlVersionNumber(of: CurlVersionView): HostU32
    get "features" as curlFeatures(of: CurlVersionView): CInt
  }
  constant "NULL" as curlVersionNull: CurlVersionView

  function "dlopen" as openLibrary(path: *String, mode: CInt): DynamicLibrary
  function "dlsym" as loadSymbol(library: DynamicLibrary, name: *String): DynamicSymbol
  function "dlerror" as loaderError(): DynamicError
  function "dlclose" as closeLibrary(library: DynamicLibrary): CInt

  function type "CURLcode (*)(long)" as =CurlGlobalInitFunction {
    symbol as curlGlobalInitFunction(of: DynamicSymbol): =CurlGlobalInitFunction
    call as callCurlGlobalInit(fn: *=CurlGlobalInitFunction, flags: CLong): CurlCode
    end as endCurlGlobalInit(fn: =CurlGlobalInitFunction): void
  }
  function type "void (*)(void)" as =CurlGlobalCleanupFunction {
    symbol as curlGlobalCleanupFunction(of: DynamicSymbol): =CurlGlobalCleanupFunction
    call as callCurlGlobalCleanup(fn: *=CurlGlobalCleanupFunction): void
    end as endCurlGlobalCleanup(fn: =CurlGlobalCleanupFunction): void
  }
  function type "CURL *(*)(void)" as =EasyInitFunction {
    symbol as easyInitFunction(of: DynamicSymbol): =EasyInitFunction
    call as callEasyInit(fn: *=EasyInitFunction): CurlPointer
    end as endEasyInit(fn: =EasyInitFunction): void
  }
  function type "curl_version_info_data *(*)(CURLversion)" as =CurlVersionInfoFunction {
    symbol as curlVersionInfoFunction(of: DynamicSymbol): =CurlVersionInfoFunction
    call as callCurlVersionInfo(fn: *=CurlVersionInfoFunction, age: CurlVersion): CurlVersionView
    end as endCurlVersionInfo(fn: =CurlVersionInfoFunction): void
  }
  function type "struct curl_slist *(*)(struct curl_slist *, const char *)" as =CurlListAppendFunction {
    symbol as curlListAppendFunction(of: DynamicSymbol): =CurlListAppendFunction
    call as callCurlListAppend(fn: *=CurlListAppendFunction, list: CurlListPointer, line: *String): CurlListPointer
    call as callCurlListAppendChars(fn: *=CurlListAppendFunction, list: CurlListPointer, line: CharView): CurlListPointer
    end as endCurlListAppend(fn: =CurlListAppendFunction): void
  }

  function "pipe" as makePipe(descriptors: *PipeStorage): CInt
  constant "F_GETFD" as getDescriptorFlags: CInt
  constant "F_SETFD" as setDescriptorFlags: CInt
  constant "FD_CLOEXEC" as closeOnExecFlag: CInt
  constant "F_GETFL" as getStatusFlags: CInt
  constant "F_SETFL" as setStatusFlags: CInt
  constant "O_NONBLOCK" as nonblockingFlag: CInt
  variadic function "fcntl" as getFlags(
    descriptor: RawDescriptor,
    command: CInt,
  ): CInt
  variadic function "fcntl" as setFlags(
    descriptor: RawDescriptor,
    command: CInt,
    flags: CInt,
  ): CInt
  function "close" as closeDescriptor(descriptor: RawDescriptor): CInt
  function "pthread_create" as createThread(
    thread: *ThreadStorage,
    attributes: ThreadAttributes,
    start: WorkerCallback,
    context: VoidPointer,
  ): CInt
  function "pthread_join" as joinThread(
    thread: ThreadIdentity,
    output: ThreadOutputPointer,
  ): CInt
  constant "SIGPIPE" as brokenPipeSignal: CInt
  constant "SIG_BLOCK" as blockSignals: CInt
  constant "SIG_SETMASK" as replaceSignalMask: CInt
  constant "NULL" as noSignalSet: MutableSignalSet
  function "sigemptyset" as emptySignalSet(set: MutableSignalSet): CInt
  function "sigaddset" as addSignal(set: MutableSignalSet, signal: CInt): CInt
  function "pthread_sigmask" as changeSignalMask(
    operation: CInt,
    set: SignalSet,
    previous: MutableSignalSet,
  ): CInt

  function "memcpy" as copyStringToChars(
    destination: CharView,
    source: *String,
    length: HostSize,
  ): CharView
  function "strchr" as findChar(contents: CharView, byte: CInt): CharView

  function type "size_t (*)(char *, size_t, size_t, void *)" as CurlReadCallback {
    call as callReadCallback(fn: CurlReadCallback, destination: CharView, size: HostSize, count: HostSize, context: VoidPointer): HostSize
  }
  function type "size_t (*)(char *, size_t, size_t, void *)" as CurlWriteCallback {
    call as callWriteCallback(fn: CurlWriteCallback, contents: CharView, size: HostSize, count: HostSize, context: VoidPointer): HostSize
  }
  function type "int (*)(void *, curl_off_t, curl_off_t, curl_off_t, curl_off_t)" as CurlProgressCallback {
    call as callProgressCallback(fn: CurlProgressCallback, context: VoidPointer, downloadTotal: CurlOffset, downloadNow: CurlOffset, uploadTotal: CurlOffset, uploadNow: CurlOffset): CInt
  }
  function type "void *(*)(void *)" as WorkerCallback {
    call as callWorkerCallback(fn: WorkerCallback, context: VoidPointer): VoidPointer
  }

  function type "void (*)(CURL *)" as =EasyCleanupFunction {
    symbol as easyCleanupFunction(of: DynamicSymbol): =EasyCleanupFunction
    call as callEasyCleanup(fn: *=EasyCleanupFunction, easy: CurlPointer): void
    end as endEasyCleanup(fn: =EasyCleanupFunction): void
  }

  function type "CURLcode (*)(CURL *, CURLoption, ...)" as =EasySetoptFunction {
    symbol as easySetoptFunction(of: DynamicSymbol): =EasySetoptFunction
    call as setoptLong(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CLong): CurlCode
    call as setoptOffset(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CurlOffset): CurlCode
    call as setoptChars(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CharView): CurlCode
    call as setoptList(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CurlListPointer): CurlCode
    call as setoptTask(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: TaskView): CurlCode
    call as setoptReadCallback(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CurlReadCallback): CurlCode
    call as setoptWriteCallback(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CurlWriteCallback): CurlCode
    call as setoptProgressCallback(fn: *=EasySetoptFunction, easy: CurlPointer, option: CurlOption, value: CurlProgressCallback): CurlCode
    end as endEasySetopt(fn: =EasySetoptFunction): void
  }

  function type "CURLcode (*)(CURL *)" as =EasyPerformFunction {
    symbol as easyPerformFunction(of: DynamicSymbol): =EasyPerformFunction
    call as callEasyPerform(fn: *=EasyPerformFunction, easy: CurlPointer): CurlCode
    end as endEasyPerform(fn: =EasyPerformFunction): void
  }

  function type "CURLcode (*)(CURL *, CURLINFO, ...)" as =EasyGetinfoFunction {
    symbol as easyGetinfoFunction(of: DynamicSymbol): =EasyGetinfoFunction
    call as getResponseCode(fn: *=EasyGetinfoFunction, easy: CurlPointer, info: CurlInfo, output: LongView): CurlCode
    end as endEasyGetinfo(fn: =EasyGetinfoFunction): void
  }

  function type "void (*)(struct curl_slist *)" as =CurlListFreeFunction {
    symbol as curlListFreeFunction(of: DynamicSymbol): =CurlListFreeFunction
    call as callCurlListFree(fn: *=CurlListFreeFunction, list: CurlListPointer): void
    end as endCurlListFree(fn: =CurlListFreeFunction): void
  }

  constant "POLLIN" as pollReadable: CInt
  constant "POLLOUT" as pollWritable: CInt
  constant "CLOCK_MONOTONIC" as monotonicClock: CInt
  constant "EINTR" as interrupted: CInt
  constant "EAGAIN" as again: CInt
  constant "EWOULDBLOCK" as wouldBlock: CInt

  constant "CURL_READFUNC_ABORT" as readAbort: CInt

  constant "CURLOPT_WRITEDATA" as optionWriteData: CInt
  constant "CURLOPT_URL" as optionUrl: CInt
  constant "CURLOPT_PROXY" as optionProxy: CInt
  constant "CURLOPT_READDATA" as optionReadData: CInt
  constant "CURLOPT_USERAGENT" as optionUserAgent: CInt
  constant "CURLOPT_HTTPHEADER" as optionHttpHeader: CInt
  constant "CURLOPT_PROXYHEADER" as optionProxyHeader: CInt
  constant "CURLOPT_HEADERDATA" as optionHeaderData: CInt
  constant "CURLOPT_CUSTOMREQUEST" as optionCustomRequest: CInt
  constant "CURLOPT_XFERINFODATA" as optionProgressData: CInt
  constant "CURLOPT_ACCEPT_ENCODING" as optionAcceptEncoding: CInt
  constant "CURLOPT_NOPROXY" as optionNoProxy: CInt
  constant "CURLOPT_FOLLOWLOCATION" as optionFollowLocation: CInt
  constant "CURLOPT_HTTPPROXYTUNNEL" as optionHttpProxyTunnel: CInt
  constant "CURLOPT_NOPROGRESS" as optionNoProgress: CInt
  constant "CURLOPT_MAXREDIRS" as optionMaximumRedirects: CInt
  constant "CURLOPT_SSL_VERIFYPEER" as optionVerifyPeer: CInt
  constant "CURLOPT_SSL_VERIFYHOST" as optionVerifyHost: CInt
  constant "CURLOPT_CAINFO" as optionCaInfo: CInt
  constant "CURLOPT_NOSIGNAL" as optionNoSignal: CInt
  constant "CURLOPT_TIMEOUT_MS" as optionTimeoutMilliseconds: CInt
  constant "CURLOPT_CONNECTTIMEOUT_MS" as optionConnectTimeoutMilliseconds: CInt
  constant "CURLOPT_PROTOCOLS" as optionProtocols: CInt
  constant "CURLOPT_REDIR_PROTOCOLS" as optionRedirectProtocols: CInt
  constant "CURLOPT_WRITEFUNCTION" as optionWriteFunction: CInt
  constant "CURLOPT_READFUNCTION" as optionReadFunction: CInt
  constant "CURLOPT_HEADERFUNCTION" as optionHeaderFunction: CInt
  constant "CURLOPT_XFERINFOFUNCTION" as optionProgressFunction: CInt
  constant "CURLOPT_UPLOAD" as optionUpload: CInt
  constant "CURLOPT_INFILESIZE_LARGE" as optionInputSizeLarge: CInt
  constant "CURLINFO_RESPONSE_CODE" as responseCodeInfo: CInt
  constant "(long)CURLPROTO_HTTPS" as httpsProtocol: CLong

  variable "errno" as hostErrno: CInt

  function "read" as hostRead(descriptor: CInt, destination: CharView, capacity: HostSize): HostSignedSize
  function "write" as hostWrite(descriptor: CInt, source: ByteView, length: HostSize): HostSignedSize
  function "write" as hostWriteChars(descriptor: CInt, source: CharView, length: HostSize): HostSignedSize
  function "close" as hostClose(descriptor: CInt): CInt
  function "poll" as hostPoll(items: PollView, count: HostDescriptorCount, milliseconds: CInt): CInt
  function "clock_gettime" as hostClock(clock: CInt, output: TimespecView): CInt
  function "memcmp" as hostCompareChars(left: CharView, right: CharView, length: HostSize): CInt
  function "strncasecmp" as hostCompareCase(left: CharView, right: CharView, length: HostSize): CInt
  function "memcpy" as hostCopy(destination: ByteView, source: ByteView, length: HostSize): ByteView
  function "memcpy" as hostCopyChars(destination: ByteView, source: CharView, length: HostSize): ByteView
  macro function "htonl" as hostNetworkWord(value: HostU32): HostU32

  variadic function "__builtin_add_overflow" as hostAdd(
    left: HostI64,
    right: HostI64,
    output: I64View,
  ): CInt
  variadic function "__builtin_sub_overflow" as hostSubtract(
    left: HostI64,
    right: HostI64,
    output: I64View,
  ): CInt
  variadic function "__builtin_mul_overflow" as hostMultiply(
    left: HostI64,
    right: HostI64,
    output: I64View,
  ): CInt

  thread callback CurlReadCallback as curlReadCallback implements transferReadCallback
  thread callback CurlWriteCallback as curlWriteCallback implements transferWriteCallback
  thread callback CurlWriteCallback as curlHeaderCallback implements transferHeaderCallback
  thread callback CurlProgressCallback as curlProgressCallback implements transferProgressCallback
  thread callback WorkerCallback as transferWorkerCallback implements transferWorker

}

function arithmeticResult(task: TaskView): HostI64 {
  return readI64(of: arithmetic(of: task))
}

function abortRead(): HostSize {
  return HostSize(value: readAbort.value)
}

// The worker protocol is Uno-owned. These numbers are transmitted in the
// fixed error event and decoded by `failureMessage`; C defines no policy.
function cancelledError(): CInt { return CInt(value: 1) }
function timeoutError(): CInt { return CInt(value: 2) }
function pipeError(): CInt { return CInt(value: 3) }
function requestEofError(): CInt { return CInt(value: 4) }
function requestBoundError(): CInt { return CInt(value: 5) }
function responseBoundError(): CInt { return CInt(value: 6) }
function headerBoundError(): CInt { return CInt(value: 7) }
function invalidHeadError(): CInt { return CInt(value: 8) }
function curlError(): CInt { return CInt(value: 10) }
function arithmeticError(): CInt { return CInt(value: 11) }

function addHost(task: TaskView, left: Int, right: Int): HostI64 {
  let overflow = hostAdd(
    left: HostI64(value: left),
    right: HostI64(value: right),
    output: arithmetic(of: task),
  )
  if (overflow.value != 0) {
    setErrorCode(of: task, to: arithmeticError())
    return HostI64(value: 0)
  }
  return arithmeticResult(task: task)
}

function subtractHost(task: TaskView, left: Int, right: Int): HostI64 {
  let overflow = hostSubtract(
    left: HostI64(value: left),
    right: HostI64(value: right),
    output: arithmetic(of: task),
  )
  if (overflow.value != 0) {
    setErrorCode(of: task, to: arithmeticError())
    return HostI64(value: 0)
  }
  return arithmeticResult(task: task)
}

function multiplyHost(task: TaskView, left: Int, right: Int): HostI64 {
  let overflow = hostMultiply(
    left: HostI64(value: left),
    right: HostI64(value: right),
    output: arithmetic(of: task),
  )
  if (overflow.value != 0) {
    setErrorCode(of: task, to: arithmeticError())
    return HostI64(value: 0)
  }
  return arithmeticResult(task: task)
}

function nowNanoseconds(task: TaskView): HostI64 {
  let status = hostClock(clock: monotonicClock, output: clockOutput(of: task))
  if (status.value != 0) {
    setErrorCode(of: task, to: timeoutError())
    return HostI64(value: 0)
  }
  let seconds = clockSeconds(of: clockOutput(of: task)).value
  let nanoseconds = clockNanoseconds(of: clockOutput(of: task)).value
  if (nanoseconds < 0 || nanoseconds >= 1000000000) {
    setErrorCode(of: task, to: arithmeticError())
    return HostI64(value: 0)
  }
  let whole = multiplyHost(task: task, left: seconds, right: 1000000000)
  if (errorCode(of: task).value != 0) {
    return HostI64(value: 0)
  }
  return addHost(task: task, left: whole.value, right: nanoseconds)
}

function transferExpired(task: TaskView): CInt {
  let now = nowNanoseconds(task: task)
  if (errorCode(of: task).value != 0) {
    return CInt(value: 1)
  }
  if (now.value >= deadlineNanoseconds(of: task).value) {
    setErrorCode(of: task, to: timeoutError())
    return CInt(value: 1)
  }
  return CInt(value: 0)
}

function configurePollItem(
  item: PollView,
  descriptor: CInt,
  events: HostShort,
): void {
  setPollDescriptor(of: item, to: descriptor)
  setPollEvents(of: item, to: events)
  clearPollReturned(of: item, to: HostShort(value: 0))
  return void
}

// Returns 1 only when the requested descriptor has an event. Every other
// outcome records an explicit task error (including cancellation).
function waitForDescriptor(task: TaskView, descriptor: CInt, events: HostShort): CInt {
  if (transferExpired(task: task).value != 0) {
    return CInt(value: 0)
  }
  let first = pollItems(of: task)
  let second = pollOffset(of: first, by: HostSize(value: 1))
  configurePollItem(item: first, descriptor: descriptor, events: events)
  configurePollItem(
    item: second,
    descriptor: cancelDescriptor(of: task),
    events: HostShort(value: pollReadable.value),
  )
  let status = hostPoll(
    items: first,
    count: HostDescriptorCount(value: 2),
    milliseconds: CInt(value: 100),
  )
  let code = hostErrno.value
  if (status.value < 0) {
    if (code == interrupted.value) {
      return waitForDescriptor(task: task, descriptor: descriptor, events: events)
    }
    setErrorCode(of: task, to: pipeError())
    return CInt(value: 0)
  }
  if (status.value == 0) {
    return waitForDescriptor(task: task, descriptor: descriptor, events: events)
  }
  if (pollReturned(of: second).value != 0) {
    setErrorCode(of: task, to: cancelledError())
    return CInt(value: 0)
  }
  if (pollReturned(of: first).value == 0) {
    setErrorCode(of: task, to: pipeError())
    return CInt(value: 0)
  }
  return CInt(value: 1)
}

function cancelledNow(task: TaskView): CInt {
  let item = pollItems(of: task)
  configurePollItem(
    item: item,
    descriptor: cancelDescriptor(of: task),
    events: HostShort(value: pollReadable.value),
  )
  let status = hostPoll(
    items: item,
    count: HostDescriptorCount(value: 1),
    milliseconds: CInt(value: 0),
  )
  if (status.value > 0 && pollReturned(of: item).value != 0) {
    setErrorCode(of: task, to: cancelledError())
    return CInt(value: 1)
  }
  if (status.value < 0 && hostErrno.value != interrupted.value) {
    setErrorCode(of: task, to: pipeError())
    return CInt(value: 1)
  }
  return CInt(value: 0)
}

function writeBytes(task: TaskView, source: ByteView, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  if (length < 0) {
    setErrorCode(of: task, to: arithmeticError())
    return CInt(value: 0)
  }
  let chunk = if (length > 512) { produce 512 } else { produce length }
  let written = hostWrite(
    descriptor: eventDescriptor(of: task),
    source: source,
    length: HostSize(value: chunk),
  )
  let code = hostErrno.value
  if (written.value > 0 && written.value <= chunk) {
    let remaining = subtractHost(task: task, left: length, right: written.value)
    if (errorCode(of: task).value != 0) {
      return CInt(value: 0)
    }
    return writeBytes(
      task: task,
      source: byteOffset(of: source, by: HostSize(value: written.value)),
      length: remaining.value,
    )
  }
  if (written.value < 0 && code == interrupted.value) {
    return writeBytes(task: task, source: source, length: length)
  }
  if (written.value < 0 && (code == again.value || code == wouldBlock.value)) {
    if (waitForDescriptor(
      task: task,
      descriptor: eventDescriptor(of: task),
      events: HostShort(value: pollWritable.value),
    ).value != 0) {
      return writeBytes(task: task, source: source, length: length)
    }
    return CInt(value: 0)
  }
  if (errorCode(of: task).value == 0) {
    setErrorCode(of: task, to: pipeError())
  }
  return CInt(value: 0)
}

function writeChars(task: TaskView, source: CharView, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  if (length < 0) {
    setErrorCode(of: task, to: arithmeticError())
    return CInt(value: 0)
  }
  let chunk = if (length > 512) { produce 512 } else { produce length }
  let written = hostWriteChars(
    descriptor: eventDescriptor(of: task),
    source: source,
    length: HostSize(value: chunk),
  )
  let code = hostErrno.value
  if (written.value > 0 && written.value <= chunk) {
    let remaining = subtractHost(task: task, left: length, right: written.value)
    if (errorCode(of: task).value != 0) {
      return CInt(value: 0)
    }
    return writeChars(
      task: task,
      source: charOffset(of: source, by: HostSize(value: written.value)),
      length: remaining.value,
    )
  }
  if (written.value < 0 && code == interrupted.value) {
    return writeChars(task: task, source: source, length: length)
  }
  if (written.value < 0 && (code == again.value || code == wouldBlock.value)) {
    if (waitForDescriptor(
      task: task,
      descriptor: eventDescriptor(of: task),
      events: HostShort(value: pollWritable.value),
    ).value != 0) {
      return writeChars(task: task, source: source, length: length)
    }
    return CInt(value: 0)
  }
  if (errorCode(of: task).value == 0) {
    setErrorCode(of: task, to: pipeError())
  }
  return CInt(value: 0)
}

function writeEventWord(task: TaskView, value: Int): CInt {
  if (value < 0 || value > 4294967295) {
    setErrorCode(of: task, to: arithmeticError())
    return CInt(value: 0)
  }
  let raw = eventWord(of: task)
  writeWord(
    of: wordView(of: raw),
    to: hostNetworkWord(value: HostU32(value: value)),
  )
  return writeBytes(task: task, source: byteView(of: raw), length: 4)
}

function beginEvent(task: TaskView, kind: HostByte, length: Int): CInt {
  writeByte(of: eventKind(of: task), to: kind)
  if (writeBytes(task: task, source: eventKind(of: task), length: 1).value == 0) {
    return CInt(value: 0)
  }
  return writeEventWord(task: task, value: length)
}

function sendResponseHead(task: TaskView): CInt {
  if (finalHeadSent(of: task).value != 0) {
    return CInt(value: 1)
  }
  let status = responseStatus(of: task).value
  let headerBytes = responseHeaderBytes(of: task).value
  if (status < 100 || status > 999 || headerBytes > 4294967291) {
    setErrorCode(of: task, to: invalidHeadError())
    return CInt(value: 0)
  }
  let total = addHost(task: task, left: headerBytes, right: 4)
  if (errorCode(of: task).value != 0 || beginEvent(
    task: task,
    kind: HostByte(value: 1),
    length: total.value,
  ).value == 0) {
    return CInt(value: 0)
  }
  if (writeEventWord(task: task, value: status).value == 0
    || writeBytes(
      task: task,
      source: responseHeaders(of: task),
      length: headerBytes,
    ).value == 0) {
    return CInt(value: 0)
  }
  setFinalHeadSent(of: task, to: CInt(value: 1))
  return CInt(value: 1)
}

function sendDone(task: TaskView): CInt {
  if (beginEvent(task: task, kind: HostByte(value: 3), length: 12).value == 0
    || writeEventWord(task: task, value: responseStatus(of: task).value).value == 0
    || writeEventWord(task: task, value: uploadedBytes(of: task).value).value == 0
    || writeEventWord(task: task, value: downloadedBytes(of: task).value).value == 0) {
    return CInt(value: 0)
  }
  return CInt(value: 1)
}

function sendFailure(task: TaskView): CInt {
  let rawCurlCode = curlCode(of: task).value
  let wireCurlCode = if (rawCurlCode < 0) {
    let widened = addHost(task: task, left: rawCurlCode, right: 4294967296)
    produce widened.value
  } else {
    produce rawCurlCode
  }
  if (beginEvent(task: task, kind: HostByte(value: 4), length: 8).value == 0
    || writeEventWord(task: task, value: errorCode(of: task).value).value == 0
    || writeEventWord(task: task, value: wireCurlCode).value == 0) {
    return CInt(value: 0)
  }
  return CInt(value: 1)
}

function readRequestBody(task: TaskView, destination: CharView, capacity: Int): HostSignedSize {
  if (cancelledNow(task: task).value != 0) {
    return HostSignedSize(value: -1)
  }
  let received = hostRead(
    descriptor: bodyDescriptor(of: task),
    destination: destination,
    capacity: HostSize(value: capacity),
  )
  let code = hostErrno.value
  if (received.value >= 0) {
    return received
  }
  if (code == interrupted.value) {
    return readRequestBody(task: task, destination: destination, capacity: capacity)
  }
  if (code == again.value || code == wouldBlock.value) {
    if (waitForDescriptor(
      task: task,
      descriptor: bodyDescriptor(of: task),
      events: HostShort(value: pollReadable.value),
    ).value != 0) {
      return readRequestBody(task: task, destination: destination, capacity: capacity)
    }
    return HostSignedSize(value: -1)
  }
  setErrorCode(of: task, to: pipeError())
  return HostSignedSize(value: -1)
}

function transferReadCallbackTask(
  destination: CharView,
  size: HostSize,
  count: HostSize,
  context: TaskView,
): HostSize {
  if (size.value < 0 || count.value < 0) {
    setErrorCode(of: context, to: arithmeticError())
    return abortRead()
  }
  let multiplied = multiplyHost(task: context, left: size.value, right: count.value)
  if (errorCode(of: context).value != 0) {
    return abortRead()
  }
  let requested = multiplied.value
  if (requested == 0) {
    return HostSize(value: 0)
  }
  let declared = contentLength(of: context).value
  let uploaded = uploadedBytes(of: context).value
  let maximum = maximumRequestBytes(of: context).value
  if (uploaded < 0 || maximum < uploaded) {
    setErrorCode(of: context, to: requestBoundError())
    return abortRead()
  }
  let available = subtractHost(task: context, left: maximum, right: uploaded)
  if (errorCode(of: context).value != 0) {
    return abortRead()
  }
  if (declared >= 0) {
    if (uploaded == declared) {
      return HostSize(value: 0)
    }
    let remaining = subtractHost(task: context, left: declared, right: uploaded)
    if (errorCode(of: context).value != 0 || remaining.value <= 0) {
      return abortRead()
    }
    let capacity = if (requested > remaining.value) {
      produce remaining.value
    } else {
      produce requested
    }
    return transferReadWithinCapacity(
      destination: destination,
      context: context,
      capacity: capacity,
      available: available.value,
      declared: declared,
      uploaded: uploaded,
    )
  }
  // Unknown-length bodies need one bounded look-ahead byte to distinguish
  // exact-bound EOF from an over-bound stream. Never drain an arbitrary
  // libcurl callback capacity after the configured bound is reached.
  let detectionCapacity = addHost(
    task: context,
    left: available.value,
    right: 1,
  )
  if (errorCode(of: context).value != 0) {
    return abortRead()
  }
  let capacity = if (requested > detectionCapacity.value) {
    produce detectionCapacity.value
  } else {
    produce requested
  }
  return transferReadWithinCapacity(
    destination: destination,
    context: context,
    capacity: capacity,
    available: available.value,
    declared: declared,
    uploaded: uploaded,
  )
}

function transferReadWithinCapacity(
  destination: CharView,
  context: TaskView,
  capacity: Int,
  available: Int,
  declared: Int,
  uploaded: Int,
): HostSize {
  let received = readRequestBody(
    task: context,
    destination: destination,
    capacity: capacity,
  )
  if (received.value < 0) {
    return abortRead()
  }
  if (received.value == 0) {
    if (declared >= 0 && uploaded != declared) {
      setErrorCode(of: context, to: requestEofError())
      return abortRead()
    }
    return HostSize(value: 0)
  }
  if (errorCode(of: context).value != 0 || received.value > available) {
    setErrorCode(of: context, to: requestBoundError())
    return abortRead()
  }
  let next = addHost(task: context, left: uploaded, right: received.value)
  if (errorCode(of: context).value != 0) {
    return abortRead()
  }
  setUploadedBytes(of: context, to: HostSize(value: next.value))
  return HostSize(value: received.value)
}

function redirectStatus(status: Int): CInt {
  if (status == 300 || status == 301 || status == 302 || status == 303
    || status == 307 || status == 308) {
    return CInt(value: 1)
  }
  return CInt(value: 0)
}

function parseResponseStatus(
  task: TaskView,
  cursor: CharView,
  remaining: Int,
): CInt {
  if (remaining <= 0) {
    setErrorCode(of: task, to: invalidHeadError())
    return CInt(value: 0)
  }
  if (readChar(of: cursor).value != 32) {
    let nextRemaining = subtractHost(task: task, left: remaining, right: 1)
    if (errorCode(of: task).value != 0) {
      return CInt(value: 0)
    }
    return parseResponseStatus(
      task: task,
      cursor: charOffset(of: cursor, by: HostSize(value: 1)),
      remaining: nextRemaining.value,
    )
  }
  // A three-digit status plus at least one following byte must remain inside
  // the callback's declared slice before any pointer is advanced.
  if (remaining < 4) {
    setErrorCode(of: task, to: invalidHeadError())
    return CInt(value: 0)
  }
  let first = readChar(of: charOffset(of: cursor, by: HostSize(value: 1))).value
  let second = readChar(of: charOffset(of: cursor, by: HostSize(value: 2))).value
  let third = readChar(of: charOffset(of: cursor, by: HostSize(value: 3))).value
  if (first < 48 || first > 57 || second < 48 || second > 57
    || third < 48 || third > 57) {
    setErrorCode(of: task, to: invalidHeadError())
    return CInt(value: 0)
  }
  let firstDigit = subtractHost(task: task, left: first, right: 48)
  let secondDigit = subtractHost(task: task, left: second, right: 48)
  let thirdDigit = subtractHost(task: task, left: third, right: 48)
  let hundreds = multiplyHost(task: task, left: firstDigit.value, right: 100)
  let tens = multiplyHost(task: task, left: secondDigit.value, right: 10)
  let prefix = addHost(task: task, left: hundreds.value, right: tens.value)
  let status = addHost(task: task, left: prefix.value, right: thirdDigit.value)
  if (errorCode(of: task).value != 0) {
    return CInt(value: 0)
  }
  setResponseStatus(of: task, to: CLong(value: status.value))
  return CInt(value: 1)
}

function transferHeaderCallbackTask(
  contents: CharView,
  size: HostSize,
  count: HostSize,
  context: TaskView,
): HostSize {
  if (size.value < 0 || count.value < 0) {
    setErrorCode(of: context, to: arithmeticError())
    return HostSize(value: 0)
  }
  let multiplied = multiplyHost(task: context, left: size.value, right: count.value)
  if (errorCode(of: context).value != 0) {
    return HostSize(value: 0)
  }
  let length = multiplied.value
  if (length >= 5 && hostCompareChars(
    left: contents,
    right: httpPrefix(of: context),
    length: HostSize(value: 5),
  ).value == 0) {
    if (parseResponseStatus(
      task: context,
      cursor: contents,
      remaining: length,
    ).value == 0) {
      return HostSize(value: 0)
    }
    setResponseHeaderBytes(of: context, to: HostSize(value: 0))
    setResponseHasLocation(of: context, to: CInt(value: 0))
    setSuppressResponseBody(of: context, to: CInt(value: 0))
    return HostSize(value: length)
  }
  let blank = (length == 2 && hostCompareChars(
    left: contents,
    right: crlf(of: context),
    length: HostSize(value: 2),
  ).value == 0) || (length == 1 && hostCompareChars(
    left: contents,
    right: lf(of: context),
    length: HostSize(value: 1),
  ).value == 0)
  if (blank) {
    let status = responseStatus(of: context).value
    if (status >= 100 && status < 200) {
      setResponseHeaderBytes(of: context, to: HostSize(value: 0))
      setResponseStatus(of: context, to: CLong(value: 0))
      return HostSize(value: length)
    }
    if (maximumRedirects(of: context).value > 0
      && responseHasLocation(of: context).value != 0
      && redirectStatus(status: status).value != 0) {
      setSuppressResponseBody(of: context, to: CInt(value: 1))
    } else {
      setSuppressResponseBody(of: context, to: CInt(value: 0))
    }
    return HostSize(value: length)
  }
  if (length >= 9 && hostCompareCase(
    left: contents,
    right: locationPrefix(of: context),
    length: HostSize(value: 9),
  ).value == 0) {
    setResponseHasLocation(of: context, to: CInt(value: 1))
  }
  let current = responseHeaderBytes(of: context).value
  let maximum = maximumResponseHeaderBytes(of: context).value
  if (current < 0 || maximum < current) {
    setErrorCode(of: context, to: headerBoundError())
    return HostSize(value: 0)
  }
  let available = subtractHost(task: context, left: maximum, right: current)
  if (errorCode(of: context).value != 0 || length > available.value) {
    setErrorCode(of: context, to: headerBoundError())
    return HostSize(value: 0)
  }
  let destination = byteOffset(
    of: responseHeaders(of: context),
    by: HostSize(value: current),
  )
  let copied = hostCopyChars(
    destination: destination,
    source: contents,
    length: HostSize(value: length),
  )
  if (copied != destination) {
    setErrorCode(of: context, to: pipeError())
    return HostSize(value: 0)
  }
  let next = addHost(task: context, left: current, right: length)
  if (errorCode(of: context).value != 0) {
    return HostSize(value: 0)
  }
  setResponseHeaderBytes(of: context, to: HostSize(value: next.value))
  return HostSize(value: length)
}

function transferWriteCallbackTask(
  contents: CharView,
  size: HostSize,
  count: HostSize,
  context: TaskView,
): HostSize {
  if (size.value < 0 || count.value < 0) {
    setErrorCode(of: context, to: arithmeticError())
    return HostSize(value: 0)
  }
  let multiplied = multiplyHost(task: context, left: size.value, right: count.value)
  if (errorCode(of: context).value != 0) {
    return HostSize(value: 0)
  }
  let length = multiplied.value
  if (suppressResponseBody(of: context).value != 0) {
    return HostSize(value: length)
  }
  let downloaded = downloadedBytes(of: context).value
  let maximum = maximumResponseBytes(of: context).value
  if (downloaded < 0 || maximum < downloaded) {
    setErrorCode(of: context, to: responseBoundError())
    return HostSize(value: 0)
  }
  let available = subtractHost(task: context, left: maximum, right: downloaded)
  if (errorCode(of: context).value != 0 || length > available.value) {
    setErrorCode(of: context, to: responseBoundError())
    return HostSize(value: 0)
  }
  if (sendResponseHead(task: context).value == 0
    || beginEvent(task: context, kind: HostByte(value: 2), length: length).value == 0
    || writeChars(task: context, source: contents, length: length).value == 0) {
    return HostSize(value: 0)
  }
  let next = addHost(task: context, left: downloaded, right: length)
  if (errorCode(of: context).value != 0) {
    return HostSize(value: 0)
  }
  setDownloadedBytes(of: context, to: HostSize(value: next.value))
  return HostSize(value: length)
}

function transferProgressCallbackTask(
  context: TaskView,
  downloadTotal: CurlOffset,
  downloadNow: CurlOffset,
  uploadTotal: CurlOffset,
  uploadNow: CurlOffset,
): CInt {
  let observationsValid = downloadTotal.value == downloadTotal.value
    && downloadNow.value == downloadNow.value
    && uploadTotal.value == uploadTotal.value
    && uploadNow.value == uploadNow.value
  if (!observationsValid || cancelledNow(task: context).value != 0
    || transferExpired(task: context).value != 0) {
    return CInt(value: 1)
  }
  return CInt(value: 0)
}

function setLongOption(task: TaskView, option: CInt, value: CLong): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptLong(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: value,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setOffsetOption(task: TaskView, option: CInt, value: CurlOffset): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptOffset(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: value,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setCharsOption(task: TaskView, option: CInt, value: CharView): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptChars(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: value,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setListOption(task: TaskView, option: CInt, value: CurlListPointer): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptList(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: value,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setTaskOption(task: TaskView, option: CInt): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptTask(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: task,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setReadCallbackOption(task: TaskView, option: CInt): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptReadCallback(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: curlReadCallback,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setBodyWriteCallbackOption(task: TaskView, option: CInt): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptWriteCallback(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: curlWriteCallback,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setHeaderWriteCallbackOption(task: TaskView, option: CInt): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptWriteCallback(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: curlHeaderCallback,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function setProgressCallbackOption(task: TaskView, option: CInt): CInt {
  let =fn = easySetoptFunction(of: easySetoptSymbol(of: task))
  let status = setoptProgressCallback(
    fn: *fn,
    easy: easyHandle(of: task),
    option: CurlOption(value: option.value),
    value: curlProgressCallback,
  )
  endEasySetopt(fn: fn)
  return CInt(value: status.value)
}

function configureTransfer(task: TaskView): CInt {
  if (setCharsOption(task: task, option: optionUrl, value: url(of: task)).value != 0
    || setCharsOption(task: task, option: optionCustomRequest, value: method(of: task)).value != 0
    || setListOption(task: task, option: optionHttpHeader, value: headers(of: task)).value != 0
    || setLongOption(task: task, option: optionTimeoutMilliseconds, value: timeoutMilliseconds(of: task)).value != 0
    || setLongOption(task: task, option: optionConnectTimeoutMilliseconds, value: timeoutMilliseconds(of: task)).value != 0
    || setLongOption(task: task, option: optionFollowLocation, value: CLong(value: if (maximumRedirects(of: task).value > 0) { produce 1 } else { produce 0 })).value != 0
    || setLongOption(task: task, option: optionMaximumRedirects, value: maximumRedirects(of: task)).value != 0
    || setLongOption(task: task, option: optionVerifyPeer, value: CLong(value: 1)).value != 0
    || setLongOption(task: task, option: optionVerifyHost, value: CLong(value: 2)).value != 0
    || setLongOption(task: task, option: optionNoSignal, value: CLong(value: 1)).value != 0
    || setLongOption(
      task: task,
      option: optionProtocols,
      value: CLong(value: httpsProtocol.value),
    ).value != 0
    || setLongOption(
      task: task,
      option: optionRedirectProtocols,
      value: CLong(value: httpsProtocol.value),
    ).value != 0
    || setCharsOption(task: task, option: optionUserAgent, value: userAgent(of: task)).value != 0
    || setBodyWriteCallbackOption(task: task, option: optionWriteFunction).value != 0
    || setTaskOption(task: task, option: optionWriteData).value != 0
    || setHeaderWriteCallbackOption(task: task, option: optionHeaderFunction).value != 0
    || setTaskOption(task: task, option: optionHeaderData).value != 0
    || setLongOption(task: task, option: optionNoProgress, value: CLong(value: 0)).value != 0
    || setProgressCallbackOption(task: task, option: optionProgressFunction).value != 0
    || setTaskOption(task: task, option: optionProgressData).value != 0) {
    return CInt(value: 1)
  }
  if (readChar(of: proxyUrl(of: task)).value != 0) {
    if (setCharsOption(task: task, option: optionProxy, value: proxyUrl(of: task)).value != 0
      || setCharsOption(task: task, option: optionNoProxy, value: emptyChars(of: task)).value != 0
      || setLongOption(task: task, option: optionHttpProxyTunnel, value: CLong(value: 1)).value != 0
      || setListOption(task: task, option: optionProxyHeader, value: proxyHeaders(of: task)).value != 0) {
      return CInt(value: 1)
    }
  } else if (setCharsOption(
    task: task,
    option: optionProxy,
    value: emptyChars(of: task),
  ).value != 0) {
    // An absent explicit proxy disables libcurl's environment-driven proxy
    // discovery. Config is the sole source of transfer routing policy.
    return CInt(value: 1)
  }
  if (readChar(of: caBundle(of: task)).value != 0
    && setCharsOption(task: task, option: optionCaInfo, value: caBundle(of: task)).value != 0) {
    return CInt(value: 1)
  }
  if (decompressResponse(of: task).value != 0
    && setCharsOption(task: task, option: optionAcceptEncoding, value: emptyChars(of: task)).value != 0) {
    return CInt(value: 1)
  }
  let uploads = contentLength(of: task).value != 0 || (methodLength(of: task).value == 4
    && hostCompareChars(
      left: method(of: task),
      right: post(of: task),
      length: HostSize(value: 4),
    ).value == 0)
  if (uploads && (setLongOption(task: task, option: optionUpload, value: CLong(value: 1)).value != 0
    || setReadCallbackOption(task: task, option: optionReadFunction).value != 0
    || setTaskOption(task: task, option: optionReadData).value != 0)) {
    return CInt(value: 1)
  }
  if (uploads && contentLength(of: task).value >= 0
    && setOffsetOption(
      task: task,
      option: optionInputSizeLarge,
      value: CurlOffset(value: contentLength(of: task).value),
    ).value != 0) {
    return CInt(value: 1)
  }
  return CInt(value: 0)
}

function performTransfer(task: TaskView): CInt {
  let =fn = easyPerformFunction(of: easyPerformSymbol(of: task))
  let status = callEasyPerform(fn: *fn, easy: easyHandle(of: task))
  endEasyPerform(fn: fn)
  return CInt(value: status.value)
}

function readResponseCode(task: TaskView): CInt {
  let =fn = easyGetinfoFunction(of: easyGetinfoSymbol(of: task))
  let status = getResponseCode(
    fn: *fn,
    easy: easyHandle(of: task),
    info: CurlInfo(value: responseCodeInfo.value),
    output: statusOutput(of: task),
  )
  endEasyGetinfo(fn: fn)
  if (status.value == 0) {
    setResponseStatus(of: task, to: readLong(of: statusOutput(of: task)))
  }
  return CInt(value: status.value)
}

function releaseCurlList(task: TaskView, list: CurlListPointer): void {
  if (list != nullCurlList) {
    let =fn = curlListFreeFunction(of: listFreeSymbol(of: task))
    callCurlListFree(fn: *fn, list: list)
    endCurlListFree(fn: fn)
  }
  return void
}

function releaseEasy(task: TaskView): void {
  let =fn = easyCleanupFunction(of: easyCleanupSymbol(of: task))
  callEasyCleanup(fn: *fn, easy: easyHandle(of: task))
  endEasyCleanup(fn: fn)
  return void
}

function closeWorkerDescriptors(task: TaskView): void {
  let bodyClose = hostClose(descriptor: bodyDescriptor(of: task))
  let bodyError = hostErrno.value
  let eventClose = hostClose(descriptor: eventDescriptor(of: task))
  let eventError = hostErrno.value
  let cancelClose = hostClose(descriptor: cancelDescriptor(of: task))
  let cancelError = hostErrno.value
  if (bodyClose.value != 0) {
    setBodyCloseError(of: task, to: CInt(value: bodyError))
  }
  if (eventClose.value != 0) {
    setEventCloseError(of: task, to: CInt(value: eventError))
  }
  if (cancelClose.value != 0) {
    setCancelCloseError(of: task, to: CInt(value: cancelError))
  }
  return void
}

function transferWorkerTask(context: TaskView): VoidPointer {
  let configured = configureTransfer(task: context)
  if (configured.value != 0) {
    setErrorCode(of: context, to: curlError())
    setCurlCode(of: context, to: configured)
  } else {
    let performed = performTransfer(task: context)
    setCurlCode(of: context, to: performed)
    if (performed.value == 0) {
      let info = readResponseCode(task: context)
      if (info.value != 0) {
        setErrorCode(of: context, to: curlError())
        setCurlCode(of: context, to: info)
      } else if (finalHeadSent(of: context).value == 0
        && sendResponseHead(task: context).value == 0) {
        setCurlCode(of: context, to: CInt(value: -1))
      }
    } else if (errorCode(of: context).value == 0) {
      setErrorCode(of: context, to: curlError())
    }
  }
  releaseCurlList(task: context, list: headers(of: context))
  releaseCurlList(task: context, list: proxyHeaders(of: context))
  releaseEasy(task: context)
  if (errorCode(of: context).value == cancelledError().value) {
    closeWorkerDescriptors(task: context)
    return nullVoid
  }
  if (curlCode(of: context).value != 0 || errorCode(of: context).value != 0) {
    let sent = sendFailure(task: context)
    if (sent.value == 0) {
      setErrorCode(of: context, to: pipeError())
    }
  } else {
    let sent = sendDone(task: context)
    if (sent.value == 0) {
      setErrorCode(of: context, to: pipeError())
    }
  }
  closeWorkerDescriptors(task: context)
  return nullVoid
}

function transferReadCallback(
  destination: CharView,
  size: HostSize,
  count: HostSize,
  context: VoidPointer,
): HostSize {
  return transferReadCallbackTask(
    destination: destination,
    size: size,
    count: count,
    context: taskView(of: context),
  )
}

function transferHeaderCallback(
  contents: CharView,
  size: HostSize,
  count: HostSize,
  context: VoidPointer,
): HostSize {
  return transferHeaderCallbackTask(
    contents: contents,
    size: size,
    count: count,
    context: taskView(of: context),
  )
}

function transferWriteCallback(
  contents: CharView,
  size: HostSize,
  count: HostSize,
  context: VoidPointer,
): HostSize {
  return transferWriteCallbackTask(
    contents: contents,
    size: size,
    count: count,
    context: taskView(of: context),
  )
}

function transferProgressCallback(
  context: VoidPointer,
  downloadTotal: CurlOffset,
  downloadNow: CurlOffset,
  uploadTotal: CurlOffset,
  uploadNow: CurlOffset,
): CInt {
  return transferProgressCallbackTask(
    context: taskView(of: context),
    downloadTotal: downloadTotal,
    downloadNow: downloadNow,
    uploadTotal: uploadTotal,
    uploadNow: uploadNow,
  )
}

function transferWorker(context: VoidPointer): VoidPointer {
  return transferWorkerTask(context: taskView(of: context))
}

export type Config = Config(
  method: String,
  url: String,
  headerBlock: String,
  contentLength: Int,
  timeoutMilliseconds: Int,
  maximumRequestBytes: Int,
  maximumResponseBytes: Int,
  maximumResponseHeaderBytes: Int,
  maximumRedirects: Int,
  decompressResponse: Bool,
  proxyUrl: String,
  proxyHeaderBlock: String,
  userAgent: String,
  caBundle: String,
)

type CurlSymbols = CurlSymbols(
  versionInfo: DynamicSymbol,
  globalCleanup: DynamicSymbol,
  easyInit: DynamicSymbol,
  easyCleanup: DynamicSymbol,
  easySetopt: DynamicSymbol,
  easyPerform: DynamicSymbol,
  easyGetinfo: DynamicSymbol,
  listAppend: DynamicSymbol,
  listFree: DynamicSymbol,
)

type =Provider = Provider(
  library: DynamicLibrary,
  symbols: CurlSymbols,
)

type =Chars = Chars(storage: =CharStorage)
type =RawPipe = RawPipe(read: RawDescriptor, write: RawDescriptor)
type =Thread = Thread(identity: ThreadIdentity)
type =SignalMaskGuard = SignalMaskGuard(
  blocked: =SignalSetStorage,
  previous: =SignalSetStorage,
)
type =CancelWriter = CancelWriter(descriptor: RawDescriptor)
type =TransferPipes = TransferPipes(
  body: =RawPipe,
  events: =RawPipe,
  cancel: =RawPipe,
)
type =PreparedCurl = PreparedCurl(
  easy: CurlPointer,
  headers: CurlListPointer,
  proxyHeaders: CurlListPointer,
)
type =RunningWorker = RunningWorker(thread: =Thread, resources: =Resources)

type =Resources = Resources(
  task: =TaskStorage,
  method: =Chars,
  url: =Chars,
  proxyUrl: =Chars,
  userAgent: =Chars,
  caBundle: =Chars,
  empty: =Chars,
  httpPrefix: =Chars,
  locationPrefix: =Chars,
  crlf: =Chars,
  lf: =Chars,
  post: =Chars,
  responseHeaders: =ByteStorage,
  eventKind: =ByteStorage,
  eventWord: =WordStorage,
  arithmetic: =I64Storage,
  statusOutput: =LongStorage,
  pollItems: =PollStorage,
  clockOutput: =TimespecStorage,
)

export type =TransferTask = KernelTask(
  private thread: =Thread,
  private cancel: =CancelWriter,
  private provider: =Provider,
  private resources: =Resources,
)

export type =Start =
  | KernelStarted(task: =TransferTask, body: =WriteStream, events: =ReadStream)
  | KernelStartFailed(message: String)

export type Finish =
  | KernelFinished
  | KernelFinishFailed(message: String)

export type Cancel =
  | KernelCancelled
  | KernelCancelFailed(message: String)

type SetupError = SetupError(message: String)
type FlagPresence = FlagPresent | FlagMissing
type LineControl = LineControlPresent | LineControlAbsent

function addFlags(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("HTTP descriptor flag overflow"),
  }
}

function flagPresence(flags: Int, flag: Int): FlagPresence {
  if (flags < 0 || flag <= 0) {
    return FlagMissing
  }
  let quotient = match flags / flag {
    Ok(value) => value,
    Err(_) => panic("HTTP descriptor flag division failed"),
  }
  let remainder = match quotient % 2 {
    Ok(value) => value,
    Err(_) => panic("HTTP descriptor flag remainder failed"),
  }
  return if (remainder != 0) { produce FlagPresent } else { produce FlagMissing }
}

function minimumThreadSafeCurlVersion(): Int {
  // LIBCURL_VERSION_NUM for 7.84.0: (7 << 16) | (84 << 8).
  return 480256
}

function includeFlag(flags: Int, flag: Int): Int {
  return match flagPresence(flags: flags, flag: flag) {
    FlagPresent => flags,
    FlagMissing => addFlags(left: flags, right: flag),
  }
}

function configureRawDescriptor(
  descriptor: RawDescriptor,
): Result<RawDescriptor, SetupError> {
  let descriptorFlags = getFlags(descriptor: descriptor, command: getDescriptorFlags)
  if (descriptorFlags.value < 0) {
    return Err(SetupError(message: "reading descriptor flags failed with errno "
      + inspect(hostErrno.value)))
  }
  if (setFlags(
    descriptor: descriptor,
    command: setDescriptorFlags,
    flags: CInt(value: includeFlag(
      flags: descriptorFlags.value,
      flag: closeOnExecFlag.value,
    )),
  ).value < 0) {
    return Err(SetupError(message: "setting close-on-exec failed with errno "
      + inspect(hostErrno.value)))
  }
  let statusFlags = getFlags(descriptor: descriptor, command: getStatusFlags)
  if (statusFlags.value < 0) {
    return Err(SetupError(message: "reading status flags failed with errno "
      + inspect(hostErrno.value)))
  }
  if (setFlags(
    descriptor: descriptor,
    command: setStatusFlags,
    flags: CInt(value: includeFlag(
      flags: statusFlags.value,
      flag: nonblockingFlag.value,
    )),
  ).value < 0) {
    return Err(SetupError(message: "setting nonblocking mode failed with errno "
      + inspect(hostErrno.value)))
  }
  return Ok(descriptor)
}

function blockBrokenPipeForChild(unused: Int): Result<=SignalMaskGuard, SetupError> {
  if (unused != 0) {
    return Err(SetupError(message: "signal-mask seed must be zero"))
  }
  let =blocked = makeSignalSetStorage()
  let =previous = makeSignalSetStorage()
  let blockedPointer = signalSetAddress(of: *blocked)
  let previousPointer = signalSetAddress(of: *previous)
  if (emptySignalSet(set: mutableSignalSet(of: blockedPointer)).value != 0) {
    let code = hostErrno.value
    endSignalSetStorage(of: blocked)
    endSignalSetStorage(of: previous)
    return Err(SetupError(message: "sigemptyset failed with errno " + inspect(code)))
  }
  if (addSignal(
    set: mutableSignalSet(of: blockedPointer),
    signal: brokenPipeSignal,
  ).value != 0) {
    let code = hostErrno.value
    endSignalSetStorage(of: blocked)
    endSignalSetStorage(of: previous)
    return Err(SetupError(message: "sigaddset(SIGPIPE) failed with errno " + inspect(code)))
  }
  let changed = changeSignalMask(
    operation: blockSignals,
    set: signalSet(of: blockedPointer),
    previous: mutableSignalSet(of: previousPointer),
  )
  if (changed.value != 0) {
    endSignalSetStorage(of: blocked)
    endSignalSetStorage(of: previous)
    return Err(SetupError(message: "pthread_sigmask(SIG_BLOCK) failed with code "
      + inspect(changed.value)))
  }
  return Ok(SignalMaskGuard(blocked: blocked, previous: previous))
}

function restoreSignalMask(guard: =SignalMaskGuard): void {
  let SignalMaskGuard(=blocked, =previous) = guard
  let previousPointer = signalSetAddress(of: *previous)
  let restored = changeSignalMask(
    operation: replaceSignalMask,
    set: signalSet(of: previousPointer),
    previous: noSignalSet,
  )
  endSignalSetStorage(of: blocked)
  endSignalSetStorage(of: previous)
  if (restored.value != 0) {
    // Returning would silently leave the caller's thread with a changed
    // process-signal contract. There is no truthful recoverable result.
    return panic("pthread_sigmask(SIG_SETMASK) failed with code "
      + inspect(restored.value))
  }
  return void
}

function closeRaw(descriptor: RawDescriptor): Int {
  let status = closeDescriptor(descriptor: descriptor)
  return if (status.value == 0) { produce 0 } else { produce hostErrno.value }
}

function closeRawMessage(descriptor: RawDescriptor, subject: String): String {
  let code = closeRaw(descriptor: descriptor)
  return if (code == 0) {
    produce ""
  } else {
    produce "closing " + subject + " failed with errno " + inspect(code)
  }
}

function makeRawPipe(unused: Int): Result<=RawPipe, SetupError> {
  if (unused != 0) {
    return Err(SetupError(message: "internal pipe seed must be zero"))
  }
  let =storage = makePipeStorage()
  let status = makePipe(descriptors: *storage)
  let code = hostErrno.value
  if (status.value != 0) {
    endPipeStorage(of: storage)
    return Err(SetupError(message: "pipe failed with errno " + inspect(code)))
  }
  let read = pipeRead(of: *storage)
  let write = pipeWrite(of: *storage)
  endPipeStorage(of: storage)
  return match configureRawDescriptor(descriptor: read) {
    Err(error) => {
      let closeError = cleanupMessage(
        first: closeRawMessage(descriptor: read, subject: "pipe read endpoint"),
        second: closeRawMessage(descriptor: write, subject: "pipe write endpoint"),
      )
      produce Err(SetupError(message: cleanupMessage(
        first: error.message,
        second: closeError,
      )))
    },
    Ok(configuredRead) => match configureRawDescriptor(descriptor: write) {
      Err(error) => {
        let closeError = cleanupMessage(
          first: closeRawMessage(
            descriptor: configuredRead,
            subject: "pipe read endpoint",
          ),
          second: closeRawMessage(descriptor: write, subject: "pipe write endpoint"),
        )
        produce Err(SetupError(message: cleanupMessage(
          first: error.message,
          second: closeError,
        )))
      },
      Ok(configuredWrite) => Ok(RawPipe(read: configuredRead, write: configuredWrite)),
    },
  }
}

function releaseRawPipe(pipe: =RawPipe, subject: String): String {
  let RawPipe(read, write) = pipe
  return cleanupMessage(
    first: closeRawMessage(descriptor: read, subject: subject + " read endpoint"),
    second: closeRawMessage(descriptor: write, subject: subject + " write endpoint"),
  )
}

function makeTransferPipes(unused: Int): Result<=TransferPipes, SetupError> {
  return match makeRawPipe(unused: unused) {
    Err(error) => Err(error),
    Ok(=body) => match makeRawPipe(unused: unused) {
      Err(error) => {
        let cleanupError = releaseRawPipe(pipe: body, subject: "HTTP body pipe")
        produce Err(SetupError(message: cleanupMessage(
          first: "creating HTTP event pipe failed: " + error.message,
          second: cleanupError,
        )))
      },
      Ok(=events) => match makeRawPipe(unused: unused) {
        Err(error) => {
          let cleanupError = cleanupMessage(
            first: releaseRawPipe(pipe: body, subject: "HTTP body pipe"),
            second: releaseRawPipe(pipe: events, subject: "HTTP event pipe"),
          )
          produce Err(SetupError(message: cleanupMessage(
            first: "creating HTTP cancellation pipe failed: " + error.message,
            second: cleanupError,
          )))
        },
        Ok(=cancel) => Ok(TransferPipes(body: body, events: events, cancel: cancel)),
      },
    },
  }
}

let curlCandidates: List<String> = [
  "/usr/lib/libcurl.4.dylib",
  "/opt/homebrew/lib/libcurl.4.dylib",
  "/usr/local/lib/libcurl.4.dylib",
  "libcurl.4.dylib",
  "libcurl.dylib",
  "libcurl.so.4",
  "libcurl.so",
]

function loaderMode(unused: Int): CInt {
  if (unused != 0) {
    return panic("loader mode seed must be zero")
  }
  return CInt(value: addFlags(left: loadNow.value, right: loadLocal.value))
}

function clearLoaderError(unused: Int): void {
  let stale = loaderError()
  if (unused == 0 && stale == nullDynamicError) {
    return void
  }
  return void
}

function closeLibraryOrPanic(library: DynamicLibrary, context: String): void {
  let closed = closeLibrary(library: library)
  if (closed.value != 0) {
    return panic("dlclose(libcurl) failed while " + context)
  }
  return void
}

function openCurl(candidates: List<String>): Result<DynamicLibrary, SetupError> {
  return match candidates {
    [] => Err(SetupError(message: "native libcurl is unavailable")),
    [candidate, ...rest] => {
      clearLoaderError(unused: 0)
      let library = openLibrary(path: *candidate, mode: loaderMode(unused: 0))
      let error = loaderError()
      if (library != nullLibrary && error == nullDynamicError) {
        produce Ok(library)
      } else {
        if (library != nullLibrary) {
          closeLibraryOrPanic(
            library: library,
            context: "discarding a failed provider candidate",
          )
        }
        produce openCurl(candidates: rest)
      }
    },
  }
}

function symbol(
  library: DynamicLibrary,
  name: String,
): Result<DynamicSymbol, SetupError> {
  clearLoaderError(unused: 0)
  let found = loadSymbol(library: library, name: *name)
  let error = loaderError()
  return if (found != nullSymbol && error == nullDynamicError) {
    produce Ok(found)
  } else {
    produce Err(SetupError(message: "libcurl is missing required symbol " + name))
  }
}

function loadCurlSymbols(library: DynamicLibrary): Result<CurlSymbols, SetupError> {
  return Ok(CurlSymbols(
    versionInfo: try symbol(library: library, name: "curl_version_info"),
    globalCleanup: try symbol(library: library, name: "curl_global_cleanup"),
    easyInit: try symbol(library: library, name: "curl_easy_init"),
    easyCleanup: try symbol(library: library, name: "curl_easy_cleanup"),
    easySetopt: try symbol(library: library, name: "curl_easy_setopt"),
    easyPerform: try symbol(library: library, name: "curl_easy_perform"),
    easyGetinfo: try symbol(library: library, name: "curl_easy_getinfo"),
    listAppend: try symbol(library: library, name: "curl_slist_append"),
    listFree: try symbol(library: library, name: "curl_slist_free_all"),
  ))
}

function releaseProvider(provider: =Provider): void {
  let Provider(library, symbols) = provider
  let CurlSymbols(_, globalCleanup, _, _, _, _, _, _, _) = symbols
  let =cleanup = curlGlobalCleanupFunction(of: globalCleanup)
  callCurlGlobalCleanup(fn: *cleanup)
  endCurlGlobalCleanup(fn: cleanup)
  // curl_global_cleanup has consumed this Provider's initialization reference;
  // a failed dlclose cannot be represented as a retryable Provider state.
  closeLibraryOrPanic(library: library, context: "finishing HTTP provider cleanup")
  return void
}

function openProvider(unused: Int): Result<=Provider, SetupError> {
  if (unused != 0) {
    return Err(SetupError(message: "provider seed must be zero"))
  }
  if (compiledCurlVersion.value < minimumThreadSafeCurlVersion()) {
    return Err(SetupError(message: "POSIX HTTP was compiled against libcurl older than 7.84"))
  }
  return match openCurl(candidates: curlCandidates) {
    Err(error) => Err(error),
    Ok(library) => openProviderFromLibrary(library: library),
  }
}

function openProviderFromLibrary(
  library: DynamicLibrary,
): Result<=Provider, SetupError> {
  return match symbol(library: library, name: "curl_global_init") {
    Err(error) => {
      closeLibraryOrPanic(library: library, context: "rejecting a provider without curl_global_init")
      produce Err(error)
    },
    Ok(globalInitSymbol) => openProviderFromGlobalInit(
      library: library,
      globalInitSymbol: globalInitSymbol,
    ),
  }
}

function openProviderFromGlobalInit(
  library: DynamicLibrary,
  globalInitSymbol: DynamicSymbol,
): Result<=Provider, SetupError> {
  return match loadCurlSymbols(library: library) {
    Err(error) => {
      closeLibraryOrPanic(library: library, context: "rejecting an incomplete provider")
      produce Err(error)
    },
    Ok(symbols) => initializeProvider(
      library: library,
      globalInitSymbol: globalInitSymbol,
      symbols: symbols,
    ),
  }
}

function initializeProvider(
  library: DynamicLibrary,
  globalInitSymbol: DynamicSymbol,
  symbols: CurlSymbols,
): Result<=Provider, SetupError> {
  let CurlSymbols(versionInfo, globalCleanup, _, _, _, _, _, _, _) = symbols
  // Supported POSIX targets require a libcurl whose global initialization is
  // thread-safe (7.84+ with CURL_VERSION_THREADSAFE). The feature value itself
  // is only safe to query after initialization, so the platform baseline—not
  // this postcondition check—is what authorizes this first call.
  let =globalInit = curlGlobalInitFunction(of: globalInitSymbol)
  let initialized = callCurlGlobalInit(
    fn: *globalInit,
    flags: CLong(value: curlGlobalDefault.value),
  )
  endCurlGlobalInit(fn: globalInit)
  if (initialized.value != 0) {
    closeLibraryOrPanic(library: library, context: "rejecting failed global initialization")
    return Err(SetupError(message: "curl_global_init failed with code " + inspect(initialized.value)))
  }
  let =version = curlVersionInfoFunction(of: versionInfo)
  let versionPointer = callCurlVersionInfo(fn: *version, age: CurlVersion(value: 0))
  endCurlVersionInfo(fn: version)
  if (versionPointer == curlVersionNull) {
    let =cleanup = curlGlobalCleanupFunction(of: globalCleanup)
    callCurlGlobalCleanup(fn: *cleanup)
    endCurlGlobalCleanup(fn: cleanup)
    closeLibraryOrPanic(library: library, context: "rejecting an invalid version result")
    return Err(SetupError(message: "curl_version_info returned NULL"))
  }
  // CURL_VERSION_THREADSAFE. We require this before balancing one global-init
  // reference per linear Provider, because transfers may be started and
  // finished concurrently by independent reactors.
  let versionNumber = curlVersionNumber(of: versionPointer).value
  let features = curlFeatures(of: versionPointer).value
  let threadSafe = match flagPresence(flags: features, flag: curlThreadSafeFeature.value) {
    FlagPresent => true,
    FlagMissing => false,
  }
  if (versionNumber < minimumThreadSafeCurlVersion() || !threadSafe) {
    let =cleanup = curlGlobalCleanupFunction(of: globalCleanup)
    callCurlGlobalCleanup(fn: *cleanup)
    endCurlGlobalCleanup(fn: cleanup)
    closeLibraryOrPanic(library: library, context: "rejecting a non-thread-safe provider")
    return Err(SetupError(
      message: "POSIX HTTP requires libcurl >= 7.84 with thread-safe global initialization",
    ))
  }
  return Ok(Provider(library: library, symbols: symbols))
}

function makeCharsFromString(text: String): =Chars {
  let length = string.utf8ByteLength(of: text)
  let capacity = match length + 1 {
    Ok(value) => value,
    Err(_) => panic("HTTP C string capacity overflow"),
  }
  let =storage = makeChars(capacity: capacity)
  let address = charsAddress(of: *storage)
  let copied = copyStringToChars(
    destination: address,
    source: *text,
    length: HostSize(value: length),
  )
  if (copied != address) {
    endChars(of: storage)
    return panic("memcpy returned a different HTTP string address")
  }
  writeChar(
    of: charOffset(of: address, by: HostSize(value: length)),
    to: HostChar(value: 0),
  )
  return Chars(storage: storage)
}

function releaseChars(chars: =Chars): void {
  let Chars(=storage) = chars
  endChars(of: storage)
  return void
}

function releaseResources(resources: =Resources): String {
  let Resources(
    =task,
    =method,
    =url,
    =proxyUrl,
    =userAgent,
    =caBundle,
    =empty,
    =httpPrefix,
    =locationPrefix,
    =crlf,
    =lf,
    =post,
    =responseHeaders,
    =eventKind,
    =eventWord,
    =arithmetic,
    =statusOutput,
    =pollItems,
    =clockOutput,
  ) = resources
  let bodyCloseCode = storedBodyCloseError(of: *task).value
  let eventCloseCode = storedEventCloseError(of: *task).value
  let cancelCloseCode = storedCancelCloseError(of: *task).value
  endTaskStorage(of: task)
  releaseChars(chars: method)
  releaseChars(chars: url)
  releaseChars(chars: proxyUrl)
  releaseChars(chars: userAgent)
  releaseChars(chars: caBundle)
  releaseChars(chars: empty)
  releaseChars(chars: httpPrefix)
  releaseChars(chars: locationPrefix)
  releaseChars(chars: crlf)
  releaseChars(chars: lf)
  releaseChars(chars: post)
  endBytes(of: responseHeaders)
  endBytes(of: eventKind)
  endWord(of: eventWord)
  endI64(of: arithmetic)
  endLong(of: statusOutput)
  endPollStorage(of: pollItems)
  endTimespec(of: clockOutput)
  return cleanupMessage(
    first: cleanupMessage(
      first: if (bodyCloseCode == 0) {
        produce ""
      } else {
        produce "closing HTTP worker body descriptor failed with errno "
          + inspect(bodyCloseCode)
      },
      second: if (eventCloseCode == 0) {
        produce ""
      } else {
        produce "closing HTTP worker event descriptor failed with errno "
          + inspect(eventCloseCode)
      },
    ),
    second: if (cancelCloseCode == 0) {
      produce ""
    } else {
      produce "closing HTTP worker cancellation descriptor failed with errno "
        + inspect(cancelCloseCode)
    },
  )
}

function freeCurlList(symbol: DynamicSymbol, value: CurlListPointer): void {
  if (value != nullCurlList) {
    let =free = curlListFreeFunction(of: symbol)
    callCurlListFree(fn: *free, list: value)
    endCurlListFree(fn: free)
  }
  return void
}

function appendHeaderLine(
  appendSymbol: DynamicSymbol,
  current: CurlListPointer,
  line: CharView,
): Result<CurlListPointer, SetupError> {
  let =append = curlListAppendFunction(of: appendSymbol)
  let next = callCurlListAppendChars(fn: *append, list: current, line: line)
  endCurlListAppend(fn: append)
  return if (next == nullCurlList) {
    produce Err(SetupError(message: "curl_slist_append could not allocate a header"))
  } else {
    produce Ok(next)
  }
}

function appendHeaderLines(
  appendSymbol: DynamicSymbol,
  freeSymbol: DynamicSymbol,
  cursor: CharView,
  current: CurlListPointer,
): Result<CurlListPointer, SetupError> {
  if (readChar(of: cursor).value == 0) {
    return Ok(current)
  }
  let newline = findChar(contents: cursor, byte: CInt(value: 10))
  if (newline == nullChar) {
    return match appendHeaderLine(
      appendSymbol: appendSymbol,
      current: current,
      line: cursor,
    ) {
      Ok(next) => Ok(next),
      Err(error) => {
        freeCurlList(symbol: freeSymbol, value: current)
        produce Err(error)
      },
    }
  }
  if (newline == cursor) {
    freeCurlList(symbol: freeSymbol, value: current)
    return Err(SetupError(message: "HTTP header block contains an empty line"))
  }
  writeChar(of: newline, to: HostChar(value: 0))
  return match appendHeaderLine(
    appendSymbol: appendSymbol,
    current: current,
    line: cursor,
  ) {
    Err(error) => {
      freeCurlList(symbol: freeSymbol, value: current)
      produce Err(error)
    },
    Ok(next) => appendHeaderLines(
      appendSymbol: appendSymbol,
      freeSymbol: freeSymbol,
      cursor: charOffset(of: newline, by: HostSize(value: 1)),
      current: next,
    ),
  }
}

function buildHeaderList(
  block: String,
  appendSymbol: DynamicSymbol,
  freeSymbol: DynamicSymbol,
): Result<CurlListPointer, SetupError> {
  let Chars(=storage) = makeCharsFromString(text: block)
  let address = charsAddress(of: *storage)
  let result = appendHeaderLines(
    appendSymbol: appendSymbol,
    freeSymbol: freeSymbol,
    cursor: address,
    current: nullCurlList,
  )
  endChars(of: storage)
  return result
}

function initializeEasy(symbol: DynamicSymbol): CurlPointer {
  let =initialize = easyInitFunction(of: symbol)
  let easy = callEasyInit(fn: *initialize)
  endEasyInit(fn: initialize)
  return easy
}

function cleanupEasy(symbol: DynamicSymbol, easy: CurlPointer): void {
  if (easy != nullCurl) {
    let =cleanup = easyCleanupFunction(of: symbol)
    callEasyCleanup(fn: *cleanup, easy: easy)
    endEasyCleanup(fn: cleanup)
  }
  return void
}

function transferDeadline(timeoutMilliseconds: Int): Result<Int, SetupError> {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => Err(SetupError(
      message: "reading the monotonic clock failed: " + inspect(error),
    )),
    Ok(now) => match now + timeoutMilliseconds {
      Err(_) => Err(SetupError(message: "HTTP transfer deadline overflow")),
      Ok(deadlineMilliseconds) => match deadlineMilliseconds * 1000000 {
        Err(_) => Err(SetupError(message: "HTTP transfer nanosecond deadline overflow")),
        Ok(value) => Ok(value),
      },
    },
  }
}

function lineControl(text: String): LineControl {
  return if (string.contains(of: text, substring: "\u{0}")
    || string.contains(of: text, substring: "\u{D}")
    || string.contains(of: text, substring: "\n")) {
    produce LineControlPresent
  } else {
    produce LineControlAbsent
  }
}

function invalidConfig(config: Config): Option<String> {
  let Config(
    method,
    url,
    headerBlock,
    contentLength,
    timeoutMilliseconds,
    maximumRequestBytes,
    maximumResponseBytes,
    maximumResponseHeaderBytes,
    maximumRedirects,
    _,
    proxyUrl,
    proxyHeaderBlock,
    userAgent,
    caBundle,
  ) = config
  let methodBytes = string.utf8ByteLength(of: method)
  let urlBytes = string.utf8ByteLength(of: url)
  let headerBytes = string.utf8ByteLength(of: headerBlock)
  let proxyUrlBytes = string.utf8ByteLength(of: proxyUrl)
  let proxyHeaderBytes = string.utf8ByteLength(of: proxyHeaderBlock)
  let userAgentBytes = string.utf8ByteLength(of: userAgent)
  let caBundleBytes = string.utf8ByteLength(of: caBundle)
  if (contentLength < -1 || timeoutMilliseconds < 1 || timeoutMilliseconds > 600000
    || maximumRequestBytes < 1 || maximumRequestBytes > 268435456
    || maximumResponseBytes < 1 || maximumResponseBytes > 268435456
    || maximumResponseHeaderBytes < 1 || maximumResponseHeaderBytes > 1048576
    || maximumRedirects < 0 || maximumRedirects > 10
    || contentLength > maximumRequestBytes) {
    return Some("invalid native transfer bounds")
  }
  if (methodBytes < 1 || methodBytes > 32 || urlBytes < 1 || urlBytes > 8192
    || headerBytes > 65536 || proxyUrlBytes > 8192 || proxyHeaderBytes > 65536
    || (proxyUrlBytes == 0 && proxyHeaderBytes != 0)
    || userAgentBytes < 1 || userAgentBytes > 1024 || caBundleBytes > 8192) {
    return Some("invalid native transfer string bounds")
  }
  if (string.length(of: url) < 9
    || string.slice(of: url, from: 0, to: 8) != "https://") {
    return Some("native transfer URL must use https://")
  }
  if (proxyUrl != "") {
    let proxyLength = string.length(of: proxyUrl)
    let validProxy = (proxyLength >= 8
      && string.slice(of: proxyUrl, from: 0, to: 7) == "http://")
      || (proxyLength >= 9
        && string.slice(of: proxyUrl, from: 0, to: 8) == "https://")
    if (!validProxy) {
      return Some("native transfer proxy URL must use http:// or https://")
    }
  }
  if (lineControl(text: method) == LineControlPresent
    || lineControl(text: url) == LineControlPresent
    || string.contains(of: headerBlock, substring: "\u{0}")
    || string.contains(of: headerBlock, substring: "\u{D}")
    || lineControl(text: proxyUrl) == LineControlPresent
    || string.contains(of: proxyHeaderBlock, substring: "\u{0}")
    || string.contains(of: proxyHeaderBlock, substring: "\u{D}")
    || lineControl(text: userAgent) == LineControlPresent
    || lineControl(text: caBundle) == LineControlPresent) {
    return Some("native transfer scalar strings must be single-line and NUL-free; header blocks must use LF separators")
  }
  return None
}

function prepareCurl(
  config: Config,
  symbols: CurlSymbols,
): Result<=PreparedCurl, SetupError> {
  let Config(_, _, headerBlock, _, _, _, _, _, _, _, _, proxyHeaderBlock, _, _) = config
  let CurlSymbols(_, _, easyInit, easyCleanup, _, _, _, listAppend, listFree) = symbols
  let easy = initializeEasy(symbol: easyInit)
  if (easy == nullCurl) {
    return Err(SetupError(message: "curl_easy_init returned NULL"))
  }
  return match buildHeaderList(
    block: headerBlock,
    appendSymbol: listAppend,
    freeSymbol: listFree,
  ) {
    Err(error) => {
      cleanupEasy(symbol: easyCleanup, easy: easy)
      produce Err(error)
    },
    Ok(headers) => match buildHeaderList(
      block: proxyHeaderBlock,
      appendSymbol: listAppend,
      freeSymbol: listFree,
    ) {
      Err(error) => {
        freeCurlList(symbol: listFree, value: headers)
        cleanupEasy(symbol: easyCleanup, easy: easy)
        produce Err(error)
      },
      Ok(proxyHeaders) => Ok(PreparedCurl(
        easy: easy,
        headers: headers,
        proxyHeaders: proxyHeaders,
      )),
    },
  }
}

function makeResources(
  config: Config,
  prepared: =PreparedCurl,
  symbols: CurlSymbols,
  bodyDescriptor: RawDescriptor,
  eventDescriptor: RawDescriptor,
  cancelDescriptor: RawDescriptor,
  deadline: Int,
): Result<=RunningWorker, SetupError> {
  let Config(
    method,
    url,
    _,
    contentLength,
    timeoutMilliseconds,
    maximumRequestBytes,
    maximumResponseBytes,
    maximumResponseHeaderBytes,
    maximumRedirects,
    decompressResponse,
    proxyUrl,
    _,
    userAgent,
    caBundle,
  ) = config
  let PreparedCurl(easy, headers, proxyHeaders) = prepared
  let CurlSymbols(
    _,
    _,
    _,
    easyCleanup,
    easySetopt,
    easyPerform,
    easyGetinfo,
    _,
    listFree,
  ) = symbols

  let Chars(=methodStorage) = makeCharsFromString(text: method)
  let Chars(=urlStorage) = makeCharsFromString(text: url)
  let Chars(=proxyUrlStorage) = makeCharsFromString(text: proxyUrl)
  let Chars(=userAgentStorage) = makeCharsFromString(text: userAgent)
  let Chars(=caBundleStorage) = makeCharsFromString(text: caBundle)
  let Chars(=emptyStorage) = makeCharsFromString(text: "")
  let Chars(=httpPrefixStorage) = makeCharsFromString(text: "HTTP/")
  let Chars(=locationPrefixStorage) = makeCharsFromString(text: "Location:")
  let Chars(=crlfStorage) = makeCharsFromString(text: "\u{D}\n")
  let Chars(=lfStorage) = makeCharsFromString(text: "\n")
  let Chars(=postStorage) = makeCharsFromString(text: "POST")
  let =responseHeaders = makeBytes(capacity: maximumResponseHeaderBytes)
  let =eventKind = makeBytes(capacity: 1)
  let =eventWord = makeWord()
  let =arithmetic = makeI64()
  let =statusOutput = makeLong()
  let =pollItems = makePollStorage()
  let =clockOutput = makeTimespec()
  let =task = makeTaskStorage()

  initializeBodyDescriptor(of: *task, to: bodyDescriptor)
  initializeEventDescriptor(of: *task, to: eventDescriptor)
  initializeCancelDescriptor(of: *task, to: cancelDescriptor)
  storeEasy(of: *task, to: easy)
  initializeHeaders(of: *task, to: headers)
  initializeProxyHeaders(of: *task, to: proxyHeaders)
  initializeEasyCleanupSymbol(of: *task, to: easyCleanup)
  initializeEasySetoptSymbol(of: *task, to: easySetopt)
  initializeEasyPerformSymbol(of: *task, to: easyPerform)
  initializeEasyGetinfoSymbol(of: *task, to: easyGetinfo)
  initializeListFreeSymbol(of: *task, to: listFree)
  initializeMethod(of: *task, to: charsAddress(of: *methodStorage))
  initializeUrl(of: *task, to: charsAddress(of: *urlStorage))
  initializeProxyUrl(of: *task, to: charsAddress(of: *proxyUrlStorage))
  initializeUserAgent(of: *task, to: charsAddress(of: *userAgentStorage))
  initializeCaBundle(of: *task, to: charsAddress(of: *caBundleStorage))
  initializeHttpPrefix(of: *task, to: charsAddress(of: *httpPrefixStorage))
  initializeLocationPrefix(of: *task, to: charsAddress(of: *locationPrefixStorage))
  initializeCrlf(of: *task, to: charsAddress(of: *crlfStorage))
  initializeLf(of: *task, to: charsAddress(of: *lfStorage))
  initializePost(of: *task, to: charsAddress(of: *postStorage))
  initializeEmpty(of: *task, to: charsAddress(of: *emptyStorage))
  initializeResponseHeaders(of: *task, to: bytesAddress(of: *responseHeaders))
  initializeEventKind(of: *task, to: bytesAddress(of: *eventKind))
  initializeEventWord(of: *task, to: wordAddress(of: *eventWord))
  initializeArithmetic(of: *task, to: i64Address(of: *arithmetic))
  initializeStatusOutput(of: *task, to: longAddress(of: *statusOutput))
  initializePollItems(of: *task, to: pollAddress(of: *pollItems))
  initializeClockOutput(of: *task, to: timespecAddress(of: *clockOutput))
  initializeContentLength(of: *task, to: HostI64(value: contentLength))
  initializeMethodLength(
    of: *task,
    to: HostSize(value: string.utf8ByteLength(of: method)),
  )
  initializeDeadline(of: *task, to: HostI64(value: deadline))
  initializeTimeout(of: *task, to: CLong(value: timeoutMilliseconds))
  initializeMaximumRequest(of: *task, to: HostSize(value: maximumRequestBytes))
  initializeMaximumResponse(of: *task, to: HostSize(value: maximumResponseBytes))
  initializeMaximumHeaders(
    of: *task,
    to: HostSize(value: maximumResponseHeaderBytes),
  )
  initializeMaximumRedirects(of: *task, to: CLong(value: maximumRedirects))
  initializeDecompress(
    of: *task,
    to: CInt(value: if (decompressResponse) { produce 1 } else { produce 0 }),
  )

  // Observe the task address while its unique storage authority is local,
  // then move that authority into Resources before publishing it to pthread.
  // The only operation which can reclaim Resources is a successful join.
  let context = taskAddress(of: *task)
  let =resources = Resources(
    task: task,
    method: Chars(storage: methodStorage),
    url: Chars(storage: urlStorage),
    proxyUrl: Chars(storage: proxyUrlStorage),
    userAgent: Chars(storage: userAgentStorage),
    caBundle: Chars(storage: caBundleStorage),
    empty: Chars(storage: emptyStorage),
    httpPrefix: Chars(storage: httpPrefixStorage),
    locationPrefix: Chars(storage: locationPrefixStorage),
    crlf: Chars(storage: crlfStorage),
    lf: Chars(storage: lfStorage),
    post: Chars(storage: postStorage),
    responseHeaders: responseHeaders,
    eventKind: eventKind,
    eventWord: eventWord,
    arithmetic: arithmetic,
    statusOutput: statusOutput,
    pollItems: pollItems,
    clockOutput: clockOutput,
  )
  return match blockBrokenPipeForChild(unused: 0) {
    Err(error) => {
      freeCurlList(symbol: listFree, value: headers)
      freeCurlList(symbol: listFree, value: proxyHeaders)
      cleanupEasy(symbol: easyCleanup, easy: easy)
      let resourceError = releaseResources(resources: resources)
      produce Err(SetupError(message: cleanupMessage(
        first: error.message,
        second: resourceError,
      )))
    },
    Ok(=maskGuard) => {
      let =threadStorage = makeThreadStorage()
      let created = createThread(
        thread: *threadStorage,
        attributes: defaultThreadAttributes,
        start: transferWorkerCallback,
        context: context,
      )
      restoreSignalMask(guard: maskGuard)
      produce if (created.value != 0) {
        endThreadStorage(of: threadStorage)
        freeCurlList(symbol: listFree, value: headers)
        freeCurlList(symbol: listFree, value: proxyHeaders)
        cleanupEasy(symbol: easyCleanup, easy: easy)
        let resourceError = releaseResources(resources: resources)
        produce Err(SetupError(message: cleanupMessage(
          first: "pthread_create failed with code " + inspect(created.value),
          second: resourceError,
        )))
      } else {
        let identity = createdThread(of: *threadStorage)
        endThreadStorage(of: threadStorage)
        produce Ok(RunningWorker(
          thread: Thread(identity: identity),
          resources: resources,
        ))
      }
    },
  }
}

function releaseTransferPipes(pipes: =TransferPipes): String {
  let TransferPipes(=body, =events, =cancel) = pipes
  return cleanupMessage(
    first: cleanupMessage(
      first: releaseRawPipe(pipe: body, subject: "HTTP body pipe"),
      second: releaseRawPipe(pipe: events, subject: "HTTP event pipe"),
    ),
    second: releaseRawPipe(pipe: cancel, subject: "HTTP cancellation pipe"),
  )
}

function cleanupMessage(first: String, second: String): String {
  return if (first == "") {
    produce second
  } else if (second == "") {
    produce first
  } else {
    produce first + "; " + second
  }
}

function joinWorker(thread: =Thread): void {
  let Thread(identity) = thread
  let joined = joinThread(thread: identity, output: noThreadOutput)
  if (joined.value != 0) {
    // A failed join leaves the foreign callback's liveness unknown. Releasing
    // any context storage here would create a use-after-free, while returning
    // it from a consuming API would silently lose authority. This is the one
    // truthful fatal boundary in the transfer lifecycle.
    return panic("pthread_join failed for live HTTP transfer with code "
      + inspect(joined.value))
  }
  return void
}

function closeCancelWriter(cancel: =CancelWriter): String {
  let CancelWriter(descriptor) = cancel
  let code = closeRaw(descriptor: descriptor)
  return if (code == 0) {
    produce ""
  } else {
    produce "closing HTTP cancellation pipe failed with errno " + inspect(code)
  }
}

function closeUnstartedDescriptors(
  bodyRead: RawDescriptor,
  bodyWrite: RawDescriptor,
  eventRead: RawDescriptor,
  eventWrite: RawDescriptor,
  cancelRead: RawDescriptor,
  cancelWrite: RawDescriptor,
): String {
  return cleanupMessage(
    first: cleanupMessage(
      first: cleanupMessage(
        first: closeRawMessage(descriptor: bodyRead, subject: "HTTP body read endpoint"),
        second: closeRawMessage(descriptor: bodyWrite, subject: "HTTP body write endpoint"),
      ),
      second: cleanupMessage(
        first: closeRawMessage(descriptor: eventRead, subject: "HTTP event read endpoint"),
        second: closeRawMessage(descriptor: eventWrite, subject: "HTTP event write endpoint"),
      ),
    ),
    second: cleanupMessage(
      first: closeRawMessage(descriptor: cancelRead, subject: "HTTP cancellation read endpoint"),
      second: closeRawMessage(descriptor: cancelWrite, subject: "HTTP cancellation write endpoint"),
    ),
  )
}

export function start(config: Config): =Start {
  return match invalidConfig(config: config) {
    Some(message) => KernelStartFailed(message: message),
    None => match transferDeadline(
      timeoutMilliseconds: config.timeoutMilliseconds,
    ) {
      Err(error) => KernelStartFailed(message: error.message),
      Ok(deadline) => startWithDeadline(config: config, deadline: deadline),
    },
  }
}

function startWithDeadline(config: Config, deadline: Int): =Start {
  return match openProvider(unused: 0) {
    Err(error) => KernelStartFailed(message: error.message),
    Ok(=openedProvider) => {
      let Provider(library, symbols) = openedProvider
      let =provider = Provider(library: library, symbols: symbols)
      produce match makeTransferPipes(unused: 0) {
        Err(error) => {
          releaseProvider(provider: provider)
          produce KernelStartFailed(message: error.message)
        },
        Ok(=pipes) => startWithPipes(
          config: config,
          deadline: deadline,
          symbols: symbols,
          provider: provider,
          pipes: pipes,
        ),
      }
    },
  }
}

function startWithPipes(
  config: Config,
  deadline: Int,
  symbols: CurlSymbols,
  provider: =Provider,
  pipes: =TransferPipes,
): =Start {
  return match prepareCurl(config: config, symbols: symbols) {
    Err(error) => {
      let pipeError = releaseTransferPipes(pipes: pipes)
      releaseProvider(provider: provider)
      produce KernelStartFailed(message: cleanupMessage(
        first: error.message,
        second: pipeError,
      ))
    },
    Ok(=prepared) => startPrepared(
      config: config,
      deadline: deadline,
      symbols: symbols,
      provider: provider,
      pipes: pipes,
      prepared: prepared,
    ),
  }
}

function startPrepared(
  config: Config,
  deadline: Int,
  symbols: CurlSymbols,
  provider: =Provider,
  pipes: =TransferPipes,
  prepared: =PreparedCurl,
): =Start {
  let TransferPipes(=bodyPipe, =eventPipe, =cancelPipe) = pipes
  let RawPipe(bodyRead, bodyWrite) = bodyPipe
  let RawPipe(eventRead, eventWrite) = eventPipe
  let RawPipe(cancelRead, cancelWrite) = cancelPipe
  return match makeResources(
    config: config,
    prepared: prepared,
    symbols: symbols,
    bodyDescriptor: bodyRead,
    eventDescriptor: eventWrite,
    cancelDescriptor: cancelRead,
    deadline: deadline,
  ) {
    Err(error) => {
      let closeError = closeUnstartedDescriptors(
        bodyRead: bodyRead,
        bodyWrite: bodyWrite,
        eventRead: eventRead,
        eventWrite: eventWrite,
        cancelRead: cancelRead,
        cancelWrite: cancelWrite,
      )
      releaseProvider(provider: provider)
      produce KernelStartFailed(message: cleanupMessage(
        first: error.message,
        second: closeError,
      ))
    },
    Ok(=running) => {
      let RunningWorker(=thread, =resources) = running
      produce KernelStarted(
        task: KernelTask(
          thread: thread,
          cancel: CancelWriter(descriptor: cancelWrite),
          provider: provider,
          resources: resources,
        ),
        body: stream.fromWriteDescriptor(descriptor: bodyWrite),
        events: stream.fromReadDescriptor(descriptor: eventRead),
      )
    },
  }
}

export function finish(task: =TransferTask): Finish {
  let KernelTask(=thread, =cancel, =provider, =resources) = task
  joinWorker(thread: thread)
  let cancelError = closeCancelWriter(cancel: cancel)
  let resourceError = releaseResources(resources: resources)
  releaseProvider(provider: provider)
  let message = cleanupMessage(first: cancelError, second: resourceError)
  return if (message == "") {
    produce KernelFinished
  } else {
    produce KernelFinishFailed(message: message)
  }
}

export function cancel(task: =TransferTask): Cancel {
  let KernelTask(=thread, =cancel, =provider, =resources) = task
  // Closing the only write authority makes the worker's cancellation poll
  // readable through HUP. No shared atomic state or registry is involved.
  let cancelError = closeCancelWriter(cancel: cancel)
  joinWorker(thread: thread)
  let resourceError = releaseResources(resources: resources)
  releaseProvider(provider: provider)
  let message = cleanupMessage(first: cancelError, second: resourceError)
  return if (message == "") {
    produce KernelCancelled
  } else {
    produce KernelCancelFailed(message: message)
  }
}

/// Decode the kernel's fixed-width failure payload. Keeping diagnostics here
/// gives the client and relay server one protocol definition while the foreign
/// worker transmits only bounded immediate integers.
export function failureMessage(payload: Bytes): String {
  if (bytes.length(of: payload) != 8) {
    return "invalid native transfer failure event"
  }
  return match bytes.readI32Be(of: payload, at: 0) {
    Err(_) => "invalid native transfer failure code",
    Ok(code) => failureMessageWithCode(payload: payload, code: code),
  }
}

function failureMessageWithCode(payload: Bytes, code: Int): String {
  return match bytes.readI32Be(of: payload, at: 4) {
    Err(_) => "invalid native transfer curl code",
    Ok(curl) => failureMessageWithCurl(code: code, curl: curl),
  }
}

function failureMessageWithCurl(code: Int, curl: Int): String {
  let message = match code {
    1 => "native transfer was cancelled",
    2 => "native transfer timed out",
    3 => "native transfer pipe operation failed",
    4 => "request body ended before its declared length",
    5 => "request body exceeded its configured transfer bound",
    6 => "response body exceeded its configured transfer bound",
    7 => "response headers exceeded their configured transfer bound",
    8 => "upstream emitted an invalid final response head",
    9 => "curl transfer initialization failed",
    10 => "curl transfer failed",
    11 => "native transfer arithmetic overflowed",
    _ => "native transfer failed with unknown code " + inspect(code),
  }
  return if (curl == 0) {
    produce message
  } else {
    produce message + " (curl code " + inspect(curl) + ")"
  }
}
