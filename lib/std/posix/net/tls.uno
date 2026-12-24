// posix:net/tls — linear TLS 1.2+ client and server streams over posix:net.
//
// OpenSSL 3 libssl is resolved with dlopen/dlsym and described only by its
// public opaque struct tags and exact function-pointer ABIs: no OpenSSL header
// and no link-time dependency. The TLS engine runs over two memory BIOs, so
// every ciphertext byte moves through the same bounded, timed posix:net reads
// and writes as plaintext. A linear TlsStream owns its SSL object (which holds
// its own reference to the SSL_CTX) and the connection registration; every
// terminal outcome releases them exactly once. The first TLS operation loads
// libssl for the whole process.
//
// `connect`, `connectClient` and `acceptServer` build a one-use SSL_CTX per
// connection. A linear ClientContext or ServerContext loads the trust store or
// server identity once and serves any number of connections.
//
// Clients always verify the peer chain (the system roots or an explicit PEM
// bundle) and the server identity: a DNS name must match a subjectAltName
// dNSName (no subject-CN fallback, no partial wildcards) and is sent as SNI;
// an IP literal must match an iPAddress SAN and is never sent as SNI.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import {
  type =Storage,
  type =Reservation,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import "uno:string" as string
import "posix:clock" as clock
import "posix:net" as net
import {
  type =Reactor,
  type Connection,
  type WaitTimeout,
  Readable,
  Writable,
  ReadableAndWritable,
} from "posix:net"
import "posix:net/tcp" as tcp
import { type =Socket, SocketDetached } from "posix:net/tcp"
import {
  type SystemError,
  SystemError,
  TimedOut,
  InvalidInput,
  ResourceLimit,
  Other,
} from "posix:system"

extern "<stdint.h>" for posix {}
extern "<stddef.h>" for posix {}

extern "<dlfcn.h>" for posix {
  type "int" as CInt(value: Int)
  type "long" as CLong(value: Int)
  type "unsigned int" as HostUInt(value: Int)
  type "unsigned long" as HostULong(value: Int)
  type "uint64_t" as HostU64(value: Int)
  type "size_t" as HostSize(value: Int)
  type "void *" as VoidPointer
  type "void *" as DynamicLibrary
  type "void *" as DynamicSymbol
  type "char *" as DynamicError
  type "char const *" as ConstText
  type "struct ssl_ctx_st *" as SslContextPointer
  type "struct ssl_st *" as SslPointer
  type "struct ssl_method_st const *" as SslMethodPointer
  type "struct x509_verify_param_st *" as VerifyParamPointer
  type "struct x509_st *" as CertificatePointer
  type "struct bio_st *" as BioPointer
  type "struct bio_method_st const *" as BioMethodPointer
  type "struct ossl_init_settings_st const *" as InitSettingsPointer
  type "struct x509_store_ctx_st *" as StoreContextPointer
  type "struct ssl_session_st *" as SessionPointer

  mutable view "void **" as SymbolTable {
    interpret as symbolTable(of: VoidPointer): SymbolTable
    get value as retainedLibrary(of: SymbolTable): DynamicLibrary
    set value as retainLibrary(of: SymbolTable, to: DynamicLibrary): void
    get index as cachedSymbol(of: SymbolTable, index: Int): DynamicSymbol
    set index as cacheSymbol(of: SymbolTable, index: Int, to: DynamicSymbol): void
  }

  constant "NULL" as nullVoid: VoidPointer
  constant "NULL" as nullLibrary: DynamicLibrary
  constant "NULL" as nullSymbol: DynamicSymbol
  constant "NULL" as nullDynamicError: DynamicError
  constant "NULL" as nullConstText: ConstText
  constant "NULL" as nullSslContext: SslContextPointer
  constant "NULL" as nullSsl: SslPointer
  constant "NULL" as nullSslMethod: SslMethodPointer
  constant "NULL" as nullVerifyParam: VerifyParamPointer
  constant "NULL" as nullCertificate: CertificatePointer
  constant "NULL" as nullBio: BioPointer
  constant "NULL" as nullBioMethod: BioMethodPointer
  constant "NULL" as nullInitSettings: InitSettingsPointer
  constant "NULL" as nullSession: SessionPointer
  constant "RTLD_NOW" as loadNow: CInt
  constant "RTLD_LOCAL" as loadLocal: CInt

  function "dlopen" as openLibrary(path: *String, mode: CInt): DynamicLibrary
  function "dlsym" as loadSymbol(library: DynamicLibrary, name: *String): DynamicSymbol
  function "dlerror" as loaderError(): DynamicError
  function "dlclose" as closeLibrary(library: DynamicLibrary): CInt

  function type "unsigned long (*)(void)" as =UnsignedLongFunction {
    symbol as unsignedLongFunction(of: DynamicSymbol): =UnsignedLongFunction
    call as callUnsignedLong(fn: *=UnsignedLongFunction): HostULong
    end as endUnsignedLong(fn: =UnsignedLongFunction): void
  }
  function type "int (*)(uint64_t, struct ossl_init_settings_st const *)" as =InitSslFunction {
    symbol as initSslFunction(of: DynamicSymbol): =InitSslFunction
    call as callInitSsl(fn: *=InitSslFunction, options: HostU64, settings: InitSettingsPointer): CInt
    end as endInitSsl(fn: =InitSslFunction): void
  }
  function type "struct ssl_method_st const *(*)(void)" as =MethodFunction {
    symbol as methodFunction(of: DynamicSymbol): =MethodFunction
    call as callMethod(fn: *=MethodFunction): SslMethodPointer
    end as endMethod(fn: =MethodFunction): void
  }
  function type "struct ssl_ctx_st *(*)(struct ssl_method_st const *)" as =ContextNewFunction {
    symbol as contextNewFunction(of: DynamicSymbol): =ContextNewFunction
    call as callContextNew(fn: *=ContextNewFunction, method: SslMethodPointer): SslContextPointer
    end as endContextNew(fn: =ContextNewFunction): void
  }
  function type "void (*)(struct ssl_ctx_st *)" as =ContextFreeFunction {
    symbol as contextFreeFunction(of: DynamicSymbol): =ContextFreeFunction
    call as callContextFree(fn: *=ContextFreeFunction, context: SslContextPointer): void
    end as endContextFree(fn: =ContextFreeFunction): void
  }
  function type "long (*)(struct ssl_ctx_st *, int, long, void *)" as =ContextControlFunction {
    symbol as contextControlFunction(of: DynamicSymbol): =ContextControlFunction
    call as callContextControl(fn: *=ContextControlFunction, context: SslContextPointer, command: CInt, argument: CLong, pointer: VoidPointer): CLong
    end as endContextControl(fn: =ContextControlFunction): void
  }
  function type "uint64_t (*)(struct ssl_ctx_st *, uint64_t)" as =ContextOptionsFunction {
    symbol as contextOptionsFunction(of: DynamicSymbol): =ContextOptionsFunction
    call as callContextOptions(fn: *=ContextOptionsFunction, context: SslContextPointer, options: HostU64): HostU64
    end as endContextOptions(fn: =ContextOptionsFunction): void
  }
  // SSL_verify_cb. Only ever NULL (OpenSSL's default chain verification),
  // obtained from the NULL symbol so the exact pointer type is preserved.
  function type "int (*)(int, struct x509_store_ctx_st *)" as =VerifyCallback {
    symbol as verifyCallback(of: DynamicSymbol): =VerifyCallback
    call as callVerifyCallback(fn: *=VerifyCallback, preverified: CInt, store: StoreContextPointer): CInt
    end as endVerifyCallback(fn: =VerifyCallback): void
  }
  function type "void (*)(struct ssl_ctx_st *, int, int (*)(int, struct x509_store_ctx_st *))" as =ContextVerifyFunction {
    symbol as contextVerifyFunction(of: DynamicSymbol): =ContextVerifyFunction
    call as callContextVerify(fn: *=ContextVerifyFunction, context: SslContextPointer, mode: CInt, callback: *=VerifyCallback): void
    end as endContextVerify(fn: =ContextVerifyFunction): void
  }
  function type "int (*)(struct ssl_ctx_st *, char const *, char const *)" as =LoadLocationsFunction {
    symbol as loadLocationsFunction(of: DynamicSymbol): =LoadLocationsFunction
    call as callLoadLocations(fn: *=LoadLocationsFunction, context: SslContextPointer, file: *String, directory: ConstText): CInt
    end as endLoadLocations(fn: =LoadLocationsFunction): void
  }
  function type "int (*)(struct ssl_ctx_st *)" as =ContextActionFunction {
    symbol as contextActionFunction(of: DynamicSymbol): =ContextActionFunction
    call as callContextAction(fn: *=ContextActionFunction, context: SslContextPointer): CInt
    end as endContextAction(fn: =ContextActionFunction): void
  }
  function type "int (*)(struct ssl_ctx_st *, char const *)" as =ContextFileFunction {
    symbol as contextFileFunction(of: DynamicSymbol): =ContextFileFunction
    call as callContextFile(fn: *=ContextFileFunction, context: SslContextPointer, path: *String): CInt
    end as endContextFile(fn: =ContextFileFunction): void
  }
  function type "int (*)(struct ssl_ctx_st *, char const *, int)" as =ContextTypedFileFunction {
    symbol as contextTypedFileFunction(of: DynamicSymbol): =ContextTypedFileFunction
    call as callContextTypedFile(fn: *=ContextTypedFileFunction, context: SslContextPointer, path: *String, kind: CInt): CInt
    end as endContextTypedFile(fn: =ContextTypedFileFunction): void
  }
  function type "struct ssl_st *(*)(struct ssl_ctx_st *)" as =SslNewFunction {
    symbol as sslNewFunction(of: DynamicSymbol): =SslNewFunction
    call as callSslNew(fn: *=SslNewFunction, context: SslContextPointer): SslPointer
    end as endSslNew(fn: =SslNewFunction): void
  }
  function type "void (*)(struct ssl_st *)" as =SslFreeFunction {
    symbol as sslFreeFunction(of: DynamicSymbol): =SslFreeFunction
    call as callSslFree(fn: *=SslFreeFunction, ssl: SslPointer): void
    end as endSslFree(fn: =SslFreeFunction): void
  }
  function type "int (*)(struct ssl_st *)" as =SslActionFunction {
    symbol as sslActionFunction(of: DynamicSymbol): =SslActionFunction
    call as callSslAction(fn: *=SslActionFunction, ssl: SslPointer): CInt
    end as endSslAction(fn: =SslActionFunction): void
  }
  function type "int (*)(struct ssl_st const *, int)" as =SslErrorFunction {
    symbol as sslErrorFunction(of: DynamicSymbol): =SslErrorFunction
    call as callSslError(fn: *=SslErrorFunction, ssl: SslPointer, result: CInt): CInt
    end as endSslError(fn: =SslErrorFunction): void
  }
  // SSL_ctrl's `void *` argument, spelled for its only use here: the SNI
  // host name (an ABI-identical `char const *`).
  function type "long (*)(struct ssl_st *, int, long, char const *)" as =SslControlFunction {
    symbol as sslControlFunction(of: DynamicSymbol): =SslControlFunction
    call as callSslControl(fn: *=SslControlFunction, ssl: SslPointer, command: CInt, argument: CLong, pointer: *String): CLong
    end as endSslControl(fn: =SslControlFunction): void
  }
  function type "void (*)(struct ssl_st *, unsigned int)" as =HostFlagsFunction {
    symbol as hostFlagsFunction(of: DynamicSymbol): =HostFlagsFunction
    call as callHostFlags(fn: *=HostFlagsFunction, ssl: SslPointer, flags: HostUInt): void
    end as endHostFlags(fn: =HostFlagsFunction): void
  }
  function type "int (*)(struct ssl_st *, char const *)" as =SetHostFunction {
    symbol as setHostFunction(of: DynamicSymbol): =SetHostFunction
    call as callSetHost(fn: *=SetHostFunction, ssl: SslPointer, host: *String): CInt
    end as endSetHost(fn: =SetHostFunction): void
  }
  function type "struct x509_verify_param_st *(*)(struct ssl_st *)" as =GetParamFunction {
    symbol as getParamFunction(of: DynamicSymbol): =GetParamFunction
    call as callGetParam(fn: *=GetParamFunction, ssl: SslPointer): VerifyParamPointer
    end as endGetParam(fn: =GetParamFunction): void
  }
  function type "int (*)(struct x509_verify_param_st *, char const *)" as =SetIpFunction {
    symbol as setIpFunction(of: DynamicSymbol): =SetIpFunction
    call as callSetIp(fn: *=SetIpFunction, parameters: VerifyParamPointer, address: *String): CInt
    end as endSetIp(fn: =SetIpFunction): void
  }
  function type "int (*)(struct ssl_st *, void *, int)" as =SslReadFunction {
    symbol as sslReadFunction(of: DynamicSymbol): =SslReadFunction
    call as callSslRead(fn: *=SslReadFunction, ssl: SslPointer, destination: *Storage, capacity: CInt): CInt
    end as endSslRead(fn: =SslReadFunction): void
  }
  function type "int (*)(struct ssl_st *, void const *, int)" as =SslWriteFunction {
    symbol as sslWriteFunction(of: DynamicSymbol): =SslWriteFunction
    call as callSslWrite(fn: *=SslWriteFunction, ssl: SslPointer, source: *Bytes, length: CInt): CInt
    end as endSslWrite(fn: =SslWriteFunction): void
  }
  function type "long (*)(struct ssl_st const *)" as =VerifyResultFunction {
    symbol as verifyResultFunction(of: DynamicSymbol): =VerifyResultFunction
    call as callVerifyResult(fn: *=VerifyResultFunction, ssl: SslPointer): CLong
    end as endVerifyResult(fn: =VerifyResultFunction): void
  }
  function type "struct x509_st *(*)(struct ssl_st const *)" as =PeerCertificateFunction {
    symbol as peerCertificateFunction(of: DynamicSymbol): =PeerCertificateFunction
    call as callPeerCertificate(fn: *=PeerCertificateFunction, ssl: SslPointer): CertificatePointer
    end as endPeerCertificate(fn: =PeerCertificateFunction): void
  }
  function type "void (*)(void)" as =ClearErrorsFunction {
    symbol as clearErrorsFunction(of: DynamicSymbol): =ClearErrorsFunction
    call as callClearErrors(fn: *=ClearErrorsFunction): void
    end as endClearErrors(fn: =ClearErrorsFunction): void
  }
  function type "char const *(*)(unsigned long)" as =ReasonTextFunction {
    symbol as reasonTextFunction(of: DynamicSymbol): =ReasonTextFunction
    call as callReasonText(fn: *=ReasonTextFunction, code: HostULong): ConstText
    end as endReasonText(fn: =ReasonTextFunction): void
  }
  function type "char const *(*)(long)" as =VerifyTextFunction {
    symbol as verifyTextFunction(of: DynamicSymbol): =VerifyTextFunction
    call as callVerifyText(fn: *=VerifyTextFunction, code: CLong): ConstText
    end as endVerifyText(fn: =VerifyTextFunction): void
  }
  function type "struct bio_method_st const *(*)(void)" as =BioMethodFunction {
    symbol as bioMethodFunction(of: DynamicSymbol): =BioMethodFunction
    call as callBioMethod(fn: *=BioMethodFunction): BioMethodPointer
    end as endBioMethod(fn: =BioMethodFunction): void
  }
  function type "struct bio_st *(*)(struct bio_method_st const *)" as =BioNewFunction {
    symbol as bioNewFunction(of: DynamicSymbol): =BioNewFunction
    call as callBioNew(fn: *=BioNewFunction, method: BioMethodPointer): BioPointer
    end as endBioNew(fn: =BioNewFunction): void
  }
  function type "int (*)(struct bio_st *)" as =BioFreeFunction {
    symbol as bioFreeFunction(of: DynamicSymbol): =BioFreeFunction
    call as callBioFree(fn: *=BioFreeFunction, bio: BioPointer): CInt
    end as endBioFree(fn: =BioFreeFunction): void
  }
  function type "int (*)(struct bio_st *, void *, int)" as =BioReadFunction {
    symbol as bioReadFunction(of: DynamicSymbol): =BioReadFunction
    call as callBioRead(fn: *=BioReadFunction, bio: BioPointer, destination: *Storage, capacity: CInt): CInt
    end as endBioRead(fn: =BioReadFunction): void
  }
  function type "int (*)(struct bio_st *, void const *, int)" as =BioWriteFunction {
    symbol as bioWriteFunction(of: DynamicSymbol): =BioWriteFunction
    call as callBioWrite(fn: *=BioWriteFunction, bio: BioPointer, source: *Bytes, length: CInt): CInt
    end as endBioWrite(fn: =BioWriteFunction): void
  }
  function type "size_t (*)(struct bio_st *)" as =BioPendingFunction {
    symbol as bioPendingFunction(of: DynamicSymbol): =BioPendingFunction
    call as callBioPending(fn: *=BioPendingFunction, bio: BioPointer): HostSize
    end as endBioPending(fn: =BioPendingFunction): void
  }
  function type "void (*)(struct ssl_st *, struct bio_st *, struct bio_st *)" as =SetBioFunction {
    symbol as setBioFunction(of: DynamicSymbol): =SetBioFunction
    call as callSetBio(fn: *=SetBioFunction, ssl: SslPointer, read: BioPointer, write: BioPointer): void
    end as endSetBio(fn: =SetBioFunction): void
  }
  function type "struct ssl_session_st *(*)(struct ssl_st *)" as =GetSessionFunction {
    symbol as getSessionFunction(of: DynamicSymbol): =GetSessionFunction
    call as callGetSession(fn: *=GetSessionFunction, ssl: SslPointer): SessionPointer
    end as endGetSession(fn: =GetSessionFunction): void
  }
  function type "int (*)(struct ssl_st *, struct ssl_session_st *)" as =SetSessionFunction {
    symbol as setSessionFunction(of: DynamicSymbol): =SetSessionFunction
    call as callSetSession(fn: *=SetSessionFunction, ssl: SslPointer, session: SessionPointer): CInt
    end as endSetSession(fn: =SetSessionFunction): void
  }
  function type "int (*)(struct ssl_session_st const *)" as =SessionQueryFunction {
    symbol as sessionQueryFunction(of: DynamicSymbol): =SessionQueryFunction
    call as callSessionQuery(fn: *=SessionQueryFunction, session: SessionPointer): CInt
    end as endSessionQuery(fn: =SessionQueryFunction): void
  }
  function type "void (*)(struct ssl_session_st *)" as =SessionFreeFunction {
    symbol as sessionFreeFunction(of: DynamicSymbol): =SessionFreeFunction
    call as callSessionFree(fn: *=SessionFreeFunction, session: SessionPointer): void
    end as endSessionFree(fn: =SessionFreeFunction): void
  }
}

extern "<stdlib.h>" for posix {
  function "calloc" as hostAllocateZeroed(count: HostSize, size: HostSize): VoidPointer
  function "malloc" as hostAllocate(capacity: HostSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<pthread.h>" for posix {
  type "pthread_mutexattr_t const *" as MutexAttributes

  mutable view "pthread_mutex_t *" as Mutex {
    interpret as mutexAt(of: VoidPointer): Mutex
  }

  constant "sizeof(pthread_mutex_t)" as mutexBytes: HostSize
  constant "NULL" as defaultMutexAttributes: MutexAttributes

  function "pthread_mutex_init" as initializeMutex(mutex: Mutex, attributes: MutexAttributes): CInt
  function "pthread_mutex_lock" as lockMutex(mutex: Mutex): CInt
  function "pthread_mutex_unlock" as unlockMutex(mutex: Mutex): CInt
}

extern "<string.h>" for posix {
  function "memset" as hostFill(destination: *Storage, value: CInt, count: HostSize): void
  function "memcpy" as hostCopyText(destination: *Storage, source: ConstText, count: HostSize): void
  function "strlen" as hostTextLength(text: ConstText): HostSize
}

export type TlsError =
  /// OpenSSL 3 libssl could not be loaded or initialized.
  | TlsUnavailable(message: String)
  /// Invalid configuration, or a trust bundle, certificate chain, or private
  /// key that OpenSSL rejected.
  | TlsConfigurationFailed(message: String)
  | TlsHandshakeFailed(message: String)
  /// The peer chain or identity failed verification. `code` is the OpenSSL
  /// X509_V_ERR_* value (for example 62 for a hostname mismatch).
  | TlsVerificationFailed(code: Int, message: String)
  /// A record-layer failure after the handshake, including a TCP close
  /// without close_notify (a possible truncation attack).
  | TlsProtocolFailed(message: String)
  | TlsTransportFailed(error: SystemError)

/// Client policy. TLS 1.2 is the minimum version; chain and identity
/// verification cannot be disabled. `caBundlePath` replaces the system roots
/// with an explicit PEM bundle.
export type ClientConfig = ClientConfig(
  private serverName: String,
  private caBundlePath: Option<String>,
)

/// Server identity: a PEM chain (leaf first) and its PEM private key,
/// validated by `serverConfig` and reloaded for each accepted connection.
export type ServerConfig = ServerConfig(
  private certificateChainPath: String,
  private privateKeyPath: String,
)

/// Raw OpenSSL objects for one session. Private and only ever carried by
/// the linear TlsStream, which is the single owner that releases them.
/// SSL_new takes its own SSL_CTX reference and SSL_free drops it, so `context`
/// is only an identity here: valid while `ssl` lives, never freed through it.
type Engine = Engine(
  symbols: Symbols,
  context: SslContextPointer,
  endpoint: Endpoint,
  ssl: SslPointer,
  input: BioPointer,
  output: BioPointer,
)

export type =TlsStream = TlsStream(
  private engine: Engine,
  private reactor: =Reactor,
  private connection: Connection,
)

/// A reusable client SSL_CTX: the trust store is loaded once, and server
/// names are bound to each connection, never to the context. It also owns the
/// resumable sessions kept by `closeWithContext`. A context and its streams
/// may be closed in either order.
export type =ClientContext = ClientContext(
  private symbols: Symbols,
  private context: SslContextPointer,
  private sessions: List<ResumableSession>,
)

/// A reusable server SSL_CTX: the certificate chain and private key are loaded
/// once. A rotated certificate takes effect only in a newly opened context.
export type =ServerContext = ServerContext(
  private symbols: Symbols,
  private context: SslContextPointer,
)

/// One owned SSL_SESSION reference. OpenSSL does not verify the certificate
/// again when it resumes a session, so a session is only ever offered to the
/// server name it was verified for.
type ResumableSession = ResumableSession(serverName: String, session: SessionPointer)

export type =ClientContextStep =
  | ClientContextConnected(context: =ClientContext, stream: =TlsStream)
  /// The connection is closed and its TLS resources are released; the context
  /// remains usable.
  | ClientContextConnectFailed(context: =ClientContext, reactor: =Reactor, error: TlsError)

export type =ServerContextStep =
  | ServerContextAccepted(context: =ServerContext, stream: =TlsStream)
  /// The connection is closed and its TLS resources are released; the context
  /// remains usable.
  | ServerContextAcceptFailed(context: =ServerContext, reactor: =Reactor, error: TlsError)

/// The stream and its reactor are released whatever `result` reports.
export type =ContextCloseStep = ClosedWithContext(
  context: =ClientContext,
  result: Result<TlsClosed, TlsError>,
)

export type =IdleStep =
  | TlsIdle(stream: =TlsStream)
  /// The peer closed the session, sent data, or failed. The connection is
  /// closed and its TLS resources are released.
  | TlsNotIdle(reactor: =Reactor, error: TlsError)

export type =ClientConnectStep =
  | ClientConnected(stream: =TlsStream)
  /// The socket, its reactor, and every TLS resource are already released.
  | ClientConnectFailed(error: TlsError)

export type =ServerAcceptStep =
  | ServerAccepted(stream: =TlsStream)
  /// The connection is closed and every TLS resource is released; the
  /// reactor (which may still own a listener) is returned.
  | ServerAcceptFailed(reactor: =Reactor, error: TlsError)

export type =ReadStep =
  | TlsData(stream: =TlsStream, bytes: Bytes)
  /// The peer sent close_notify. No more data will arrive; `close` the stream.
  | TlsEnd(stream: =TlsStream)
  /// The connection is closed and TLS resources are released; the reactor
  /// is returned to its owner.
  | TlsReadFailed(reactor: =Reactor, error: TlsError)

export type =ReadTimeoutStep =
  | TlsReadData(stream: =TlsStream, data: Bytes)
  /// The deadline passed while waiting for input: every record produced so far
  /// was sent and no plaintext was withheld, so the stream stays usable.
  | TlsReadTimedOut(stream: =TlsStream)
  | TlsReadEof(stream: =TlsStream)
  /// TLS resources and the connection registration are gone. This includes a
  /// deadline that passed while sending, which may have cut a record short.
  | TlsReadTimeoutFailed(reactor: =Reactor, error: TlsError)

export type =WriteStep =
  | TlsWritten(stream: =TlsStream)
  | TlsWriteFailed(reactor: =Reactor, error: TlsError)

/// Whether the reactor also watches the connection for writability.
type WriteInterest =
  | AwaitingWrite
  | AwaitingRead

/// Linear full-duplex TLS write-while-reading state. Encrypts and flushes
/// `contents` while simultaneously draining and decrypting incoming records
/// whenever TCP write backpressure occurs, preventing deadlocks on large
/// pipelined exchanges.
export type =TlsExchange = TlsExchange(
  private stream: =TlsStream,
  private contents: Bytes,
  private writeOffset: Int,
  private pendingCiphertext: Bytes,
  private pendingOffset: Int,
  private interest: WriteInterest,
  private timeoutMilliseconds: Int,
  private idleBudget: Budget,
)

export type =ExchangeStartStep =
  | TlsExchangeStarted(exchange: =TlsExchange)
  | TlsExchangeStartFailed(reactor: =Reactor, error: TlsError)

export type =ExchangeStep =
  | TlsExchangeData(exchange: =TlsExchange, bytes: Bytes)
  | TlsExchangeWritten(stream: =TlsStream)
  /// The peer sent TLS `close_notify` before the exchange finished writing;
  /// TLS resources and the connection registration are released and the
  /// reactor is returned to its owner.
  | TlsExchangeEof(reactor: =Reactor)
  | TlsExchangeFailed(reactor: =Reactor, error: TlsError)

type PendingCiphertext = PendingCiphertext(
  bytes: Bytes,
  offset: Int,
)

export type =ConnectionCloseStep =
  | TlsConnectionClosed(reactor: =Reactor)
  | TlsConnectionCloseFailed(reactor: =Reactor, error: TlsError)

export type TlsClosed = | TlsClosed

/// What an SSL_CTX is configured with; shared by every connection it serves.
type ContextRole =
  | ClientTrust(caBundlePath: Option<String>)
  | ServerIdentity(certificateChainPath: String, privateKeyPath: String)

/// This side of one connection.
type Endpoint =
  | ClientOf(serverName: String)
  | ServerSide

type OpenedContext = OpenedContext(symbols: Symbols, context: SslContextPointer)

type Symbols = Symbols(
  clientMethod: DynamicSymbol,
  serverMethod: DynamicSymbol,
  contextNew: DynamicSymbol,
  contextFree: DynamicSymbol,
  contextControl: DynamicSymbol,
  contextOptions: DynamicSymbol,
  contextSetVerify: DynamicSymbol,
  contextLoadLocations: DynamicSymbol,
  contextDefaultPaths: DynamicSymbol,
  contextUseChain: DynamicSymbol,
  contextUseKey: DynamicSymbol,
  contextCheckKey: DynamicSymbol,
  sslNew: DynamicSymbol,
  sslFree: DynamicSymbol,
  sslControl: DynamicSymbol,
  sslSetHostFlags: DynamicSymbol,
  sslSetHost: DynamicSymbol,
  sslGetParam: DynamicSymbol,
  paramSetIp: DynamicSymbol,
  sslConnect: DynamicSymbol,
  sslAccept: DynamicSymbol,
  sslRead: DynamicSymbol,
  sslWrite: DynamicSymbol,
  sslShutdown: DynamicSymbol,
  sslGetError: DynamicSymbol,
  sslVerifyResult: DynamicSymbol,
  sslPeerCertificate: DynamicSymbol,
  errorClear: DynamicSymbol,
  errorPeekLast: DynamicSymbol,
  errorReason: DynamicSymbol,
  verifyText: DynamicSymbol,
  bioMemory: DynamicSymbol,
  bioNew: DynamicSymbol,
  bioFree: DynamicSymbol,
  bioRead: DynamicSymbol,
  bioWrite: DynamicSymbol,
  bioPending: DynamicSymbol,
  sslSetBio: DynamicSymbol,
  sslGetSession: DynamicSymbol,
  sslSetSession: DynamicSymbol,
  sessionResumable: DynamicSymbol,
  sessionFree: DynamicSymbol,
)

type HandshakeRole =
  | ServerRole
  | ClientRole

/// One SSL_* operation that the driver repeats until it completes, feeding
/// ciphertext between the memory BIOs and the connection.
type Action =
  | Handshake(role: HandshakeRole)
  | ReceivePlain(maximumBytes: Int)
  | SendPlain(contents: Bytes)
  | SendCloseNotify

/// Whether the peer's close_notify has also arrived.
type ShutdownProgress =
  | ShutdownComplete
  | ShutdownOneSided

type Outcome =
  | Completed
  | Received(bytes: Bytes)
  | PeerClosed
  | ShutdownSent(progress: ShutdownProgress)

type Attempt = Attempt(result: Int, received: Option<Bytes>)

type =DriveStep =
  | Driven(stream: =TlsStream, outcome: Outcome)
  /// The session must not be used again; the caller releases it.
  | DriveFailed(stream: =TlsStream, error: TlsError)

/// One SSL_* attempt with all of its output sent.
type =AdvanceStep =
  | Advanced(stream: =TlsStream, outcome: Outcome)
  /// The operation needs ciphertext from the peer before it can continue.
  | InputNeeded(stream: =TlsStream)
  /// The session must not be used again; the caller releases it.
  | AdvanceFailed(stream: =TlsStream, error: TlsError)

type =FeedStep =
  | Fed(stream: =TlsStream)
  /// Nothing was read, so the session is unchanged.
  | FeedTimedOut(stream: =TlsStream)
  /// The session must not be used again; the caller releases it.
  | FeedFailed(stream: =TlsStream, error: TlsError)

type =WireReadStep =
  | WireData(reactor: =Reactor, bytes: Bytes)
  | WireEnd(reactor: =Reactor)
  /// The operation's own deadline passed. A connection the kernel timed out
  /// (ETIMEDOUT) is WireReadFailed.
  | WireReadTimedOut(reactor: =Reactor)
  | WireReadFailed(reactor: =Reactor, error: SystemError)

type =WireWriteStep =
  | WireWritten(reactor: =Reactor)
  | WireWriteFailed(reactor: =Reactor, error: SystemError)

type =HandshakeStep =
  | HandshakeCompleted(stream: =TlsStream)
  | HandshakeFailed(reactor: =Reactor, error: TlsError)

type =ShutdownStep =
  | ShutdownClean(stream: =TlsStream)
  | ShutdownFailed(stream: =TlsStream, error: TlsError)

type =Buffer = Buffer(storage: =Storage, reservation: =Reservation, capacity: Int)

type =BufferStep =
  | BufferReady(buffer: =Buffer)
  | BufferUnavailable

let sslCandidates: List<String> = [
  "/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib",
  "/opt/homebrew/lib/libssl.3.dylib",
  "/usr/local/opt/openssl@3/lib/libssl.3.dylib",
  "/usr/local/lib/libssl.3.dylib",
  "libssl.3.dylib",
  "libssl.dylib",
  "libssl.so.3",
  "libssl.so",
]

// OPENSSL_VERSION_NUMBER for 3.0.0: 0x30000000.
let minimumOpenSslVersion: Int = 805306368
// SSL_CTRL_SET_MIN_PROTO_VERSION and TLS1_2_VERSION.
let controlMinimumVersion: Int = 123
let tls12Version: Int = 771
// SSL_CTRL_MODE and SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER: a retried SSL_write
// may present the same bytes from a different address.
let controlMode: Int = 33
let modeAcceptMovingWriteBuffer: Int = 2
// SSL_CTRL_SET_SESS_CACHE_SIZE and SSL_CTRL_SET_SESS_CACHE_MODE. Client
// sessions are owned by ClientContext, so OpenSSL's own client-side cache is
// off. Session tickets do not depend on the cache.
let controlSessionCacheSize: Int = 42
let controlSessionCacheMode: Int = 44
let sessionCacheOff: Int = 0
let sessionCacheServer: Int = 2
let serverSessionCacheEntries: Int = 1024
let maximumResumableSessions: Int = 64
// SSL_OP_NO_RENEGOTIATION, SSL_OP_BIT(30) in OpenSSL 3 <openssl/ssl.h>:
// refuse TLS 1.2 renegotiation in both directions.
let optionNoRenegotiation: Int = 1073741824
// SSL_CTRL_SET_TLSEXT_HOSTNAME with TLSEXT_NAMETYPE_host_name.
let controlServerName: Int = 55
// X509_CHECK_FLAG_NEVER_CHECK_SUBJECT | X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS.
let strictHostFlags: Int = 36
let verifyPeer: Int = 1
let fileTypePem: Int = 1
let errorWantRead: Int = 2
let errorWantWrite: Int = 3
let errorZeroReturn: Int = 6
let wireReadBytes: Int = 65536
let plainWriteChunk: Int = 65536
let flushChunk: Int = 1048576
let maximumReadBytes: Int = 16777216
let closeNotifyWriteMilliseconds: Int = 1000
let closeNotifyWaitMilliseconds: Int = 250
let idleProbeMilliseconds: Int = 1000

function hasNul(value: String): Int {
  return if (string.contains(of: value, substring: "\u{0}")) {
    produce 1
  } else {
    produce 0
  }
}

function invalidPath(value: String): Int {
  return if (string.length(of: value) == 0 || hasNul(value: value) == 1) {
    produce 1
  } else {
    produce 0
  }
}

/// `serverName` is the DNS name or IP literal the certificate must name. A
/// bracketed IPv6 literal is not accepted; pass `::1`, not `[::1]`.
export function clientConfig(
  serverName: String,
  caBundlePath: Option<String>,
): Result<ClientConfig, TlsError> {
  let name = try validServerName(serverName: serverName)
  let trust = try validBundlePath(caBundlePath: caBundlePath)
  return Ok(ClientConfig(serverName: name, caBundlePath: trust))
}

function validBundlePath(caBundlePath: Option<String>): Result<Option<String>, TlsError> {
  return match caBundlePath {
    None => Ok(None),
    Some(path) => if (invalidPath(value: path) == 1) {
      produce Err(TlsConfigurationFailed(
        message: "TLS CA bundle path must be non-empty and NUL-free",
      ))
    } else {
      produce Ok(Some(path))
    },
  }
}

function validServerName(serverName: String): Result<String, TlsError> {
  let length = string.length(of: serverName)
  if (length == 0 || length > 253 || hasNul(value: serverName) == 1) {
    return Err(TlsConfigurationFailed(
      message: "TLS server name must be 1..253 characters without NUL",
    ))
  }
  if (string.contains(of: serverName, substring: "*")
    || string.contains(of: serverName, substring: "[")
    || string.contains(of: serverName, substring: " ")) {
    return Err(TlsConfigurationFailed(
      message: "TLS server name must be a host name or an unbracketed IP literal",
    ))
  }
  // RFC 6066 section 3: SNI carries no trailing dot, and an empty label can
  // never match a certificate name.
  let last = match length - 1 {
    Ok(index) => index,
    Err(_) => 0,
  }
  if (string.slice(of: serverName, from: last, to: length) == "."
    || string.slice(of: serverName, from: 0, to: 1) == "."
    || string.contains(of: serverName, substring: "..")) {
    return Err(TlsConfigurationFailed(
      message: "TLS server name must not have a trailing dot or an empty label",
    ))
  }
  return Ok(serverName)
}

export function serverConfig(
  certificateChainPath: String,
  privateKeyPath: String,
): Result<ServerConfig, TlsError> {
  if (invalidPath(value: certificateChainPath) == 1 || invalidPath(value: privateKeyPath) == 1) {
    return Err(TlsConfigurationFailed(
      message: "TLS certificate chain and private key paths must be non-empty and NUL-free",
    ))
  }
  // Load the identity once now, so a missing file or mismatched key fails at
  // startup instead of on the first accepted connection.
  let opened = try openContext(role: ServerIdentity(
    certificateChainPath: certificateChainPath,
    privateKeyPath: privateKeyPath,
  ))
  freeContext(symbols: opened.symbols, context: opened.context)
  return Ok(ServerConfig(
    certificateChainPath: certificateChainPath,
    privateKeyPath: privateKeyPath,
  ))
}

function loaderMode(): CInt {
  return match loadNow.value + loadLocal.value {
    Ok(value) => CInt(value: value),
    Err(_) => loadNow,
  }
}

/// `dlopen` counts references. A library that cannot be closed stays loaded,
/// which keeps its mapping in memory and changes no result.
function releaseLibrary(library: DynamicLibrary): void {
  return match closeLibrary(library: library).value {
    0 => void,
    _ => void,
  }
}

/// `dlerror` forgets the failure it reports, so one read leaves only the next
/// loader call's own failure pending.
function clearLoaderError(): void {
  return match loaderError() == nullDynamicError {
    true => void,
    false => void,
  }
}

function openFirstLibrary(candidates: List<String>): Result<DynamicLibrary, TlsError> {
  return match candidates {
    [] => Err(TlsUnavailable(message: "OpenSSL 3 libssl is unavailable")),
    [candidate, ...rest] => {
      // dlerror state is thread-local; clear it so only this call is observed.
      clearLoaderError()
      let library = openLibrary(path: *candidate, mode: loaderMode())
      let failure = loaderError()
      if (library != nullLibrary && failure == nullDynamicError) {
        produce Ok(library)
      } else {
        if (library != nullLibrary) {
          releaseLibrary(library: library)
        }
        produce openFirstLibrary(candidates: rest)
      }
    },
  }
}

function symbol(library: DynamicLibrary, name: String): Result<DynamicSymbol, TlsError> {
  clearLoaderError()
  let found = loadSymbol(library: library, name: *name)
  let failure = loaderError()
  return if (found != nullSymbol && failure == nullDynamicError) {
    produce Ok(found)
  } else {
    produce Err(TlsUnavailable(message: "OpenSSL 3 libssl is missing required symbol " + name))
  }
}

/// Intentional process-lifetime table: slot 0 is the retained libssl handle and
/// slots 1..42 are the symbols resolved from it. The handle is written last, so
/// it is NULL until every other slot is valid, and a failed load is retried by
/// the next TLS operation. Importing this module only allocates the table.
/// Only `openSsl` may reach it, holding `openSslMutex`.
let openSslTable: SymbolTable = allocateSymbolTable(slots: 43)
let openSslMutex: Mutex = createMutex(size: mutexBytes)

/// NULL when the host cannot provide a mutex; the first use reports it.
function createMutex(size: HostSize): Mutex {
  let storage = hostAllocateZeroed(count: HostSize(value: 1), size: size)
  if (storage == nullVoid) {
    return mutexAt(of: nullVoid)
  }
  let mutex = mutexAt(of: storage)
  return initializeMutex(mutex: mutex, attributes: defaultMutexAttributes).value == 0 ? mutex : mutexAt(of: nullVoid)
}

/// NULL when the host is out of memory; the first use reports it.
function allocateSymbolTable(slots: Int): SymbolTable {
  return symbolTable(of: hostAllocateZeroed(count: HostSize(value: slots), size: HostSize(value: 8)))
}

function cached(library: DynamicLibrary, slot: Int, name: String): Result<DynamicSymbol, TlsError> {
  if (retainedLibrary(of: openSslTable) == library) {
    return Ok(cachedSymbol(of: openSslTable, index: slot))
  }
  let found = try symbol(library: library, name: name)
  cacheSymbol(of: openSslTable, index: slot, to: found)
  return Ok(found)
}

// dlsym on the libssl handle also searches its libcrypto dependency.
function loadSymbols(library: DynamicLibrary): Result<Symbols, TlsError> {
  let clientMethod = try cached(library: library, slot: 1, name: "TLS_client_method")
  let serverMethod = try cached(library: library, slot: 2, name: "TLS_server_method")
  let contextNew = try cached(library: library, slot: 3, name: "SSL_CTX_new")
  let contextFree = try cached(library: library, slot: 4, name: "SSL_CTX_free")
  let contextControl = try cached(library: library, slot: 5, name: "SSL_CTX_ctrl")
  let contextOptions = try cached(library: library, slot: 6, name: "SSL_CTX_set_options")
  let contextSetVerify = try cached(library: library, slot: 7, name: "SSL_CTX_set_verify")
  let contextLoadLocations = try cached(library: library, slot: 8, name: "SSL_CTX_load_verify_locations")
  let contextDefaultPaths = try cached(library: library, slot: 9, name: "SSL_CTX_set_default_verify_paths")
  let contextUseChain = try cached(library: library, slot: 10, name: "SSL_CTX_use_certificate_chain_file")
  let contextUseKey = try cached(library: library, slot: 11, name: "SSL_CTX_use_PrivateKey_file")
  let contextCheckKey = try cached(library: library, slot: 12, name: "SSL_CTX_check_private_key")
  let sslNew = try cached(library: library, slot: 13, name: "SSL_new")
  let sslFree = try cached(library: library, slot: 14, name: "SSL_free")
  let sslControl = try cached(library: library, slot: 15, name: "SSL_ctrl")
  let sslSetHostFlags = try cached(library: library, slot: 16, name: "SSL_set_hostflags")
  let sslSetHost = try cached(library: library, slot: 17, name: "SSL_set1_host")
  let sslGetParam = try cached(library: library, slot: 18, name: "SSL_get0_param")
  let paramSetIp = try cached(library: library, slot: 19, name: "X509_VERIFY_PARAM_set1_ip_asc")
  let sslConnect = try cached(library: library, slot: 20, name: "SSL_connect")
  let sslAccept = try cached(library: library, slot: 21, name: "SSL_accept")
  let sslRead = try cached(library: library, slot: 22, name: "SSL_read")
  let sslWrite = try cached(library: library, slot: 23, name: "SSL_write")
  let sslShutdown = try cached(library: library, slot: 24, name: "SSL_shutdown")
  let sslGetError = try cached(library: library, slot: 25, name: "SSL_get_error")
  let sslVerifyResult = try cached(library: library, slot: 26, name: "SSL_get_verify_result")
  let sslPeerCertificate = try cached(library: library, slot: 27, name: "SSL_get0_peer_certificate")
  let errorClear = try cached(library: library, slot: 28, name: "ERR_clear_error")
  let errorPeekLast = try cached(library: library, slot: 29, name: "ERR_peek_last_error")
  let errorReason = try cached(library: library, slot: 30, name: "ERR_reason_error_string")
  let verifyText = try cached(library: library, slot: 31, name: "X509_verify_cert_error_string")
  let bioMemory = try cached(library: library, slot: 32, name: "BIO_s_mem")
  let bioNew = try cached(library: library, slot: 33, name: "BIO_new")
  let bioFree = try cached(library: library, slot: 34, name: "BIO_free")
  let bioRead = try cached(library: library, slot: 35, name: "BIO_read")
  let bioWrite = try cached(library: library, slot: 36, name: "BIO_write")
  let bioPending = try cached(library: library, slot: 37, name: "BIO_ctrl_pending")
  let sslSetBio = try cached(library: library, slot: 38, name: "SSL_set_bio")
  let sslGetSession = try cached(library: library, slot: 39, name: "SSL_get1_session")
  let sslSetSession = try cached(library: library, slot: 40, name: "SSL_set_session")
  let sessionResumable = try cached(library: library, slot: 41, name: "SSL_SESSION_is_resumable")
  let sessionFree = try cached(library: library, slot: 42, name: "SSL_SESSION_free")
  return Ok(Symbols(
    clientMethod: clientMethod,
    serverMethod: serverMethod,
    contextNew: contextNew,
    contextFree: contextFree,
    contextControl: contextControl,
    contextOptions: contextOptions,
    contextSetVerify: contextSetVerify,
    contextLoadLocations: contextLoadLocations,
    contextDefaultPaths: contextDefaultPaths,
    contextUseChain: contextUseChain,
    contextUseKey: contextUseKey,
    contextCheckKey: contextCheckKey,
    sslNew: sslNew,
    sslFree: sslFree,
    sslControl: sslControl,
    sslSetHostFlags: sslSetHostFlags,
    sslSetHost: sslSetHost,
    sslGetParam: sslGetParam,
    paramSetIp: paramSetIp,
    sslConnect: sslConnect,
    sslAccept: sslAccept,
    sslRead: sslRead,
    sslWrite: sslWrite,
    sslShutdown: sslShutdown,
    sslGetError: sslGetError,
    sslVerifyResult: sslVerifyResult,
    sslPeerCertificate: sslPeerCertificate,
    errorClear: errorClear,
    errorPeekLast: errorPeekLast,
    errorReason: errorReason,
    verifyText: verifyText,
    bioMemory: bioMemory,
    bioNew: bioNew,
    bioFree: bioFree,
    bioRead: bioRead,
    bioWrite: bioWrite,
    bioPending: bioPending,
    sslSetBio: sslSetBio,
    sslGetSession: sslGetSession,
    sslSetSession: sslSetSession,
    sessionResumable: sessionResumable,
    sessionFree: sessionFree,
  ))
}

function initialize(library: DynamicLibrary): Result<Symbols, TlsError> {
  let versionSymbol = try symbol(library: library, name: "OpenSSL_version_num")
  let =versionFn = unsignedLongFunction(of: versionSymbol)
  let version = callUnsignedLong(fn: *versionFn)
  endUnsignedLong(fn: versionFn)
  if (version.value < minimumOpenSslVersion) {
    return Err(TlsUnavailable(
      message: "posix:net/tls requires OpenSSL >= 3.0; the loaded libssl reports "
        + inspect(version.value),
    ))
  }
  let symbols = try loadSymbols(library: library)
  // Explicit, idempotent and thread-safe library initialization.
  let initSymbol = try symbol(library: library, name: "OPENSSL_init_ssl")
  let =initFn = initSslFunction(of: initSymbol)
  let initialized = callInitSsl(fn: *initFn, options: HostU64(value: 0), settings: nullInitSettings)
  endInitSsl(fn: initFn)
  if (initialized.value != 1) {
    return Err(TlsUnavailable(message: "OPENSSL_init_ssl failed"))
  }
  return Ok(symbols)
}

function clearErrors(symbols: Symbols): void {
  let =fn = clearErrorsFunction(of: symbols.errorClear)
  callClearErrors(fn: *fn)
  endClearErrors(fn: fn)
  return void
}

function copyText(text: ConstText): Option<String> {
  if (text == nullConstText) {
    return None
  }
  let length = hostTextLength(text: text).value
  if (length > 4096) {
    return None
  }
  return match allocate(capacity: length) {
    BufferUnavailable => None,
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      hostCopyText(destination: *storage, source: text, count: HostSize(value: length))
      produce bytes.toUtf8(of: freeze(
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        initialized: length,
      ))
    },
  }
}

/// The most recent OpenSSL error reason, then a clean error queue.
function lastErrorText(symbols: Symbols, fallback: String): String {
  let =peekFn = unsignedLongFunction(of: symbols.errorPeekLast)
  let code = callUnsignedLong(fn: *peekFn)
  endUnsignedLong(fn: peekFn)
  if (code.value == 0) {
    clearErrors(symbols: symbols)
    return fallback
  }
  let =reasonFn = reasonTextFunction(of: symbols.errorReason)
  let reason = callReasonText(fn: *reasonFn, code: code)
  endReasonText(fn: reasonFn)
  let text = match copyText(text: reason) {
    Some(value) => fallback + ": " + value,
    None => fallback + ": OpenSSL error " + inspect(code.value),
  }
  clearErrors(symbols: symbols)
  return text
}

function verifyErrorText(symbols: Symbols, code: Int): String {
  let =textFn = verifyTextFunction(of: symbols.verifyText)
  let text = callVerifyText(fn: *textFn, code: CLong(value: code))
  endVerifyText(fn: textFn)
  return match copyText(text: text) {
    Some(value) => "TLS certificate verification failed: " + value,
    None => "TLS certificate verification failed: X509 error " + inspect(code),
  }
}

function contextAction(symbol: DynamicSymbol, context: SslContextPointer): Int {
  let =fn = contextActionFunction(of: symbol)
  let result = callContextAction(fn: *fn, context: context)
  endContextAction(fn: fn)
  return result.value
}

function contextControl(
  symbols: Symbols,
  context: SslContextPointer,
  command: Int,
  argument: Int,
): Int {
  let =fn = contextControlFunction(of: symbols.contextControl)
  let result = callContextControl(
    fn: *fn,
    context: context,
    command: CInt(value: command),
    argument: CLong(value: argument),
    pointer: nullVoid,
  )
  endContextControl(fn: fn)
  return result.value
}

/// Both session-cache controls return the previous setting, not a status.
function setSessionCache(
  symbols: Symbols,
  context: SslContextPointer,
  command: Int,
  argument: Int,
): void {
  return match contextControl(symbols: symbols, context: context, command: command, argument: argument) {
    0 => void,
    _ => void,
  }
}

function freeContext(symbols: Symbols, context: SslContextPointer): void {
  let =fn = contextFreeFunction(of: symbols.contextFree)
  callContextFree(fn: *fn, context: context)
  endContextFree(fn: fn)
  return void
}

function freeSsl(symbols: Symbols, ssl: SslPointer): void {
  let =fn = sslFreeFunction(of: symbols.sslFree)
  callSslFree(fn: *fn, ssl: ssl)
  endSslFree(fn: fn)
  return void
}

function freeSession(symbols: Symbols, session: SessionPointer): void {
  let =fn = sessionFreeFunction(of: symbols.sessionFree)
  callSessionFree(fn: *fn, session: session)
  endSessionFree(fn: fn)
  return void
}

function freeBio(symbols: Symbols, bio: BioPointer): void {
  let =fn = bioFreeFunction(of: symbols.bioFree)
  let freed = callBioFree(fn: *fn, bio: bio)
  endBioFree(fn: fn)
  // A BIO that OpenSSL refuses to free is leaked, which changes no result.
  return match freed.value {
    1 => void,
    _ => void,
  }
}

function newMemoryBio(symbols: Symbols): BioPointer {
  let =methodFn = bioMethodFunction(of: symbols.bioMemory)
  let method = callBioMethod(fn: *methodFn)
  endBioMethod(fn: methodFn)
  if (method == nullBioMethod) {
    return nullBio
  }
  let =newFn = bioNewFunction(of: symbols.bioNew)
  let bio = callBioNew(fn: *newFn, method: method)
  endBioNew(fn: newFn)
  return bio
}

function sslAction(symbol: DynamicSymbol, ssl: SslPointer): Int {
  let =fn = sslActionFunction(of: symbol)
  let result = callSslAction(fn: *fn, ssl: ssl)
  endSslAction(fn: fn)
  return result.value
}

function sslErrorCode(symbols: Symbols, ssl: SslPointer, result: Int): Int {
  let =fn = sslErrorFunction(of: symbols.sslGetError)
  let code = callSslError(fn: *fn, ssl: ssl, result: CInt(value: result))
  endSslError(fn: fn)
  return code.value
}

function verifyResult(symbols: Symbols, ssl: SslPointer): Int {
  let =fn = verifyResultFunction(of: symbols.sslVerifyResult)
  let verdict = callVerifyResult(fn: *fn, ssl: ssl)
  endVerifyResult(fn: fn)
  return verdict.value
}

function peerCertificateCount(symbols: Symbols, ssl: SslPointer): Int {
  let =fn = peerCertificateFunction(of: symbols.sslPeerCertificate)
  let certificate = callPeerCertificate(fn: *fn, ssl: ssl)
  endPeerCertificate(fn: fn)
  return if (certificate == nullCertificate) {
    produce 0
  } else {
    produce 1
  }
}

function pendingOutput(engine: Engine): Int {
  let =fn = bioPendingFunction(of: engine.symbols.bioPending)
  let pending = callBioPending(fn: *fn, bio: engine.output)
  endBioPending(fn: fn)
  return pending.value
}

/// The process-wide OpenSSL symbols, loading and retaining libssl on first use.
/// Every outcome of `openSslLocked`, including its early returns, unlocks here.
function openSsl(): Result<Symbols, TlsError> {
  if (openSslMutex == mutexAt(of: nullVoid) || openSslTable == symbolTable(of: nullVoid)) {
    return Err(TlsUnavailable(message: "cannot create the OpenSSL symbol table"))
  }
  if (lockMutex(mutex: openSslMutex).value != 0) {
    return Err(TlsUnavailable(message: "cannot lock the OpenSSL mutex"))
  }
  let symbols = openSslLocked()
  if (unlockMutex(mutex: openSslMutex).value != 0) {
    return Err(TlsUnavailable(message: "cannot unlock the OpenSSL mutex"))
  }
  return symbols
}

function openSslLocked(): Result<Symbols, TlsError> {
  let retained = retainedLibrary(of: openSslTable)
  if (retained != nullLibrary) {
    return loadSymbols(library: retained)
  }
  let library = try openFirstLibrary(candidates: sslCandidates)
  return match initialize(library: library) {
    Ok(symbols) => {
      retainLibrary(of: openSslTable, to: library)
      produce Ok(symbols)
    },
    Err(error) => {
      releaseLibrary(library: library)
      produce Err(error)
    },
  }
}

/// One connection on its own SSL_CTX. SSL_new holds the only reference left
/// once ours is dropped, so SSL_free releases both.
function openEngine(role: ContextRole, endpoint: Endpoint): Result<Engine, TlsError> {
  let opened = try openContext(role: role)
  let engine = newEngine(
    symbols: opened.symbols,
    context: opened.context,
    endpoint: endpoint,
    resume: None,
  )
  freeContext(symbols: opened.symbols, context: opened.context)
  return engine
}

function openContext(role: ContextRole): Result<OpenedContext, TlsError> {
  let symbols = try openSsl()
  clearErrors(symbols: symbols)
  let methodSymbol = match role {
    ClientTrust(_) => symbols.clientMethod,
    ServerIdentity(_, _) => symbols.serverMethod,
  }
  let =methodFn = methodFunction(of: methodSymbol)
  let method = callMethod(fn: *methodFn)
  endMethod(fn: methodFn)
  if (method == nullSslMethod) {
    return Err(TlsUnavailable(message: "OpenSSL returned no TLS method"))
  }
  let =newFn = contextNewFunction(of: symbols.contextNew)
  let context = callContextNew(fn: *newFn, method: method)
  endContextNew(fn: newFn)
  if (context == nullSslContext) {
    return Err(TlsUnavailable(
      message: lastErrorText(symbols: symbols, fallback: "SSL_CTX_new failed"),
    ))
  }
  return match configureContext(symbols: symbols, context: context, role: role) {
    Err(error) => {
      freeContext(symbols: symbols, context: context)
      produce Err(error)
    },
    Ok(_) => Ok(OpenedContext(symbols: symbols, context: context)),
  }
}

function configureContext(
  symbols: Symbols,
  context: SslContextPointer,
  role: ContextRole,
): Result<Int, TlsError> {
  if (contextControl(
    symbols: symbols,
    context: context,
    command: controlMinimumVersion,
    argument: tls12Version,
  ) != 1) {
    return Err(TlsConfigurationFailed(
      message: lastErrorText(symbols: symbols, fallback: "cannot require TLS 1.2 or newer"),
    ))
  }
  // SSL_CTX_set_mode returns the updated bitmask, which includes this bit.
  if (contextControl(
    symbols: symbols,
    context: context,
    command: controlMode,
    argument: modeAcceptMovingWriteBuffer,
  ) < modeAcceptMovingWriteBuffer) {
    return Err(TlsConfigurationFailed(message: "cannot set the TLS write-buffer mode"))
  }
  // SSL_CTX_set_options (a function since OpenSSL 3.0) returns the updated
  // option mask; confirm bit 30 is set.
  let =optionsFn = contextOptionsFunction(of: symbols.contextOptions)
  let options = callContextOptions(
    fn: *optionsFn,
    context: context,
    options: HostU64(value: optionNoRenegotiation),
  )
  endContextOptions(fn: optionsFn)
  let renegotiationBit = match options.value / optionNoRenegotiation {
    Ok(quotient) => match quotient % 2 {
      Ok(bit) => bit,
      Err(_) => 0,
    },
    Err(_) => 0,
  }
  if (renegotiationBit != 1) {
    return Err(TlsConfigurationFailed(message: "cannot disable TLS renegotiation"))
  }
  return match role {
    ClientTrust(caBundlePath) => configureClientContext(
      symbols: symbols,
      context: context,
      caBundlePath: caBundlePath,
    ),
    ServerIdentity(certificateChainPath, privateKeyPath) => configureServerContext(
      symbols: symbols,
      context: context,
      certificateChainPath: certificateChainPath,
      privateKeyPath: privateKeyPath,
    ),
  }
}

function configureClientContext(
  symbols: Symbols,
  context: SslContextPointer,
  caBundlePath: Option<String>,
): Result<Int, TlsError> {
  setSessionCache(
    symbols: symbols,
    context: context,
    command: controlSessionCacheMode,
    argument: sessionCacheOff,
  )
  let =verifyFn = contextVerifyFunction(of: symbols.contextSetVerify)
  let =defaultVerifier = verifyCallback(of: nullSymbol)
  callContextVerify(
    fn: *verifyFn,
    context: context,
    mode: CInt(value: verifyPeer),
    callback: *defaultVerifier,
  )
  endVerifyCallback(fn: defaultVerifier)
  endContextVerify(fn: verifyFn)
  return match caBundlePath {
    Some(path) => {
      let =loadFn = loadLocationsFunction(of: symbols.contextLoadLocations)
      let loaded = callLoadLocations(
        fn: *loadFn,
        context: context,
        file: *path,
        directory: nullConstText,
      )
      endLoadLocations(fn: loadFn)
      produce if (loaded.value == 1) {
        produce Ok(1)
      } else {
        produce Err(TlsConfigurationFailed(message: lastErrorText(
          symbols: symbols,
          fallback: "cannot load TLS CA bundle " + path,
        )))
      }
    },
    None => if (contextAction(symbol: symbols.contextDefaultPaths, context: context) == 1) {
      produce Ok(1)
    } else {
      produce Err(TlsConfigurationFailed(message: lastErrorText(
        symbols: symbols,
        fallback: "cannot load the system TLS trust store",
      )))
    },
  }
}

function configureServerContext(
  symbols: Symbols,
  context: SslContextPointer,
  certificateChainPath: String,
  privateKeyPath: String,
): Result<Int, TlsError> {
  setSessionCache(
    symbols: symbols,
    context: context,
    command: controlSessionCacheMode,
    argument: sessionCacheServer,
  )
  setSessionCache(
    symbols: symbols,
    context: context,
    command: controlSessionCacheSize,
    argument: serverSessionCacheEntries,
  )
  let =chainFn = contextFileFunction(of: symbols.contextUseChain)
  let chain = callContextFile(fn: *chainFn, context: context, path: *certificateChainPath)
  endContextFile(fn: chainFn)
  if (chain.value != 1) {
    return Err(TlsConfigurationFailed(message: lastErrorText(
      symbols: symbols,
      fallback: "cannot load TLS certificate chain " + certificateChainPath,
    )))
  }
  let =keyFn = contextTypedFileFunction(of: symbols.contextUseKey)
  let key = callContextTypedFile(
    fn: *keyFn,
    context: context,
    path: *privateKeyPath,
    kind: CInt(value: fileTypePem),
  )
  endContextTypedFile(fn: keyFn)
  if (key.value != 1) {
    return Err(TlsConfigurationFailed(message: lastErrorText(
      symbols: symbols,
      fallback: "cannot load TLS private key " + privateKeyPath,
    )))
  }
  if (contextAction(symbol: symbols.contextCheckKey, context: context) != 1) {
    return Err(TlsConfigurationFailed(message: lastErrorText(
      symbols: symbols,
      fallback: "TLS private key does not match the certificate",
    )))
  }
  return Ok(1)
}

function newEngine(
  symbols: Symbols,
  context: SslContextPointer,
  endpoint: Endpoint,
  resume: Option<SessionPointer>,
): Result<Engine, TlsError> {
  clearErrors(symbols: symbols)
  let =newFn = sslNewFunction(of: symbols.sslNew)
  let ssl = callSslNew(fn: *newFn, context: context)
  endSslNew(fn: newFn)
  if (ssl == nullSsl) {
    return Err(TlsUnavailable(message: lastErrorText(symbols: symbols, fallback: "SSL_new failed")))
  }
  let input = newMemoryBio(symbols: symbols)
  let output = newMemoryBio(symbols: symbols)
  if (input == nullBio || output == nullBio) {
    if (input != nullBio) {
      freeBio(symbols: symbols, bio: input)
    }
    if (output != nullBio) {
      freeBio(symbols: symbols, bio: output)
    }
    freeSsl(symbols: symbols, ssl: ssl)
    return Err(TlsUnavailable(message: "cannot allocate TLS memory BIOs"))
  }
  // SSL owns both BIOs from here on; SSL_free releases them.
  let =bioFn = setBioFunction(of: symbols.sslSetBio)
  callSetBio(fn: *bioFn, ssl: ssl, read: input, write: output)
  endSetBio(fn: bioFn)
  let engine = Engine(
    symbols: symbols,
    context: context,
    endpoint: endpoint,
    ssl: ssl,
    input: input,
    output: output,
  )
  return match endpoint {
    ServerSide => Ok(engine),
    ClientOf(serverName) => match bindServerName(
      symbols: symbols,
      ssl: ssl,
      serverName: serverName,
    ) {
      Err(error) => {
        freeSsl(symbols: symbols, ssl: ssl)
        produce Err(error)
      },
      Ok(_) => {
        match resume {
          None => void,
          Some(session) => offerSession(symbols: symbols, ssl: ssl, session: session),
        }
        produce Ok(engine)
      },
    },
  }
}

/// Resumption is only an optimization: if OpenSSL rejects the session, the
/// connection performs a full, fully verified handshake.
function offerSession(symbols: Symbols, ssl: SslPointer, session: SessionPointer): void {
  let =fn = setSessionFunction(of: symbols.sslSetSession)
  let accepted = callSetSession(fn: *fn, ssl: ssl, session: session)
  endSetSession(fn: fn)
  if (accepted.value != 1) {
    clearErrors(symbols: symbols)
  }
  return void
}

/// An IP literal is pinned to an iPAddress SAN (RFC 6066 forbids SNI for
/// literals). Anything else is a DNS name: SNI plus a strict dNSName check.
function bindServerName(
  symbols: Symbols,
  ssl: SslPointer,
  serverName: String,
): Result<Int, TlsError> {
  let =paramFn = getParamFunction(of: symbols.sslGetParam)
  let parameters = callGetParam(fn: *paramFn, ssl: ssl)
  endGetParam(fn: paramFn)
  if (parameters == nullVerifyParam) {
    return Err(TlsUnavailable(message: "SSL_get0_param returned no verification parameters"))
  }
  let =ipFn = setIpFunction(of: symbols.paramSetIp)
  let pinnedIp = callSetIp(fn: *ipFn, parameters: parameters, address: *serverName)
  endSetIp(fn: ipFn)
  clearErrors(symbols: symbols)
  if (pinnedIp.value == 1) {
    return Ok(1)
  }
  let =controlFn = sslControlFunction(of: symbols.sslControl)
  let named = callSslControl(
    fn: *controlFn,
    ssl: ssl,
    command: CInt(value: controlServerName),
    argument: CLong(value: 0),
    pointer: *serverName,
  )
  endSslControl(fn: controlFn)
  if (named.value != 1) {
    return Err(TlsConfigurationFailed(
      message: lastErrorText(symbols: symbols, fallback: "cannot set TLS SNI " + serverName),
    ))
  }
  let =flagsFn = hostFlagsFunction(of: symbols.sslSetHostFlags)
  callHostFlags(fn: *flagsFn, ssl: ssl, flags: HostUInt(value: strictHostFlags))
  endHostFlags(fn: flagsFn)
  let =hostFn = setHostFunction(of: symbols.sslSetHost)
  let pinnedHost = callSetHost(fn: *hostFn, ssl: ssl, host: *serverName)
  endSetHost(fn: hostFn)
  if (pinnedHost.value != 1) {
    return Err(TlsConfigurationFailed(
      message: lastErrorText(symbols: symbols, fallback: "cannot pin TLS host name " + serverName),
    ))
  }
  return Ok(1)
}

/// SSL_free releases both memory BIOs and this session's SSL_CTX reference.
function releaseEngine(engine: Engine): void {
  clearErrors(symbols: engine.symbols)
  freeSsl(symbols: engine.symbols, ssl: engine.ssl)
  return void
}

/// Release TLS state without close_notify (after a fatal error, or when the
/// session never completed) and close only the connection registration.
function abandon(stream: =TlsStream): =Reactor {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  releaseEngine(engine: engine)
  return closeRegistration(reactor: reactor, connection: connection)
}

/// Close a connection whose failure is already being reported.
function closeRegistration(reactor: =Reactor, connection: Connection): =Reactor {
  return match net.closeConnection(reactor: reactor, connection: connection) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
}

function allocate(capacity: Int): =BufferStep {
  let allocated = match capacity + 1 {
    Ok(value) => value,
    Err(_) => capacity,
  }
  let =reservation = managedStorage.reserveClamped(bytes: allocated)
  let =storage = hostAllocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce BufferUnavailable
    },
    PresentStorage(=present) => BufferReady(buffer: Buffer(
      storage: present,
      reservation: reservation,
      capacity: capacity,
    )),
  }
}

function discardBuffer(buffer: =Buffer): void {
  let Buffer(=storage, =reservation, _) = buffer
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function freeze(buffer: =Buffer, initialized: Int): Bytes {
  let Buffer(=storage, =reservation, capacity) = buffer
  // Adoption rejects a count outside the allocation.
  if (initialized >= 0 && initialized <= capacity) {
    hostFill(
      destination: *storage atBytes initialized,
      value: CInt(value: 0),
      count: HostSize(value: 1),
    )
  }
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initialized,
    reservation: reservation,
  )
}

function timeoutError(operation: String): SystemError {
  return SystemError(
    kind: TimedOut,
    operation: operation,
    subject: None,
    code: None,
    message: "operation timed out",
  )
}

function invalidTimeout(operation: String): TlsError {
  return TlsTransportFailed(error: SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: None,
    code: None,
    message: "timeoutMilliseconds must be between 1 and 86400000",
  ))
}

function outOfMemory(operation: String): TlsError {
  return TlsTransportFailed(error: SystemError(
    kind: ResourceLimit,
    operation: operation,
    subject: None,
    code: None,
    message: "cannot allocate a bounded TLS buffer",
  ))
}

/// One public operation's absolute monotonic deadline and name. Every I/O
/// iteration checks it, so neither a trickling nor a continuously sending or
/// receiving peer can extend the operation.
type Budget = Budget(deadline: Int, operation: String)

function budgetFor(milliseconds: Int, operation: String): Result<Budget, TlsError> {
  if (milliseconds < 1 || milliseconds > 86400000) {
    return Err(invalidTimeout(operation: operation))
  }
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => Err(TlsTransportFailed(error: error)),
    Ok(now) => match now + milliseconds {
      Ok(deadline) => Ok(Budget(deadline: deadline, operation: operation)),
      Err(_) => Err(invalidTimeout(operation: operation)),
    },
  }
}

function remaining(budget: Budget): Result<WaitTimeout, SystemError> {
  let now = try clock.monotonicMilliseconds(unused: 0)
  let left = match budget.deadline - now {
    Ok(value) => value,
    Err(_) => 0,
  }
  if (left <= 0) {
    return Err(timeoutError(operation: budget.operation))
  }
  return net.waitTimeout(milliseconds: if (left > 86400000) {
    produce 86400000
  } else {
    produce left
  })
}

function wireRead(
  reactor: =Reactor,
  connection: Connection,
  budget: Budget,
): =WireReadStep {
  return match remaining(budget: budget) {
    Err(error) => match error.kind {
      TimedOut => WireReadTimedOut(reactor: reactor),
      _ => WireReadFailed(reactor: reactor, error: error),
    },
    Ok(timeout) => match net.read(
      reactor: reactor,
      connection: connection,
      maximumBytes: wireReadBytes,
    ) {
      ReadData(=next, value) => WireData(reactor: next, bytes: value),
      ReadEnd(=next) => WireEnd(reactor: next),
      ReadFailed(=next, error) => WireReadFailed(reactor: next, error: error),
      ReadWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
        Ready(=afterWait, _) => wireRead(
          reactor: afterWait,
          connection: connection,
          budget: budget,
        ),
        WaitTimedOut(=afterWait) => WireReadTimedOut(reactor: afterWait),
        ReactorWaitFailed(=afterWait, error) => WireReadFailed(
          reactor: afterWait,
          error: error,
        ),
      },
    },
  }
}

function wireWrite(
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  offset: Int,
  budget: Budget,
): =WireWriteStep {
  let length = bytes.length(of: contents)
  if (offset == length) {
    return WireWritten(reactor: reactor)
  }
  let pending = if (offset == 0) {
    produce contents
  } else {
    produce bytes.slice(of: contents, from: offset, to: length)
  }
  return match remaining(budget: budget) {
    Err(error) => WireWriteFailed(reactor: reactor, error: error),
    Ok(_) => match net.write(reactor: reactor, connection: connection, contents: pending) {
      WriteProgress(=next, count) => match offset + count {
        Ok(nextOffset) => wireWrite(
          reactor: next,
          connection: connection,
          contents: contents,
          offset: nextOffset,
          budget: budget,
        ),
        Err(_) => WireWriteFailed(reactor: next, error: SystemError(
          kind: Other,
          operation: budget.operation,
          subject: None,
          code: None,
          message: "the transport reported writing more bytes than it was given",
        )),
      },
      WriteFailed(=next, error) => WireWriteFailed(reactor: next, error: error),
      WriteWouldBlock(=next) => awaitWritable(
        reactor: next,
        connection: connection,
        contents: contents,
        offset: offset,
        budget: budget,
      ),
    },
  }
}

function awaitWritable(
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  offset: Int,
  budget: Budget,
): =WireWriteStep {
  return match remaining(budget: budget) {
    Err(error) => WireWriteFailed(reactor: reactor, error: error),
    Ok(timeout) => match net.watch(reactor: reactor, connection: connection, interest: Writable) {
      WatchFailed(=next, error) => WireWriteFailed(reactor: next, error: error),
      Watching(=watching) => match net.wait(reactor: watching, timeout: timeout) {
        Ready(=afterWait, _) => match net.watch(
          reactor: afterWait,
          connection: connection,
          interest: Readable,
        ) {
          WatchFailed(=next, error) => WireWriteFailed(reactor: next, error: error),
          Watching(=next) => wireWrite(
            reactor: next,
            connection: connection,
            contents: contents,
            offset: offset,
            budget: budget,
          ),
        },
        WaitTimedOut(=afterWait) => restoreReadable(
          reactor: afterWait,
          connection: connection,
          error: timeoutError(operation: budget.operation),
        ),
        ReactorWaitFailed(=afterWait, error) => restoreReadable(
          reactor: afterWait,
          connection: connection,
          error: error,
        ),
      },
    },
  }
}

function restoreReadable(
  reactor: =Reactor,
  connection: Connection,
  error: SystemError,
): =WireWriteStep {
  return match net.watch(reactor: reactor, connection: connection, interest: Readable) {
    WatchFailed(=next, _) => WireWriteFailed(reactor: next, error: error),
    Watching(=next) => WireWriteFailed(reactor: next, error: error),
  }
}

/// Move every pending ciphertext byte from the output BIO to the connection.
function flush(stream: =TlsStream, budget: Budget): =DriveStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  let pending = pendingOutput(engine: engine)
  if (pending <= 0) {
    return Driven(
      stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
      outcome: Completed,
    )
  }
  let chunk = if (pending > flushChunk) {
    produce flushChunk
  } else {
    produce pending
  }
  return match allocate(capacity: chunk) {
    BufferUnavailable => DriveFailed(
      stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
      error: outOfMemory(operation: "tls.flush"),
    ),
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let =readFn = bioReadFunction(of: engine.symbols.bioRead)
      let drained = callBioRead(
        fn: *readFn,
        bio: engine.output,
        destination: *storage,
        capacity: CInt(value: chunk),
      )
      endBioRead(fn: readFn)
      let =owned = Buffer(storage: storage, reservation: reservation, capacity: capacity)
      produce if (drained.value <= 0 || drained.value > chunk) {
        discardBuffer(buffer: owned)
        produce DriveFailed(
          stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
          error: TlsProtocolFailed(message: "cannot drain TLS output"),
        )
      } else {
        let ciphertext = freeze(buffer: owned, initialized: drained.value)
        produce match wireWrite(
          reactor: reactor,
          connection: connection,
          contents: ciphertext,
          offset: 0,
          budget: budget,
        ) {
          WireWriteFailed(=next, error) => DriveFailed(
            stream: TlsStream(engine: engine, reactor: next, connection: connection),
            error: TlsTransportFailed(error: error),
          ),
          WireWritten(=next) => flush(
            stream: TlsStream(engine: engine, reactor: next, connection: connection),
            budget: budget,
          ),
        }
      }
    },
  }
}

/// Feed one ciphertext read into the input BIO.
function feed(stream: =TlsStream, action: Action, budget: Budget): =FeedStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  return match wireRead(reactor: reactor, connection: connection, budget: budget) {
    WireReadTimedOut(=next) => FeedTimedOut(
      stream: TlsStream(engine: engine, reactor: next, connection: connection),
    ),
    WireReadFailed(=next, error) => FeedFailed(
      stream: TlsStream(engine: engine, reactor: next, connection: connection),
      error: TlsTransportFailed(error: error),
    ),
    WireEnd(=next) => FeedFailed(
      stream: TlsStream(engine: engine, reactor: next, connection: connection),
      error: match action {
        Handshake(_) => TlsHandshakeFailed(
          message: "peer closed the connection during the TLS handshake",
        ),
        _ => TlsProtocolFailed(
          message: "peer closed the connection without TLS close_notify",
        ),
      },
    ),
    WireData(=next, ciphertext) => {
      let =resumed = TlsStream(engine: engine, reactor: next, connection: connection)
      produce match bufferInput(engine: engine, ciphertext: ciphertext) {
        Err(error) => FeedFailed(stream: resumed, error: error),
        Ok(_) => Fed(stream: resumed),
      }
    },
  }
}

function bufferInput(engine: Engine, ciphertext: Bytes): Result<Int, TlsError> {
  let length = bytes.length(of: ciphertext)
  let =writeFn = bioWriteFunction(of: engine.symbols.bioWrite)
  let accepted = callBioWrite(
    fn: *writeFn,
    bio: engine.input,
    source: *ciphertext,
    length: CInt(value: length),
  )
  endBioWrite(fn: writeFn)
  return if (accepted.value == length) {
    produce Ok(length)
  } else {
    produce Err(TlsProtocolFailed(message: "cannot buffer TLS input"))
  }
}

function perform(engine: Engine, action: Action): Result<Attempt, TlsError> {
  let symbols = engine.symbols
  let ssl = engine.ssl
  return match action {
    Handshake(role) => Ok(Attempt(
      result: if (role == ServerRole) {
        produce sslAction(symbol: symbols.sslAccept, ssl: ssl)
      } else {
        produce sslAction(symbol: symbols.sslConnect, ssl: ssl)
      },
      received: None,
    )),
    SendCloseNotify => Ok(Attempt(
      result: sslAction(symbol: symbols.sslShutdown, ssl: ssl),
      received: None,
    )),
    SendPlain(contents) => {
      let =writeFn = sslWriteFunction(of: symbols.sslWrite)
      let written = callSslWrite(
        fn: *writeFn,
        ssl: ssl,
        source: *contents,
        length: CInt(value: bytes.length(of: contents)),
      )
      endSslWrite(fn: writeFn)
      produce Ok(Attempt(result: written.value, received: None))
    },
    ReceivePlain(maximumBytes) => match allocate(capacity: maximumBytes) {
      BufferUnavailable => Err(outOfMemory(operation: "tls.read")),
      BufferReady(=buffer) => {
        let Buffer(=storage, =reservation, capacity) = buffer
        let =readFn = sslReadFunction(of: symbols.sslRead)
        let received = callSslRead(
          fn: *readFn,
          ssl: ssl,
          destination: *storage,
          capacity: CInt(value: maximumBytes),
        )
        endSslRead(fn: readFn)
        let =owned = Buffer(storage: storage, reservation: reservation, capacity: capacity)
        produce if (received.value > 0 && received.value <= maximumBytes) {
          produce Ok(Attempt(
            result: received.value,
            received: Some(freeze(buffer: owned, initialized: received.value)),
          ))
        } else {
          discardBuffer(buffer: owned)
          produce Ok(Attempt(
            result: if (received.value > 0) {
              produce -1
            } else {
              produce received.value
            },
            received: None,
          ))
        }
      },
    },
  }
}

function succeeded(action: Action, attempt: Attempt): Option<Outcome> {
  return match action {
    Handshake(_) => if (attempt.result == 1) {
      produce Some(Completed)
    } else {
      produce None
    },
    SendCloseNotify => if (attempt.result >= 0) {
      produce Some(ShutdownSent(progress: attempt.result == 1 ? ShutdownComplete : ShutdownOneSided))
    } else {
      produce None
    },
    SendPlain(_) => if (attempt.result > 0) {
      produce Some(Completed)
    } else {
      produce None
    },
    ReceivePlain(_) => match attempt.received {
      Some(value) => Some(Received(bytes: value)),
      None => None,
    },
  }
}

/// Run one SSL_* operation to completion: flush its output, and whenever it
/// wants input, wait (within the budget) for ciphertext and retry. The
/// deadline is checked on every iteration, not only when the peer stalls.
function drive(stream: =TlsStream, action: Action, budget: Budget): =DriveStep {
  return match remaining(budget: budget) {
    Err(error) => DriveFailed(stream: stream, error: TlsTransportFailed(error: error)),
    Ok(_) => match advance(stream: stream, action: action, budget: budget) {
      Advanced(=next, outcome) => Driven(stream: next, outcome: outcome),
      AdvanceFailed(=failed, error) => DriveFailed(stream: failed, error: error),
      InputNeeded(=waiting) => match feed(stream: waiting, action: action, budget: budget) {
        Fed(=next) => drive(stream: next, action: action, budget: budget),
        FeedTimedOut(=next) => DriveFailed(
          stream: next,
          error: TlsTransportFailed(error: timeoutError(operation: budget.operation)),
        ),
        FeedFailed(=failed, error) => DriveFailed(stream: failed, error: error),
      },
    },
  }
}

function advance(stream: =TlsStream, action: Action, budget: Budget): =AdvanceStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  clearErrors(symbols: engine.symbols)
  return match perform(engine: engine, action: action) {
    Err(error) => AdvanceFailed(
      stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
      error: error,
    ),
    Ok(attempt) => {
      let outcome = succeeded(action: action, attempt: attempt)
      // SSL_get_error must observe this call's error queue before any other
      // OpenSSL call on this thread.
      let code = match outcome {
        Some(_) => 0,
        None => sslErrorCode(symbols: engine.symbols, ssl: engine.ssl, result: attempt.result),
      }
      let failure = match outcome {
        Some(_) => "",
        None => if (code == errorWantRead || code == errorZeroReturn) {
          produce ""
        } else {
          produce failureText(engine: engine, action: action)
        },
      }
      produce match flush(
        stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
        budget: budget,
      ) {
        DriveFailed(=flushed, error) => AdvanceFailed(stream: flushed, error: error),
        Driven(=flushed, _) => match outcome {
          Some(done) => Advanced(stream: flushed, outcome: done),
          None => if (code == errorWantRead) {
            produce InputNeeded(stream: flushed)
          } else if (code == errorZeroReturn) {
            produce match action {
              ReceivePlain(_) => Advanced(stream: flushed, outcome: PeerClosed),
              Handshake(_) => AdvanceFailed(
                stream: flushed,
                error: TlsHandshakeFailed(
                  message: "peer sent TLS close_notify during the handshake",
                ),
              ),
              _ => AdvanceFailed(
                stream: flushed,
                error: TlsProtocolFailed(message: "peer sent TLS close_notify"),
              ),
            }
          } else if (code == errorWantWrite) {
            produce AdvanceFailed(
              stream: flushed,
              error: TlsProtocolFailed(message: "unexpected TLS write backpressure"),
            )
          } else {
            produce AdvanceFailed(
              stream: flushed,
              error: classifyFailure(engine: engine, action: action, message: failure),
            )
          },
        },
      }
    },
  }
}

function failureText(engine: Engine, action: Action): String {
  return lastErrorText(symbols: engine.symbols, fallback: match action {
    Handshake(_) => "TLS handshake failed",
    ReceivePlain(_) => "TLS read failed",
    SendPlain(_) => "TLS write failed",
    SendCloseNotify => "TLS shutdown failed",
  })
}

function classifyFailure(engine: Engine, action: Action, message: String): TlsError {
  return match action {
    Handshake(role) => if (role == ServerRole) {
      produce TlsHandshakeFailed(message: message)
    } else {
      let verdict = verifyResult(symbols: engine.symbols, ssl: engine.ssl)
      produce if (verdict != 0) {
        produce TlsVerificationFailed(
          code: verdict,
          message: verifyErrorText(symbols: engine.symbols, code: verdict),
        )
      } else {
        produce TlsHandshakeFailed(message: message)
      }
    },
    _ => TlsProtocolFailed(message: message),
  }
}

/// Defense in depth after SSL_connect: the chain verdict and a presented
/// leaf certificate are both required.
function verifiedClient(stream: =TlsStream): =DriveStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  let verdict = verifyResult(symbols: engine.symbols, ssl: engine.ssl)
  let =resumed = TlsStream(engine: engine, reactor: reactor, connection: connection)
  if (verdict != 0) {
    return DriveFailed(
      stream: resumed,
      error: TlsVerificationFailed(
        code: verdict,
        message: verifyErrorText(symbols: engine.symbols, code: verdict),
      ),
    )
  }
  if (peerCertificateCount(symbols: engine.symbols, ssl: engine.ssl) == 0) {
    return DriveFailed(
      stream: resumed,
      error: TlsVerificationFailed(code: 0, message: "TLS server presented no certificate"),
    )
  }
  return Driven(stream: resumed, outcome: Completed)
}

/// Upgrade an already-connected socket (for example after a STARTTLS-style
/// negotiation such as PostgreSQL's SSLRequest) to a verified TLS client
/// stream. `timeoutMilliseconds` bounds the whole handshake.
export function connectClient(
  socket: =Socket,
  config: ClientConfig,
  timeoutMilliseconds: Int,
): =ClientConnectStep {
  let SocketDetached(reactor: =reactor, handle: handle) = tcp.detach(socket: socket)
  let connection = tcp.connection(handle: handle)
  let ClientConfig(serverName: serverName, caBundlePath: caBundlePath) = config
  return match budgetFor(milliseconds: timeoutMilliseconds, operation: "tls.connectClient") {
    Err(error) => closeReactorWith(reactor: reactor, error: error),
    Ok(budget) => match openEngine(
      role: ClientTrust(caBundlePath: caBundlePath),
      endpoint: ClientOf(serverName: serverName),
    ) {
      Err(error) => closeReactorWith(reactor: reactor, error: error),
      Ok(engine) => match clientHandshake(
        stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
        budget: budget,
      ) {
        HandshakeFailed(=next, error) => closeReactorWith(reactor: next, error: error),
        HandshakeCompleted(=stream) => ClientConnected(stream: stream),
      },
    },
  }
}

function clientHandshake(stream: =TlsStream, budget: Budget): =HandshakeStep {
  return match drive(stream: stream, action: Handshake(role: ClientRole), budget: budget) {
    DriveFailed(=failed, error) => HandshakeFailed(
      reactor: abandon(stream: failed),
      error: error,
    ),
    Driven(=handshaken, _) => match verifiedClient(stream: handshaken) {
      DriveFailed(=failed, error) => HandshakeFailed(
        reactor: abandon(stream: failed),
        error: error,
      ),
      Driven(=verified, _) => HandshakeCompleted(stream: verified),
    },
  }
}

function closeReactorWith(reactor: =Reactor, error: TlsError): =ClientConnectStep {
  return match net.close(reactor: reactor) {
    Ok(_) => ClientConnectFailed(error: error),
    Err(_) => ClientConnectFailed(error: error),
  }
}

/// TCP connect followed by `connectClient`; `timeoutMilliseconds` bounds
/// the TCP connect and, separately, the TLS handshake.
export function connect(
  host: String,
  port: Int,
  config: ClientConfig,
  timeoutMilliseconds: Int,
): =ClientConnectStep {
  return match tcp.connect(host: host, port: port, timeoutMilliseconds: timeoutMilliseconds) {
    Err(error) => ClientConnectFailed(error: TlsTransportFailed(error: error)),
    Ok(=socket) => connectClient(
      socket: socket,
      config: config,
      timeoutMilliseconds: timeoutMilliseconds,
    ),
  }
}

/// Run the server handshake on an accepted connection. The stream borrows
/// the reactor until it is closed with `closeConnection` (which returns the
/// reactor) or `close` (which closes it).
///
/// Stream operations block on this reactor, and posix:net readiness is
/// level-triggered poll(). If another registration on the same reactor stays
/// ready (for example a listener with pending connections), a blocked
/// `acceptServer`, `read`, or `write` wakes immediately on every wait and
/// busy-spins until its own connection progresses or its deadline expires.
/// A dedicated reactor, or a single-connection server that is not listening
/// meanwhile, does not spin. Concurrent multi-client servers need a
/// non-blocking TLS step engine rather than these blocking streams.
export function acceptServer(
  reactor: =Reactor,
  connection: Connection,
  config: ServerConfig,
  timeoutMilliseconds: Int,
): =ServerAcceptStep {
  let ServerConfig(
    certificateChainPath: certificateChainPath,
    privateKeyPath: privateKeyPath,
  ) = config
  return match budgetFor(milliseconds: timeoutMilliseconds, operation: "tls.acceptServer") {
    Err(error) => ServerAcceptFailed(
      reactor: closeRegistration(reactor: reactor, connection: connection),
      error: error,
    ),
    Ok(budget) => match openEngine(
      role: ServerIdentity(
        certificateChainPath: certificateChainPath,
        privateKeyPath: privateKeyPath,
      ),
      endpoint: ServerSide,
    ) {
      Err(error) => ServerAcceptFailed(
        reactor: closeRegistration(reactor: reactor, connection: connection),
        error: error,
      ),
      Ok(engine) => match serverHandshake(
        stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
        budget: budget,
      ) {
        HandshakeFailed(=next, error) => ServerAcceptFailed(reactor: next, error: error),
        HandshakeCompleted(=stream) => ServerAccepted(stream: stream),
      },
    },
  }
}

function serverHandshake(stream: =TlsStream, budget: Budget): =HandshakeStep {
  return match drive(stream: stream, action: Handshake(role: ServerRole), budget: budget) {
    DriveFailed(=failed, error) => HandshakeFailed(
      reactor: abandon(stream: failed),
      error: error,
    ),
    Driven(=accepted, _) => HandshakeCompleted(stream: accepted),
  }
}

/// Load a trust store once for any number of connections. Only the trust
/// policy of `config` applies: each `connectClientWithContext` call names its
/// own server.
export function openClientContext(config: ClientConfig): Result<=ClientContext, TlsError> {
  return openClientContextForAnyServer(caBundlePath: config.caBundlePath)
}

/// `openClientContext` for callers, such as a connection pool, that have no
/// single server name.
export function openClientContextForAnyServer(
  caBundlePath: Option<String>,
): Result<=ClientContext, TlsError> {
  let trust = try validBundlePath(caBundlePath: caBundlePath)
  let opened = try openContext(role: ClientTrust(caBundlePath: trust))
  return Ok(ClientContext(symbols: opened.symbols, context: opened.context, sessions: []))
}

/// Release the context and the sessions it kept. Streams still open keep the
/// SSL_CTX alive through their own references.
export function closeClientContext(context: =ClientContext): TlsClosed {
  let ClientContext(symbols: symbols, context: pointer, sessions: sessions) = context
  freeSessions(symbols: symbols, sessions: sessions)
  freeContext(symbols: symbols, context: pointer)
  return TlsClosed
}

function freeSessions(symbols: Symbols, sessions: List<ResumableSession>): void {
  return match sessions {
    [] => void,
    [kept, ...rest] => {
      freeSession(symbols: symbols, session: kept.session)
      produce freeSessions(symbols: symbols, sessions: rest)
    },
  }
}

/// Load a server identity once for any number of connections. Peers may resume
/// sessions established on the same context.
export function openServerContext(config: ServerConfig): Result<=ServerContext, TlsError> {
  let ServerConfig(
    certificateChainPath: certificateChainPath,
    privateKeyPath: privateKeyPath,
  ) = config
  let opened = try openContext(role: ServerIdentity(
    certificateChainPath: certificateChainPath,
    privateKeyPath: privateKeyPath,
  ))
  return Ok(ServerContext(symbols: opened.symbols, context: opened.context))
}

/// Release the context. Streams still open keep the SSL_CTX alive through
/// their own references.
export function closeServerContext(context: =ServerContext): TlsClosed {
  let ServerContext(symbols: symbols, context: pointer) = context
  freeContext(symbols: symbols, context: pointer)
  return TlsClosed
}

/// Run a verified client handshake for `serverName` on a connected
/// registration, resuming a session kept for that name when there is one.
/// `timeoutMilliseconds` bounds the whole handshake. The stream borrows the
/// reactor as described on `acceptServer`.
export function connectClientWithContext(
  context: =ClientContext,
  reactor: =Reactor,
  connection: Connection,
  serverName: String,
  timeoutMilliseconds: Int,
): =ClientContextStep {
  let ClientContext(symbols: symbols, context: pointer, sessions: sessions) = context
  return match validServerName(serverName: serverName) {
    Err(error) => ClientContextConnectFailed(
      context: ClientContext(symbols: symbols, context: pointer, sessions: sessions),
      reactor: closeRegistration(reactor: reactor, connection: connection),
      error: error,
    ),
    Ok(_) => match budgetFor(
      milliseconds: timeoutMilliseconds,
      operation: "tls.connectClientWithContext",
    ) {
      Err(error) => ClientContextConnectFailed(
        context: ClientContext(symbols: symbols, context: pointer, sessions: sessions),
        reactor: closeRegistration(reactor: reactor, connection: connection),
        error: error,
      ),
      Ok(budget) => {
        let TakenSession(found: found, rest: rest) = takeSession(
          sessions: sessions,
          serverName: serverName,
        )
        let engine = newEngine(
          symbols: symbols,
          context: pointer,
          endpoint: ClientOf(serverName: serverName),
          resume: found,
        )
        match found {
          None => void,
          Some(session) => freeSession(symbols: symbols, session: session),
        }
        let =remaining = ClientContext(symbols: symbols, context: pointer, sessions: rest)
        produce match engine {
          Err(error) => ClientContextConnectFailed(
            context: remaining,
            reactor: closeRegistration(reactor: reactor, connection: connection),
            error: error,
          ),
          Ok(opened) => match clientHandshake(
            stream: TlsStream(engine: opened, reactor: reactor, connection: connection),
            budget: budget,
          ) {
            HandshakeFailed(=next, error) => ClientContextConnectFailed(
              context: remaining,
              reactor: next,
              error: error,
            ),
            HandshakeCompleted(=stream) => ClientContextConnected(
              context: remaining,
              stream: stream,
            ),
          },
        }
      },
    },
  }
}

type TakenSession = TakenSession(
  found: Option<SessionPointer>,
  rest: List<ResumableSession>,
)

/// Each session is offered once (RFC 8446 appendix C.4: reusing a ticket lets
/// observers link connections); closing the resumed stream keeps a fresh one.
function takeSession(sessions: List<ResumableSession>, serverName: String): TakenSession {
  return match sessions {
    [] => TakenSession(found: None, rest: []),
    [kept, ...rest] => if (kept.serverName == serverName) {
      produce TakenSession(found: Some(kept.session), rest: rest)
    } else {
      let later = takeSession(sessions: rest, serverName: serverName)
      produce TakenSession(
        found: later.found,
        rest: list.prepend(item: kept, onto: later.rest),
      )
    },
  }
}

/// `acceptServer` on a reusable context, which is returned either way.
export function acceptServerWithContext(
  context: =ServerContext,
  reactor: =Reactor,
  connection: Connection,
  timeoutMilliseconds: Int,
): =ServerContextStep {
  let ServerContext(symbols: symbols, context: pointer) = context
  let =kept = ServerContext(symbols: symbols, context: pointer)
  return match budgetFor(
    milliseconds: timeoutMilliseconds,
    operation: "tls.acceptServerWithContext",
  ) {
    Err(error) => ServerContextAcceptFailed(
      context: kept,
      reactor: closeRegistration(reactor: reactor, connection: connection),
      error: error,
    ),
    Ok(budget) => match newEngine(
      symbols: symbols,
      context: pointer,
      endpoint: ServerSide,
      resume: None,
    ) {
      Err(error) => ServerContextAcceptFailed(
        context: kept,
        reactor: closeRegistration(reactor: reactor, connection: connection),
        error: error,
      ),
      Ok(engine) => match serverHandshake(
        stream: TlsStream(engine: engine, reactor: reactor, connection: connection),
        budget: budget,
      ) {
        HandshakeFailed(=next, error) => ServerContextAcceptFailed(
          context: kept,
          reactor: next,
          error: error,
        ),
        HandshakeCompleted(=stream) => ServerContextAccepted(context: kept, stream: stream),
      },
    },
  }
}

/// Check, without waiting for input, that nothing arrived on a stream between
/// exchanges. Session tickets and key updates are absorbed; application data,
/// close_notify, EOF or a failure means the stream must not carry another
/// request.
export function probeIdle(stream: =TlsStream): =IdleStep {
  return match budgetFor(milliseconds: idleProbeMilliseconds, operation: "tls.probeIdle") {
    Err(error) => TlsNotIdle(reactor: abandon(stream: stream), error: error),
    Ok(budget) => probeWithin(stream: stream, budget: budget),
  }
}

function probeWithin(stream: =TlsStream, budget: Budget): =IdleStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  clearErrors(symbols: engine.symbols)
  let verdict = match perform(engine: engine, action: ReceivePlain(maximumBytes: 1)) {
    Err(error) => Some(error),
    Ok(attempt) => match attempt.received {
      Some(_) => Some(TlsProtocolFailed(message: "peer sent data on an idle TLS stream")),
      None => {
        let code = sslErrorCode(symbols: engine.symbols, ssl: engine.ssl, result: attempt.result)
        produce if (code == errorWantRead) {
          produce None
        } else if (code == errorZeroReturn) {
          produce Some(TlsProtocolFailed(message: "peer closed an idle TLS stream"))
        } else {
          produce Some(TlsProtocolFailed(message: failureText(
            engine: engine,
            action: ReceivePlain(maximumBytes: 1),
          )))
        }
      },
    },
  }
  let =current = TlsStream(engine: engine, reactor: reactor, connection: connection)
  return match verdict {
    Some(error) => TlsNotIdle(reactor: abandon(stream: current), error: error),
    None => match flush(stream: current, budget: budget) {
      DriveFailed(=failed, error) => TlsNotIdle(reactor: abandon(stream: failed), error: error),
      Driven(=flushed, _) => absorbIdleInput(stream: flushed, budget: budget),
    },
  }
}

function absorbIdleInput(stream: =TlsStream, budget: Budget): =IdleStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  return match remaining(budget: budget) {
    Err(error) => TlsNotIdle(
      reactor: abandon(stream: TlsStream(
        engine: engine, reactor: reactor, connection: connection,
      )),
      error: TlsTransportFailed(error: error),
    ),
    Ok(_) => match net.read(
      reactor: reactor,
      connection: connection,
      maximumBytes: wireReadBytes,
    ) {
      ReadWouldBlock(=next) => TlsIdle(
        stream: TlsStream(engine: engine, reactor: next, connection: connection),
      ),
      ReadEnd(=next) => TlsNotIdle(
        reactor: abandon(stream: TlsStream(
          engine: engine, reactor: next, connection: connection,
        )),
        error: TlsProtocolFailed(message: "peer closed an idle connection"),
      ),
      ReadFailed(=next, error) => TlsNotIdle(
        reactor: abandon(stream: TlsStream(
          engine: engine, reactor: next, connection: connection,
        )),
        error: TlsTransportFailed(error: error),
      ),
      ReadData(=next, ciphertext) => {
        let =current = TlsStream(engine: engine, reactor: next, connection: connection)
        produce match bufferInput(engine: engine, ciphertext: ciphertext) {
          Err(error) => TlsNotIdle(reactor: abandon(stream: current), error: error),
          Ok(_) => probeWithin(stream: current, budget: budget),
        }
      },
    },
  }
}

/// Read 1..maximumBytes decrypted bytes. `timeoutMilliseconds` bounds the
/// whole call, however the peer fragments its records.
export function read(
  stream: =TlsStream,
  maximumBytes: Int,
  timeoutMilliseconds: Int,
): =ReadStep {
  if (maximumBytes < 1 || maximumBytes > maximumReadBytes) {
    return TlsReadFailed(
      reactor: abandon(stream: stream),
      error: TlsTransportFailed(error: SystemError(
        kind: InvalidInput,
        operation: "tls.read",
        subject: None,
        code: None,
        message: "maximumBytes must be between 1 and 16777216",
      )),
    )
  }
  return match budgetFor(milliseconds: timeoutMilliseconds, operation: "tls.read") {
    Err(error) => TlsReadFailed(reactor: abandon(stream: stream), error: error),
    Ok(budget) => match drive(
      stream: stream,
      action: ReceivePlain(maximumBytes: maximumBytes),
      budget: budget,
    ) {
      DriveFailed(=failed, error) => TlsReadFailed(reactor: abandon(stream: failed), error: error),
      Driven(=next, outcome) => match outcome {
        Received(value) => TlsData(stream: next, bytes: value),
        _ => TlsEnd(stream: next),
      },
    },
  }
}

/// Unlike `read`, a deadline that passes while waiting for the peer returns the
/// still-open stream. Every other failure is terminal, including a deadline that
/// passes while sending a record TLS itself owes the peer, such as the answer to
/// a key update: the peer could not decrypt anything sent after a lost record.
export function readOrTimeout(
  stream: =TlsStream,
  timeoutMilliseconds: Int,
): =ReadTimeoutStep {
  return match budgetFor(milliseconds: timeoutMilliseconds, operation: "tls.readOrTimeout") {
    Err(error) => TlsReadTimeoutFailed(reactor: abandon(stream: stream), error: error),
    Ok(budget) => receiveWithin(stream: stream, budget: budget),
  }
}

function receiveWithin(stream: =TlsStream, budget: Budget): =ReadTimeoutStep {
  let action = ReceivePlain(maximumBytes: 65536)
  return match remaining(budget: budget) {
    // Input already fed to the session stays there for the next call.
    Err(error) => match error.kind {
      TimedOut => TlsReadTimedOut(stream: stream),
      _ => TlsReadTimeoutFailed(
        reactor: abandon(stream: stream),
        error: TlsTransportFailed(error: error),
      ),
    },
    Ok(_) => match advance(stream: stream, action: action, budget: budget) {
      AdvanceFailed(=failed, error) => TlsReadTimeoutFailed(
        reactor: abandon(stream: failed),
        error: error,
      ),
      Advanced(=next, outcome) => match outcome {
        Received(value) => TlsReadData(stream: next, data: value),
        _ => TlsReadEof(stream: next),
      },
      InputNeeded(=waiting) => match feed(stream: waiting, action: action, budget: budget) {
        Fed(=next) => receiveWithin(stream: next, budget: budget),
        FeedTimedOut(=idle) => TlsReadTimedOut(stream: idle),
        FeedFailed(=failed, error) => TlsReadTimeoutFailed(
          reactor: abandon(stream: failed),
          error: error,
        ),
      },
    },
  }
}

/// Encrypt and send all of `contents`. `timeoutMilliseconds` bounds the
/// whole call.
export function write(
  stream: =TlsStream,
  contents: Bytes,
  timeoutMilliseconds: Int,
): =WriteStep {
  return match budgetFor(milliseconds: timeoutMilliseconds, operation: "tls.write") {
    Err(error) => TlsWriteFailed(reactor: abandon(stream: stream), error: error),
    Ok(budget) => writeFrom(stream: stream, contents: contents, offset: 0, budget: budget),
  }
}

function writeFrom(
  stream: =TlsStream,
  contents: Bytes,
  offset: Int,
  budget: Budget,
): =WriteStep {
  let length = bytes.length(of: contents)
  if (offset >= length) {
    return TlsWritten(stream: stream)
  }
  let end = match offset + plainWriteChunk {
    Ok(value) => if (value > length) {
      produce length
    } else {
      produce value
    },
    Err(_) => length,
  }
  let chunk = if (offset == 0 && end == length) {
    produce contents
  } else {
    produce bytes.slice(of: contents, from: offset, to: end)
  }
  return match drive(stream: stream, action: SendPlain(contents: chunk), budget: budget) {
    DriveFailed(=failed, error) => TlsWriteFailed(reactor: abandon(stream: failed), error: error),
    Driven(=next, _) => writeFrom(stream: next, contents: contents, offset: end, budget: budget),
  }
}

/// Begin a full-duplex TLS exchange that writes `contents` while yielding any
/// incoming decrypted plaintext via `stepExchange`. `timeoutMilliseconds` bounds
/// idle time without read or write progress on this connection.
export function startExchange(
  stream: =TlsStream,
  contents: Bytes,
  timeoutMilliseconds: Int,
): =ExchangeStartStep {
  return match budgetFor(milliseconds: timeoutMilliseconds, operation: "tls.exchange") {
    Err(error) => TlsExchangeStartFailed(
      reactor: abandon(stream: stream),
      error: error,
    ),
    Ok(budget) => TlsExchangeStarted(exchange: TlsExchange(
      stream: stream,
      contents: contents,
      writeOffset: 0,
      pendingCiphertext: bytes.empty,
      pendingOffset: 0,
      interest: AwaitingRead,
      timeoutMilliseconds: timeoutMilliseconds,
      idleBudget: budget,
    )),
  }
}

/// Advance a full-duplex TLS exchange until either decrypted peer plaintext is
/// ready (`TlsExchangeData`), all of `contents` has been encrypted and flushed
/// to the socket (`TlsExchangeWritten`), the peer sent TLS `close_notify`
/// (`TlsExchangeEof`, releasing the stream and returning the reactor), or a
/// transport/TLS error occurs (`TlsExchangeFailed`).
export function stepExchange(exchange: =TlsExchange): =ExchangeStep {
  let TlsExchange(
    stream: =stream,
    contents: contents,
    writeOffset: writeOffset,
    pendingCiphertext: pendingCiphertext,
    pendingOffset: pendingOffset,
    interest: interest,
    timeoutMilliseconds: timeoutMilliseconds,
    idleBudget: idleBudget,
  ) = exchange
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  return driveExchange(
    engine: engine,
    reactor: reactor,
    connection: connection,
    contents: contents,
    writeOffset: writeOffset,
    pendingCiphertext: pendingCiphertext,
    pendingOffset: pendingOffset,
    interest: interest,
    timeoutMilliseconds: timeoutMilliseconds,
    idleBudget: idleBudget,
    readCheck: TryRead,
  )
}

/// Immediately tear down an in-progress exchange (for example after an
/// application protocol error), releasing the SSL object, socket registration,
/// and owned reactor without blocking for peer `close_notify`.
export function abortExchange(exchange: =TlsExchange): Result<TlsClosed, TlsError> {
  let TlsExchange(
    stream: =stream,
    contents: _,
    writeOffset: _,
    pendingCiphertext: _,
    pendingOffset: _,
    interest: _,
    timeoutMilliseconds: _,
    idleBudget: _,
  ) = exchange
  let =reactor = abandon(stream: stream)
  return match net.close(reactor: reactor) {
    Ok(_) => Ok(TlsClosed),
    Err(error) => Err(TlsTransportFailed(error: error)),
  }
}

function drainOutputInto(
  engine: Engine,
  existing: Bytes,
  existingOffset: Int,
): Result<PendingCiphertext, TlsError> {
  let pending = pendingOutput(engine: engine)
  if (pending <= 0) {
    return Ok(PendingCiphertext(bytes: existing, offset: existingOffset))
  }
  let existingLength = bytes.length(of: existing)
  let tail = if (existingOffset >= existingLength) {
    produce bytes.empty
  } else if (existingOffset == 0) {
    produce existing
  } else {
    produce bytes.slice(of: existing, from: existingOffset, to: existingLength)
  }
  let drained = try drainOutputLoop(engine: engine, acc: tail)
  return Ok(PendingCiphertext(bytes: drained, offset: 0))
}

function drainOutputLoop(engine: Engine, acc: Bytes): Result<Bytes, TlsError> {
  let pending = pendingOutput(engine: engine)
  if (pending <= 0) {
    return Ok(acc)
  }
  let chunk = if (pending > flushChunk) {
    produce flushChunk
  } else {
    produce pending
  }
  return match allocate(capacity: chunk) {
    BufferUnavailable => Err(outOfMemory(operation: "tls.exchange")),
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let =readFn = bioReadFunction(of: engine.symbols.bioRead)
      let drained = callBioRead(
        fn: *readFn,
        bio: engine.output,
        destination: *storage,
        capacity: CInt(value: chunk),
      )
      endBioRead(fn: readFn)
      let =owned = Buffer(storage: storage, reservation: reservation, capacity: capacity)
      produce if (drained.value <= 0 || drained.value > chunk) {
        discardBuffer(buffer: owned)
        produce Err(TlsProtocolFailed(message: "cannot drain TLS output"))
      } else {
        let ciphertext = freeze(buffer: owned, initialized: drained.value)
        let nextAcc = if (bytes.length(of: acc) == 0) {
          produce ciphertext
        } else {
          produce bytes.concat(left: acc, right: ciphertext)
        }
        produce drainOutputLoop(engine: engine, acc: nextAcc)
      }
    },
  }
}

function failExchange(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  error: TlsError,
): =ExchangeStep {
  return TlsExchangeFailed(
    reactor: abandon(stream: TlsStream(
      engine: engine,
      reactor: reactor,
      connection: connection,
    )),
    error: error,
  )
}

function finishExchangeWritten(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  interest: WriteInterest,
): =ExchangeStep {
  if (interest == AwaitingRead) {
    return TlsExchangeWritten(stream: TlsStream(
      engine: engine,
      reactor: reactor,
      connection: connection,
    ))
  }
  return match net.watch(reactor: reactor, connection: connection, interest: Readable) {
    WatchFailed(=next, error) => failExchange(
      engine: engine,
      reactor: next,
      connection: connection,
      error: TlsTransportFailed(error: error),
    ),
    Watching(=next) => TlsExchangeWritten(stream: TlsStream(
      engine: engine,
      reactor: next,
      connection: connection,
    )),
  }
}

type ReadCheck =
  | TryRead
  | SkipRead

function driveExchange(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  writeOffset: Int,
  pendingCiphertext: Bytes,
  pendingOffset: Int,
  interest: WriteInterest,
  timeoutMilliseconds: Int,
  idleBudget: Budget,
  readCheck: ReadCheck,
): =ExchangeStep {
  if (readCheck == TryRead) {
    clearErrors(symbols: engine.symbols)
    let readAction = ReceivePlain(maximumBytes: wireReadBytes)
    return match perform(engine: engine, action: readAction) {
      Err(error) => failExchange(
        engine: engine,
        reactor: reactor,
        connection: connection,
        error: error,
      ),
      Ok(attempt) => {
        let code = match attempt.received {
          Some(_) => 0,
          None => sslErrorCode(
            symbols: engine.symbols,
            ssl: engine.ssl,
            result: attempt.result,
          ),
        }
        let failure = match attempt.received {
          Some(_) => "",
          None => if (code == errorWantRead || code == errorZeroReturn) {
            produce ""
          } else {
            produce failureText(engine: engine, action: readAction)
          },
        }
        produce match drainOutputInto(
          engine: engine,
          existing: pendingCiphertext,
          existingOffset: pendingOffset,
        ) {
          Err(error) => failExchange(
            engine: engine,
            reactor: reactor,
            connection: connection,
            error: error,
          ),
          Ok(PendingCiphertext(nextCipher, nextOff)) => match attempt.received {
            Some(plaintext) => TlsExchangeData(
              exchange: TlsExchange(
                stream: TlsStream(
                  engine: engine,
                  reactor: reactor,
                  connection: connection,
                ),
                contents: contents,
                writeOffset: writeOffset,
                pendingCiphertext: nextCipher,
                pendingOffset: nextOff,
                interest: interest,
                timeoutMilliseconds: timeoutMilliseconds,
                idleBudget: idleBudget,
              ),
              bytes: plaintext,
            ),
            None => if (code == errorZeroReturn) {
              produce TlsExchangeEof(
                reactor: abandon(stream: TlsStream(
                  engine: engine,
                  reactor: reactor,
                  connection: connection,
                )),
              )
            } else if (code == errorWantRead) {
              produce driveExchangeWrite(
                engine: engine,
                reactor: reactor,
                connection: connection,
                contents: contents,
                writeOffset: writeOffset,
                pendingCiphertext: nextCipher,
                pendingOffset: nextOff,
                interest: interest,
                timeoutMilliseconds: timeoutMilliseconds,
                idleBudget: idleBudget,
              )
            } else {
              produce failExchange(
                engine: engine,
                reactor: reactor,
                connection: connection,
                error: classifyFailure(
                  engine: engine,
                  action: readAction,
                  message: failure,
                ),
              )
            },
          },
        }
      },
    }
  }
  return driveExchangeWrite(
    engine: engine,
    reactor: reactor,
    connection: connection,
    contents: contents,
    writeOffset: writeOffset,
    pendingCiphertext: pendingCiphertext,
    pendingOffset: pendingOffset,
    interest: interest,
    timeoutMilliseconds: timeoutMilliseconds,
    idleBudget: idleBudget,
  )
}

function driveExchangeWrite(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  writeOffset: Int,
  pendingCiphertext: Bytes,
  pendingOffset: Int,
  interest: WriteInterest,
  timeoutMilliseconds: Int,
  idleBudget: Budget,
): =ExchangeStep {
  if (pendingOffset < bytes.length(of: pendingCiphertext)) {
    return flushExchangeCiphertext(
      engine: engine,
      reactor: reactor,
      connection: connection,
      contents: contents,
      writeOffset: writeOffset,
      pendingCiphertext: pendingCiphertext,
      pendingOffset: pendingOffset,
      interest: interest,
      timeoutMilliseconds: timeoutMilliseconds,
      idleBudget: idleBudget,
    )
  }
  if (pendingOutput(engine: engine) > 0) {
    return match drainOutputInto(
      engine: engine,
      existing: bytes.empty,
      existingOffset: 0,
    ) {
      Err(error) => failExchange(
        engine: engine,
        reactor: reactor,
        connection: connection,
        error: error,
      ),
      Ok(PendingCiphertext(nextCipher, nextOff)) => flushExchangeCiphertext(
        engine: engine,
        reactor: reactor,
        connection: connection,
        contents: contents,
        writeOffset: writeOffset,
        pendingCiphertext: nextCipher,
        pendingOffset: nextOff,
        interest: interest,
        timeoutMilliseconds: timeoutMilliseconds,
        idleBudget: idleBudget,
      ),
    }
  }
  let totalWrite = bytes.length(of: contents)
  if (writeOffset >= totalWrite) {
    return finishExchangeWritten(
      engine: engine,
      reactor: reactor,
      connection: connection,
      interest: interest,
    )
  }
  let endOffset = match writeOffset + plainWriteChunk {
    Ok(value) => if (value > totalWrite) {
      produce totalWrite
    } else {
      produce value
    },
    Err(_) => totalWrite,
  }
  let chunk = if (writeOffset == 0 && endOffset == totalWrite) {
    produce contents
  } else {
    produce bytes.slice(of: contents, from: writeOffset, to: endOffset)
  }
  let writeAction = SendPlain(contents: chunk)
  clearErrors(symbols: engine.symbols)
  return match perform(engine: engine, action: writeAction) {
    Err(error) => failExchange(
      engine: engine,
      reactor: reactor,
      connection: connection,
      error: error,
    ),
    Ok(attempt) => {
      let wrote = attempt.result > 0
      let code = if (wrote) {
        produce 0
      } else {
        produce sslErrorCode(
          symbols: engine.symbols,
          ssl: engine.ssl,
          result: attempt.result,
        )
      }
      let failure = if (wrote || code == errorWantRead || code == errorZeroReturn) {
        produce ""
      } else {
        produce failureText(engine: engine, action: writeAction)
      }
      produce match drainOutputInto(
        engine: engine,
        existing: bytes.empty,
        existingOffset: 0,
      ) {
        Err(error) => failExchange(
          engine: engine,
          reactor: reactor,
          connection: connection,
          error: error,
        ),
        Ok(PendingCiphertext(nextCipher, nextOff)) => if (wrote) {
          produce match writeOffset + attempt.result {
            Err(_) => failExchange(
              engine: engine,
              reactor: reactor,
              connection: connection,
              error: TlsProtocolFailed(message: "TLS write offset overflow"),
            ),
            Ok(nextWriteOffset) => flushExchangeCiphertext(
              engine: engine,
              reactor: reactor,
              connection: connection,
              contents: contents,
              writeOffset: nextWriteOffset,
              pendingCiphertext: nextCipher,
              pendingOffset: nextOff,
              interest: interest,
              timeoutMilliseconds: timeoutMilliseconds,
              idleBudget: idleBudget,
            ),
          }
        } else if (code == errorWantRead) {
          produce flushExchangeCiphertext(
            engine: engine,
            reactor: reactor,
            connection: connection,
            contents: contents,
            writeOffset: writeOffset,
            pendingCiphertext: nextCipher,
            pendingOffset: nextOff,
            interest: interest,
            timeoutMilliseconds: timeoutMilliseconds,
            idleBudget: idleBudget,
          )
        } else if (code == errorZeroReturn) {
          produce failExchange(
            engine: engine,
            reactor: reactor,
            connection: connection,
            error: TlsProtocolFailed(message: "peer sent TLS close_notify"),
          )
        } else {
          produce failExchange(
            engine: engine,
            reactor: reactor,
            connection: connection,
            error: classifyFailure(
              engine: engine,
              action: writeAction,
              message: failure,
            ),
          )
        },
      }
    },
  }
}

function flushExchangeCiphertext(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  writeOffset: Int,
  pendingCiphertext: Bytes,
  pendingOffset: Int,
  interest: WriteInterest,
  timeoutMilliseconds: Int,
  idleBudget: Budget,
): =ExchangeStep {
  let cipherLength = bytes.length(of: pendingCiphertext)
  if (pendingOffset >= cipherLength) {
    return readExchangeCiphertext(
      engine: engine,
      reactor: reactor,
      connection: connection,
      contents: contents,
      writeOffset: writeOffset,
      pendingCiphertext: bytes.empty,
      pendingOffset: 0,
      interest: interest,
      timeoutMilliseconds: timeoutMilliseconds,
      idleBudget: idleBudget,
    )
  }
  return match net.writeFrom(
    reactor: reactor,
    connection: connection,
    contents: pendingCiphertext,
    from: pendingOffset,
  ) {
    WriteProgress(=nextReactor, count) => match budgetFor(
      milliseconds: timeoutMilliseconds,
      operation: "tls.exchange",
    ) {
      Err(error) => failExchange(
        engine: engine,
        reactor: nextReactor,
        connection: connection,
        error: error,
      ),
      Ok(freshBudget) => match pendingOffset + count {
        Err(_) => failExchange(
          engine: engine,
          reactor: nextReactor,
          connection: connection,
          error: TlsProtocolFailed(message: "TLS ciphertext write offset overflow"),
        ),
        Ok(nextOff) => if (nextOff >= cipherLength) {
          produce driveExchange(
            engine: engine,
            reactor: nextReactor,
            connection: connection,
            contents: contents,
            writeOffset: writeOffset,
            pendingCiphertext: bytes.empty,
            pendingOffset: 0,
            interest: interest,
            timeoutMilliseconds: timeoutMilliseconds,
            idleBudget: freshBudget,
            readCheck: SkipRead,
          )
        } else {
          produce driveExchange(
            engine: engine,
            reactor: nextReactor,
            connection: connection,
            contents: contents,
            writeOffset: writeOffset,
            pendingCiphertext: pendingCiphertext,
            pendingOffset: nextOff,
            interest: interest,
            timeoutMilliseconds: timeoutMilliseconds,
            idleBudget: freshBudget,
            readCheck: SkipRead,
          )
        },
      },
    },
    WriteFailed(=nextReactor, error) => failExchange(
      engine: engine,
      reactor: nextReactor,
      connection: connection,
      error: TlsTransportFailed(error: error),
    ),
    WriteWouldBlock(=nextReactor) => readExchangeCiphertext(
      engine: engine,
      reactor: nextReactor,
      connection: connection,
      contents: contents,
      writeOffset: writeOffset,
      pendingCiphertext: pendingCiphertext,
      pendingOffset: pendingOffset,
      interest: interest,
      timeoutMilliseconds: timeoutMilliseconds,
      idleBudget: idleBudget,
    ),
  }
}

function readExchangeCiphertext(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  writeOffset: Int,
  pendingCiphertext: Bytes,
  pendingOffset: Int,
  interest: WriteInterest,
  timeoutMilliseconds: Int,
  idleBudget: Budget,
): =ExchangeStep {
  return match net.read(
    reactor: reactor,
    connection: connection,
    maximumBytes: wireReadBytes,
  ) {
    ReadData(=nextReactor, ciphertext) => match budgetFor(
      milliseconds: timeoutMilliseconds,
      operation: "tls.exchange",
    ) {
      Err(error) => failExchange(
        engine: engine,
        reactor: nextReactor,
        connection: connection,
        error: error,
      ),
      Ok(freshBudget) => match bufferInput(
        engine: engine,
        ciphertext: ciphertext,
      ) {
        Err(error) => failExchange(
          engine: engine,
          reactor: nextReactor,
          connection: connection,
          error: error,
        ),
        Ok(_) => driveExchange(
          engine: engine,
          reactor: nextReactor,
          connection: connection,
          contents: contents,
          writeOffset: writeOffset,
          pendingCiphertext: pendingCiphertext,
          pendingOffset: pendingOffset,
          interest: interest,
          timeoutMilliseconds: timeoutMilliseconds,
          idleBudget: freshBudget,
          readCheck: TryRead,
        ),
      },
    },
    ReadEnd(=nextReactor) => failExchange(
      engine: engine,
      reactor: nextReactor,
      connection: connection,
      error: TlsProtocolFailed(
        message: "peer closed the connection without TLS close_notify",
      ),
    ),
    ReadFailed(=nextReactor, error) => failExchange(
      engine: engine,
      reactor: nextReactor,
      connection: connection,
      error: TlsTransportFailed(error: error),
    ),
    ReadWouldBlock(=nextReactor) => {
      let wanted = pendingOffset < bytes.length(of: pendingCiphertext) ? AwaitingWrite : AwaitingRead
      produce if (wanted == interest) {
        produce waitExchange(
          engine: engine,
          reactor: nextReactor,
          connection: connection,
          contents: contents,
          writeOffset: writeOffset,
          pendingCiphertext: pendingCiphertext,
          pendingOffset: pendingOffset,
          interest: interest,
          timeoutMilliseconds: timeoutMilliseconds,
          idleBudget: idleBudget,
        )
      } else {
        let nextInterest = if (wanted == AwaitingWrite) {
          produce ReadableAndWritable
        } else {
          produce Readable
        }
        produce match net.watch(
          reactor: nextReactor,
          connection: connection,
          interest: nextInterest,
        ) {
          WatchFailed(=failed, error) => failExchange(
            engine: engine,
            reactor: failed,
            connection: connection,
            error: TlsTransportFailed(error: error),
          ),
          Watching(=watched) => waitExchange(
            engine: engine,
            reactor: watched,
            connection: connection,
            contents: contents,
            writeOffset: writeOffset,
            pendingCiphertext: pendingCiphertext,
            pendingOffset: pendingOffset,
            interest: wanted,
            timeoutMilliseconds: timeoutMilliseconds,
            idleBudget: idleBudget,
          ),
        }
      }
    },
  }
}

function waitExchange(
  engine: Engine,
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  writeOffset: Int,
  pendingCiphertext: Bytes,
  pendingOffset: Int,
  interest: WriteInterest,
  timeoutMilliseconds: Int,
  idleBudget: Budget,
): =ExchangeStep {
  return match remaining(budget: idleBudget) {
    Err(error) => failExchange(
      engine: engine,
      reactor: reactor,
      connection: connection,
      error: TlsTransportFailed(error: error),
    ),
    Ok(waitTimeout) => match net.wait(reactor: reactor, timeout: waitTimeout) {
      Ready(=afterWait, _) => driveExchange(
        engine: engine,
        reactor: afterWait,
        connection: connection,
        contents: contents,
        writeOffset: writeOffset,
        pendingCiphertext: pendingCiphertext,
        pendingOffset: pendingOffset,
        interest: interest,
        timeoutMilliseconds: timeoutMilliseconds,
        idleBudget: idleBudget,
        readCheck: TryRead,
      ),
      WaitTimedOut(=afterWait) => failExchange(
        engine: engine,
        reactor: afterWait,
        connection: connection,
        error: TlsTransportFailed(error: timeoutError(operation: "tls.exchange")),
      ),
      ReactorWaitFailed(=afterWait, error) => failExchange(
        engine: engine,
        reactor: afterWait,
        connection: connection,
        error: TlsTransportFailed(error: error),
      ),
    },
  }
}

/// Send close_notify and wait up to 250 ms for the peer's, then release every
/// TLS resource and close the connection registration, returning the reactor.
/// The peer's close_notify, or no answer within 250 ms, is a clean close. A
/// peer that ends TCP without close_notify (possible truncation) or any other
/// TLS or transport failure is `TlsConnectionCloseFailed`; resources are
/// released either way.
export function closeConnection(stream: =TlsStream): =ConnectionCloseStep {
  return match shutdown(stream: stream) {
    ShutdownClean(=finished) => finishClose(stream: finished),
    ShutdownFailed(=failed, error) => TlsConnectionCloseFailed(
      reactor: abandon(stream: failed),
      error: error,
    ),
  }
}

function shutdown(stream: =TlsStream): =ShutdownStep {
  return match budgetFor(
    milliseconds: closeNotifyWriteMilliseconds,
    operation: "tls.close",
  ) {
    Err(error) => ShutdownFailed(stream: stream, error: error),
    Ok(budget) => match drive(stream: stream, action: SendCloseNotify, budget: budget) {
      DriveFailed(=failed, error) => ShutdownFailed(stream: failed, error: error),
      Driven(=sent, outcome) => match outcome {
        ShutdownSent(progress) => if (progress == ShutdownComplete) {
          produce ShutdownClean(stream: sent)
        } else {
          produce awaitPeerClose(stream: sent)
        },
        _ => ShutdownClean(stream: sent),
      },
    },
  }
}

/// Read and discard until the peer's close_notify, a failure, or the short
/// deadline. Closing right after our alert would make the peer's reply hit a
/// closed socket and reset the connection.
function awaitPeerClose(stream: =TlsStream): =ShutdownStep {
  return match budgetFor(
    milliseconds: closeNotifyWaitMilliseconds,
    operation: "tls.close",
  ) {
    Err(_) => ShutdownClean(stream: stream),
    Ok(budget) => drainUntilClosed(stream: stream, budget: budget),
  }
}

function drainUntilClosed(stream: =TlsStream, budget: Budget): =ShutdownStep {
  return match drive(stream: stream, action: ReceivePlain(maximumBytes: 16384), budget: budget) {
    DriveFailed(=failed, error) => match error {
      TlsTransportFailed(SystemError(
        kind: TimedOut,
        operation: _,
        subject: _,
        code: _,
        message: _,
      )) => ShutdownClean(stream: failed),
      _ => ShutdownFailed(stream: failed, error: error),
    },
    Driven(=next, outcome) => match outcome {
      Received(_) => drainUntilClosed(stream: next, budget: budget),
      _ => ShutdownClean(stream: next),
    },
  }
}

function finishClose(stream: =TlsStream): =ConnectionCloseStep {
  let TlsStream(engine: engine, reactor: =reactor, connection: connection) = stream
  releaseEngine(engine: engine)
  return match net.closeConnection(reactor: reactor, connection: connection) {
    RegistrationClosed(=next) => TlsConnectionClosed(reactor: next),
    RegistrationCloseFailed(=next, error) => TlsConnectionCloseFailed(
      reactor: next,
      error: TlsTransportFailed(error: error),
    ),
  }
}

/// `closeConnection`, then close the reactor itself. Use this for client
/// streams, whose reactor came from the upgraded socket. `Err` reports an
/// unclean close (including peer truncation); everything is still released.
export function close(stream: =TlsStream): Result<TlsClosed, TlsError> {
  return closeReactor(step: closeConnection(stream: stream))
}

function closeReactor(step: =ConnectionCloseStep): Result<TlsClosed, TlsError> {
  return match step {
    TlsConnectionClosed(=reactor) => match net.close(reactor: reactor) {
      Ok(_) => Ok(TlsClosed),
      Err(error) => Err(TlsTransportFailed(error: error)),
    },
    TlsConnectionCloseFailed(=reactor, error) => {
      // The TLS failure is the cause; it stays the reported error.
      match net.close(reactor: reactor) {
        Ok(_) => void,
        Err(_) => void,
      }
      produce Err(error)
    },
  }
}

/// `close`, keeping the stream's session in the context that opened it so the
/// next connection to the same server name can resume it instead of repeating
/// the certificate exchange. TLS 1.3 servers issue sessions only after the
/// handshake, so they are collected here rather than when connecting. A stream
/// opened by another context, or closed uncleanly, contributes nothing.
export function closeWithContext(context: =ClientContext, stream: =TlsStream): =ContextCloseStep {
  return match shutdown(stream: stream) {
    ShutdownFailed(=failed, error) => ClosedWithContext(
      context: context,
      result: closeReactor(step: TlsConnectionCloseFailed(
        reactor: abandon(stream: failed),
        error: error,
      )),
    ),
    ShutdownClean(=finished) => {
      let TlsStream(engine: engine, reactor: =reactor, connection: connection) = finished
      let ClientContext(symbols: symbols, context: pointer, sessions: sessions) = context
      let kept = if (engine.context == pointer) {
        produce keepSession(engine: engine, sessions: sessions)
      } else {
        produce sessions
      }
      produce ClosedWithContext(
        context: ClientContext(symbols: symbols, context: pointer, sessions: kept),
        result: closeReactor(step: finishClose(stream: TlsStream(
          engine: engine, reactor: reactor, connection: connection,
        ))),
      )
    },
  }
}

function keepSession(engine: Engine, sessions: List<ResumableSession>): List<ResumableSession> {
  let symbols = engine.symbols
  return match engine.endpoint {
    ServerSide => sessions,
    ClientOf(serverName) => {
      let =getFn = getSessionFunction(of: symbols.sslGetSession)
      let session = callGetSession(fn: *getFn, ssl: engine.ssl)
      endGetSession(fn: getFn)
      produce if (session == nullSession) {
        produce sessions
      } else {
        let =queryFn = sessionQueryFunction(of: symbols.sessionResumable)
        let resumable = callSessionQuery(fn: *queryFn, session: session)
        endSessionQuery(fn: queryFn)
        produce if (resumable.value == 1) {
          produce boundSessions(symbols: symbols, sessions: list.prepend(
            item: ResumableSession(serverName: serverName, session: session),
            onto: sessions,
          ))
        } else {
          freeSession(symbols: symbols, session: session)
          produce sessions
        }
      }
    },
  }
}

/// Free the oldest session once the newest one exceeds the bound.
function boundSessions(
  symbols: Symbols,
  sessions: List<ResumableSession>,
): List<ResumableSession> {
  return match list.length(of: sessions) {
    Err(_) => sessions,
    Ok(count) => if (count <= maximumResumableSessions) {
      produce sessions
    } else {
      produce match list.last(of: sessions) {
        None => sessions,
        Some(oldest) => {
          freeSession(symbols: symbols, session: oldest.session)
          produce list.dropLast(of: sessions)
        },
      }
    },
  }
}
