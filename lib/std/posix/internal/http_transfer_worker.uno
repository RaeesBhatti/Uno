// POSIX HTTPS transfer worker and its managed start/join owner.
//
// The worker speaks HTTP/1.1 itself and uses OpenSSL 3 `libssl` (plus `libz`
// when response decompression is requested) through dlopen/dlsym and opaque
// struct tags only: no third-party header and no link-time dependency.
//
// Every function reachable from the `thread callback` below is compiler-proved
// host-only. Values are imported scalar/pointer observations, all mutable
// memory belongs to the linear context owner retained by TransferTask, and no
// managed Uno value, allocation, panic, async operation, or unwind path can
// enter the worker thread.

import "uno:string"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "posix:clock" as clock
import { type RawDescriptor } from "posix:ffi/descriptor"
import "posix:io/fd" as stream
import { type =ReadStream, type =WriteStream } from "posix:io/fd"

extern "<stddef.h>" for posix {}
extern "<stdint.h>" for posix {}
extern "<stdio.h>" for posix {}
extern "<poll.h>" for posix {}
extern "<sys/types.h>" for posix {}
extern "<sys/socket.h>" for posix {}
extern "<netinet/in.h>" for posix {}
extern "<netinet/tcp.h>" for posix {}
extern "<arpa/inet.h>" for posix {}
extern "<fcntl.h>" for posix {}
extern "<dlfcn.h>" for posix {}
extern "<errno.h>" for posix {}
extern "<pthread.h>" for posix {}
extern "<signal.h>" for posix {}
extern "<stdlib.h>" for posix {}
extern "<string.h>" for posix {}
extern "<strings.h>" for posix {}
extern "<unistd.h>" for posix {}
extern "<time.h>" for posix {}

// OpenSSL and zlib are described only by their public opaque struct tags and
// exact function-pointer ABIs, exactly like `uno:internal/crypto_provider`.
extern "<netdb.h>" for posix {
  type "int" as CInt(value: Int)
  // Modes of worker-thread helpers. An ADT value is managed memory, which a
  // foreign thread must not touch, so each mode is a named host scalar.
  type "int" as TaskBuffer(value: Int)
  type "int" as DefaultPort(value: Int)
  type "int" as TlsLayer(value: Int)
  type "int" as HeaderMode(value: Int)
  type "int" as HeaderForwarding(value: Int)
  type "long" as CLong(value: Int)
  type "long long" as HostLongLong(value: Int)
  type "unsigned int" as HostUInt(value: Int)
  type "unsigned long" as HostULong(value: Int)
  type "uint64_t" as HostU64(value: Int)
  type "int64_t" as HostI64(value: Int)
  type "size_t" as HostSize(value: Int)
  type "ssize_t" as HostSignedSize(value: Int)
  type "uint32_t" as HostU32(value: Int)
  type "unsigned char" as HostByte(value: Int)
  type "char" as HostChar(value: Int)
  type "time_t" as HostTime(value: Int)
  type "nfds_t" as HostDescriptorCount(value: Int)
  type "short" as HostShort(value: Int)
  type "socklen_t" as HostSocketLength(value: Int)
  type "void *" as VoidPointer
  type "void *" as DynamicSymbol
  type "char const *" as ConstText
  type "struct sockaddr *" as SocketAddressPointer
  type "struct ssl_ctx_st *" as SslContextPointer
  type "struct ssl_st *" as SslPointer
  type "struct ssl_method_st const *" as SslMethodPointer
  type "struct x509_verify_param_st *" as VerifyParamPointer
  type "struct x509_st *" as CertificatePointer
  type "struct bio_st *" as BioPointer
  type "struct bio_method_st const *" as BioMethodPointer
  type "struct ossl_init_settings_st const *" as InitSettingsPointer
  type "struct x509_store_ctx_st *" as StoreContextPointer
  type "struct internal_state *" as ZStatePointer

  mutable view "char *" as CharView {
    interpret as charView(of: VoidPointer): CharView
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

  mutable view "int *" as IntView {
    get value as readInt(of: IntView): CInt
    set value as writeInt(of: IntView, to: CInt): void
  }

  mutable view "socklen_t *" as SocketLengthView {
    set value as writeSocketLength(of: SocketLengthView, to: HostSocketLength): void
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

  mutable view "struct addrinfo *" as AddressInfoView {
    get "ai_family" as addressFamily(of: AddressInfoView): CInt
    get "ai_socktype" as addressSocketType(of: AddressInfoView): CInt
    get "ai_protocol" as addressProtocol(of: AddressInfoView): CInt
    get "ai_addr" as socketAddress(of: AddressInfoView): SocketAddressPointer
    get "ai_addrlen" as socketAddressLength(of: AddressInfoView): HostSocketLength
    get "ai_next" as nextAddress(of: AddressInfoView): AddressInfoView
    set "ai_family" as setHintFamily(of: AddressInfoView, to: CInt): void
    set "ai_socktype" as setHintSocketType(of: AddressInfoView, to: CInt): void
    set "ai_flags" as setHintFlags(of: AddressInfoView, to: CInt): void
  }

  mutable view "struct addrinfo **" as AddressInfoSlot {
    get value as resolvedAddress(of: AddressInfoSlot): AddressInfoView
  }

  mutable view "struct z_stream_s *" as ZStreamView {
    set "next_in" as setInflateInput(of: ZStreamView, to: ByteView): void
    set "avail_in" as setInflateInputBytes(of: ZStreamView, to: HostUInt): void
    get "avail_in" as inflateInputBytes(of: ZStreamView): HostUInt
    set "next_out" as setInflateOutput(of: ZStreamView, to: ByteView): void
    set "avail_out" as setInflateOutputBytes(of: ZStreamView, to: HostUInt): void
    get "avail_out" as inflateOutputBytes(of: ZStreamView): HostUInt
  }

  constant "NULL" as nullVoid: VoidPointer
  constant "NULL" as nullChar: CharView
  constant "NULL" as nullConstText: ConstText
  constant "NULL" as nullSslContext: SslContextPointer
  constant "NULL" as nullSsl: SslPointer
  constant "NULL" as nullSslMethod: SslMethodPointer
  constant "NULL" as nullCertificate: CertificatePointer
  constant "NULL" as nullBio: BioPointer
  constant "NULL" as nullInitSettings: InitSettingsPointer
  constant "NULL" as nullAddressInfo: AddressInfoView

  mutable view "struct uno_http_transfer_context *" as TaskView {
    interpret as taskView(of: VoidPointer): TaskView
    get "body_descriptor" as bodyDescriptor(of: TaskView): CInt
    get "event_descriptor" as eventDescriptor(of: TaskView): CInt
    get "cancel_descriptor" as cancelDescriptor(of: TaskView): CInt
    get "socket_descriptor" as socketDescriptor(of: TaskView): CInt
    set "socket_descriptor" as setSocketDescriptor(of: TaskView, to: CInt): void
    get "sym_tls_client_method" as symTlsClientMethod(of: TaskView): DynamicSymbol
    get "sym_ctx_new" as symCtxNew(of: TaskView): DynamicSymbol
    get "sym_ctx_free" as symCtxFree(of: TaskView): DynamicSymbol
    get "sym_ctx_ctrl" as symCtxCtrl(of: TaskView): DynamicSymbol
    get "sym_ctx_set_verify" as symCtxSetVerify(of: TaskView): DynamicSymbol
    get "sym_ctx_load_locations" as symCtxLoadLocations(of: TaskView): DynamicSymbol
    get "sym_ctx_default_paths" as symCtxDefaultPaths(of: TaskView): DynamicSymbol
    get "sym_ssl_new" as symSslNew(of: TaskView): DynamicSymbol
    get "sym_ssl_free" as symSslFree(of: TaskView): DynamicSymbol
    get "sym_ssl_set_fd" as symSslSetFd(of: TaskView): DynamicSymbol
    get "sym_ssl_ctrl" as symSslCtrl(of: TaskView): DynamicSymbol
    get "sym_ssl_set1_host" as symSslSet1Host(of: TaskView): DynamicSymbol
    get "sym_ssl_get0_param" as symSslGet0Param(of: TaskView): DynamicSymbol
    get "sym_param_set1_ip" as symParamSet1Ip(of: TaskView): DynamicSymbol
    get "sym_ssl_connect" as symSslConnect(of: TaskView): DynamicSymbol
    get "sym_ssl_read" as symSslRead(of: TaskView): DynamicSymbol
    get "sym_ssl_write" as symSslWrite(of: TaskView): DynamicSymbol
    get "sym_ssl_get_error" as symSslGetError(of: TaskView): DynamicSymbol
    get "sym_ssl_verify_result" as symSslVerifyResult(of: TaskView): DynamicSymbol
    get "sym_ssl_peer_certificate" as symSslPeerCertificate(of: TaskView): DynamicSymbol
    get "sym_err_clear" as symErrClear(of: TaskView): DynamicSymbol
    get "sym_err_peek_last" as symErrPeekLast(of: TaskView): DynamicSymbol
    get "sym_bio_f_ssl" as symBioFSsl(of: TaskView): DynamicSymbol
    get "sym_bio_new" as symBioNew(of: TaskView): DynamicSymbol
    get "sym_bio_ctrl" as symBioCtrl(of: TaskView): DynamicSymbol
    get "sym_ssl_set_bio" as symSslSetBio(of: TaskView): DynamicSymbol
    get "sym_inflate_init" as symInflateInit(of: TaskView): DynamicSymbol
    get "sym_inflate_step" as symInflateStep(of: TaskView): DynamicSymbol
    get "sym_inflate_end" as symInflateEnd(of: TaskView): DynamicSymbol
    get "sym_inflate_reset" as symInflateReset(of: TaskView): DynamicSymbol
    get "sym_ssl_set_hostflags" as symSslSetHostflags(of: TaskView): DynamicSymbol
    get "sym_ssl_shutdown" as symSslShutdown(of: TaskView): DynamicSymbol
    get "zlib_version" as zlibVersion(of: TaskView): ConstText
    get "tls_context" as tlsContext(of: TaskView): SslContextPointer
    set "tls_context" as setTlsContext(of: TaskView, to: SslContextPointer): void
    get "tls_connection" as tlsConnection(of: TaskView): SslPointer
    set "tls_connection" as setTlsConnection(of: TaskView, to: SslPointer): void
    get "proxy_connection" as proxyConnection(of: TaskView): SslPointer
    set "proxy_connection" as setProxyConnection(of: TaskView, to: SslPointer): void
    get "io_connection" as ioConnection(of: TaskView): SslPointer
    set "io_connection" as setIoConnection(of: TaskView, to: SslPointer): void
    get "zstream" as zstream(of: TaskView): ZStreamView
    get "zstream_state" as zstreamState(of: TaskView): CInt
    set "zstream_state" as setZstreamState(of: TaskView, to: CInt): void
    get "method" as method(of: TaskView): CharView
    get "url" as url(of: TaskView): CharView
    get "proxy_url" as proxyUrl(of: TaskView): CharView
    get "user_agent" as userAgent(of: TaskView): CharView
    get "ca_bundle" as caBundle(of: TaskView): CharView
    get "header_block" as headerBlock(of: TaskView): CharView
    get "proxy_header_block" as proxyHeaderBlock(of: TaskView): CharView
    get "method_length" as methodLength(of: TaskView): HostSize
    get "url_length" as urlLength(of: TaskView): HostSize
    get "proxy_url_length" as proxyUrlLength(of: TaskView): HostSize
    get "maximum_request_bytes" as maximumRequestBytes(of: TaskView): HostSize
    get "maximum_response_bytes" as maximumResponseBytes(of: TaskView): HostSize
    get "maximum_response_header_bytes" as maximumResponseHeaderBytes(of: TaskView): HostSize
    get "request_capacity" as requestCapacity(of: TaskView): HostSize
    get "custom_user_agent" as customUserAgent(of: TaskView): CInt
    get "custom_accept_encoding" as customAcceptEncoding(of: TaskView): CInt
    get "custom_proxy_user_agent" as customProxyUserAgent(of: TaskView): CInt
    get "decompress_response" as decompressResponse(of: TaskView): CInt
    get "content_length" as contentLength(of: TaskView): HostI64
    get "deadline_nanoseconds" as deadlineNanoseconds(of: TaskView): HostI64
    get "maximum_redirects" as maximumRedirects(of: TaskView): CLong
    get "origin_host" as originHost(of: TaskView): CharView
    get "previous_host" as previousHost(of: TaskView): CharView
    get "proxy_host" as proxyHost(of: TaskView): CharView
    get "target" as target(of: TaskView): CharView
    get "scratch" as scratch(of: TaskView): CharView
    get "request" as request(of: TaskView): CharView
    get "io" as io(of: TaskView): CharView
    get "upload" as upload(of: TaskView): CharView
    get "inflated" as inflated(of: TaskView): CharView
    get "response_headers" as responseHeaders(of: TaskView): CharView
    get "number_text" as numberText(of: TaskView): CharView
    get "address_bytes" as addressBytes(of: TaskView): CharView
    get "event_kind" as eventKind(of: TaskView): ByteView
    get "io_octets" as ioOctets(of: TaskView): ByteView
    get "inflated_octets" as inflatedOctets(of: TaskView): ByteView
    get "event_word" as eventWord(of: TaskView): VoidPointer
    get "arithmetic" as arithmetic(of: TaskView): I64View
    get "poll_items" as pollItems(of: TaskView): PollView
    get "clock_output" as clockOutput(of: TaskView): TimespecView
    get "hints" as hints(of: TaskView): AddressInfoView
    get "resolved" as resolved(of: TaskView): AddressInfoSlot
    get "option_value" as optionValue(of: TaskView): IntView
    get "option_length" as optionLength(of: TaskView): SocketLengthView
    get "origin_ipv6" as originIpv6(of: TaskView): CInt
    set "origin_ipv6" as setOriginIpv6(of: TaskView, to: CInt): void
    get "origin_port" as originPort(of: TaskView): CInt
    set "origin_port" as setOriginPort(of: TaskView, to: CInt): void
    get "proxy_ipv6" as proxyIpv6(of: TaskView): CInt
    set "proxy_ipv6" as setProxyIpv6(of: TaskView, to: CInt): void
    get "proxy_port" as proxyPort(of: TaskView): CInt
    set "proxy_port" as setProxyPort(of: TaskView, to: CInt): void
    get "proxy_tls" as proxyTls(of: TaskView): CInt
    set "proxy_tls" as setProxyTls(of: TaskView, to: CInt): void
    get "parse_ipv6" as parseIpv6(of: TaskView): CInt
    set "parse_ipv6" as setParseIpv6(of: TaskView, to: CInt): void
    get "parse_port" as parsePort(of: TaskView): CInt
    set "parse_port" as setParsePort(of: TaskView, to: CInt): void
    get "error_code" as errorCode(of: TaskView): CInt
    set "error_code" as setErrorCode(of: TaskView, to: CInt): void
    get "final_head_sent" as finalHeadSent(of: TaskView): CInt
    set "final_head_sent" as setFinalHeadSent(of: TaskView, to: CInt): void
    get "response_chunked" as responseChunked(of: TaskView): CInt
    set "response_chunked" as setResponseChunked(of: TaskView, to: CInt): void
    get "framing_seen" as framingSeen(of: TaskView): CInt
    set "framing_seen" as setFramingSeen(of: TaskView, to: CInt): void
    get "response_has_location" as responseHasLocation(of: TaskView): CInt
    set "response_has_location" as setResponseHasLocation(of: TaskView, to: CInt): void
    get "response_encoding" as responseEncoding(of: TaskView): CInt
    set "response_encoding" as setResponseEncoding(of: TaskView, to: CInt): void
    get "encoding_seen" as encodingSeen(of: TaskView): CInt
    set "encoding_seen" as setEncodingSeen(of: TaskView, to: CInt): void
    get "redirects_followed" as redirectsFollowed(of: TaskView): CInt
    set "redirects_followed" as setRedirectsFollowed(of: TaskView, to: CInt): void
    get "use_get" as useGet(of: TaskView): CInt
    set "use_get" as setUseGet(of: TaskView, to: CInt): void
    get "strip_credentials" as stripCredentials(of: TaskView): CInt
    set "strip_credentials" as setStripCredentials(of: TaskView, to: CInt): void
    get "frame_open" as frameOpen(of: TaskView): CInt
    set "frame_open" as setFrameOpen(of: TaskView, to: CInt): void
    get "failure_grace" as failureGrace(of: TaskView): CInt
    set "failure_grace" as setFailureGrace(of: TaskView, to: CInt): void
    get "uploading" as uploading(of: TaskView): CInt
    set "uploading" as setUploading(of: TaskView, to: CInt): void
    get "early_response" as earlyResponse(of: TaskView): CInt
    set "early_response" as setEarlyResponse(of: TaskView, to: CInt): void
    get "tls_clean" as tlsClean(of: TaskView): CInt
    set "tls_clean" as setTlsClean(of: TaskView, to: CInt): void
    get "line_crlf" as lineCrlf(of: TaskView): CInt
    set "line_crlf" as setLineCrlf(of: TaskView, to: CInt): void
    get "grace_deadline" as graceDeadline(of: TaskView): HostI64
    set "grace_deadline" as setGraceDeadline(of: TaskView, to: HostI64): void
    get "shutdown_deadline" as shutdownDeadline(of: TaskView): HostI64
    set "shutdown_deadline" as setShutdownDeadline(of: TaskView, to: HostI64): void
    get "send_body" as sendBody(of: TaskView): CInt
    set "send_body" as setSendBody(of: TaskView, to: CInt): void
    get "target_length" as targetLength(of: TaskView): HostSize
    set "target_length" as setTargetLength(of: TaskView, to: HostSize): void
    get "scratch_length" as scratchLength(of: TaskView): HostSize
    set "scratch_length" as setScratchLength(of: TaskView, to: HostSize): void
    get "request_length" as requestLength(of: TaskView): HostSize
    set "request_length" as setRequestLength(of: TaskView, to: HostSize): void
    get "io_start" as ioStart(of: TaskView): HostSize
    set "io_start" as setIoStart(of: TaskView, to: HostSize): void
    get "io_end" as ioEnd(of: TaskView): HostSize
    set "io_end" as setIoEnd(of: TaskView, to: HostSize): void
    get "line_start" as lineStart(of: TaskView): HostSize
    set "line_start" as setLineStart(of: TaskView, to: HostSize): void
    get "line_length" as lineLength(of: TaskView): HostSize
    set "line_length" as setLineLength(of: TaskView, to: HostSize): void
    get "head_bytes" as headBytes(of: TaskView): HostSize
    set "head_bytes" as setHeadBytes(of: TaskView, to: HostSize): void
    get "parse_host_start" as parseHostStart(of: TaskView): HostSize
    set "parse_host_start" as setParseHostStart(of: TaskView, to: HostSize): void
    get "parse_host_length" as parseHostLength(of: TaskView): HostSize
    set "parse_host_length" as setParseHostLength(of: TaskView, to: HostSize): void
    get "parse_target_start" as parseTargetStart(of: TaskView): HostSize
    set "parse_target_start" as setParseTargetStart(of: TaskView, to: HostSize): void
    get "parse_target_end" as parseTargetEnd(of: TaskView): HostSize
    set "parse_target_end" as setParseTargetEnd(of: TaskView, to: HostSize): void
    get "uploaded_bytes" as uploadedBytes(of: TaskView): HostSize
    set "uploaded_bytes" as setUploadedBytes(of: TaskView, to: HostSize): void
    get "body_replay" as bodyReplay(of: TaskView): CharView
    get "replay_bytes" as replayBytes(of: TaskView): HostSize
    set "replay_bytes" as setReplayBytes(of: TaskView, to: HostSize): void
    get "downloaded_bytes" as downloadedBytes(of: TaskView): HostSize
    set "downloaded_bytes" as setDownloadedBytes(of: TaskView, to: HostSize): void
    get "response_header_bytes" as responseHeaderBytes(of: TaskView): HostSize
    set "response_header_bytes" as setResponseHeaderBytes(of: TaskView, to: HostSize): void
    get "location_offset" as locationOffset(of: TaskView): HostSize
    set "location_offset" as setLocationOffset(of: TaskView, to: HostSize): void
    get "location_length" as locationLength(of: TaskView): HostSize
    set "location_length" as setLocationLength(of: TaskView, to: HostSize): void
    get "response_status" as responseStatus(of: TaskView): CLong
    set "response_status" as setResponseStatus(of: TaskView, to: CLong): void
    get "error_detail" as errorDetail(of: TaskView): HostI64
    set "error_detail" as setErrorDetail(of: TaskView, to: HostI64): void
    get "response_content_length" as responseContentLength(of: TaskView): HostI64
    set "response_content_length" as setResponseContentLength(of: TaskView, to: HostI64): void
    get "body_close_error" as bodyCloseError(of: TaskView): CInt
    set "body_close_error" as setBodyCloseError(of: TaskView, to: CInt): void
    get "event_close_error" as eventCloseError(of: TaskView): CInt
    set "event_close_error" as setEventCloseError(of: TaskView, to: CInt): void
    get "cancel_close_error" as cancelCloseError(of: TaskView): CInt
    set "cancel_close_error" as setCancelCloseError(of: TaskView, to: CInt): void
    get "lit_http_version" as litHttpVersion(of: TaskView): CharView
    get "lit_status_prefix" as litStatusPrefix(of: TaskView): CharView
    get "lit_crlf" as litCrlf(of: TaskView): CharView
    get "lit_host_line" as litHostLine(of: TaskView): CharView
    get "lit_user_agent_line" as litUserAgentLine(of: TaskView): CharView
    get "lit_accept_encoding_line" as litAcceptEncodingLine(of: TaskView): CharView
    get "lit_content_length_line" as litContentLengthLine(of: TaskView): CharView
    get "lit_chunked_line" as litChunkedLine(of: TaskView): CharView
    get "lit_connection_close" as litConnectionClose(of: TaskView): CharView
    get "lit_connect" as litConnect(of: TaskView): CharView
    get "lit_get" as litGet(of: TaskView): CharView
    get "lit_head" as litHead(of: TaskView): CharView
    get "lit_post" as litPost(of: TaskView): CharView
    get "lit_put" as litPut(of: TaskView): CharView
    get "lit_patch" as litPatch(of: TaskView): CharView
    get "lit_https_scheme" as litHttpsScheme(of: TaskView): CharView
    get "lit_https_name" as litHttpsName(of: TaskView): CharView
    get "lit_http_name" as litHttpName(of: TaskView): CharView
    get "lit_content_length" as litContentLength(of: TaskView): CharView
    get "lit_transfer_encoding" as litTransferEncoding(of: TaskView): CharView
    get "lit_location" as litLocation(of: TaskView): CharView
    get "lit_content_encoding" as litContentEncoding(of: TaskView): CharView
    get "lit_authorization" as litAuthorization(of: TaskView): CharView
    get "lit_cookie" as litCookie(of: TaskView): CharView
    get "lit_digest" as litDigest(of: TaskView): CharView
    get "lit_last_modified" as litLastModified(of: TaskView): CharView
    get "lit_proxy_authorization" as litProxyAuthorization(of: TaskView): CharView
    get "lit_chunked" as litChunked(of: TaskView): CharView
    get "lit_gzip" as litGzip(of: TaskView): CharView
    get "lit_x_gzip" as litXGzip(of: TaskView): CharView
    get "lit_deflate" as litDeflate(of: TaskView): CharView
    get "lit_identity" as litIdentity(of: TaskView): CharView
    get "lit_hex_format" as litHexFormat(of: TaskView): CharView
    get "lit_decimal_format" as litDecimalFormat(of: TaskView): CharView
    get "lit_last_chunk" as litLastChunk(of: TaskView): CharView
    get "lit_slash" as litSlash(of: TaskView): CharView
  }

  storage "char" array as =CharStorage {
    zeroed as makeChars(capacity: Int): =CharStorage
    address as charsPointer(of: *CharStorage): VoidPointer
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

  storage "int" as =IntStorage {
    zeroed as makeInt(): =IntStorage
    address as intAddress(of: *IntStorage): IntView
    end as endInt(of: =IntStorage): void
  }

  storage "socklen_t" as =SocketLengthStorage {
    zeroed as makeSocketLength(): =SocketLengthStorage
    address as socketLengthAddress(of: *SocketLengthStorage): SocketLengthView
    end as endSocketLength(of: =SocketLengthStorage): void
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

  storage "struct addrinfo" as =HintsStorage {
    zeroed as makeHints(): =HintsStorage
    address as hintsAddress(of: *HintsStorage): AddressInfoView
    end as endHints(of: =HintsStorage): void
  }

  storage "struct addrinfo *" as =AddressSlotStorage {
    zeroed as makeAddressSlot(): =AddressSlotStorage
    address as addressSlotAddress(of: *AddressSlotStorage): AddressInfoSlot
    end as endAddressSlot(of: =AddressSlotStorage): void
  }

  // zlib's public `struct z_stream_s` (zlib.h), member for member with its
  // exact C types. `inflateInit2_` also rejects a mismatched struct size.
  storage "struct z_stream_s" as =ZStreamStorage {
    layout {
      "next_in": ByteView,
      "avail_in": HostUInt,
      "total_in": HostULong,
      "next_out": ByteView,
      "avail_out": HostUInt,
      "total_out": HostULong,
      "msg": CharView,
      "state": ZStatePointer,
      // alloc_func/free_func: layouts admit only data-pointer member types;
      // both members stay NULL (zlib's default allocator), and a NULL
      // function pointer has the same size and representation here.
      "zalloc": VoidPointer,
      "zfree": VoidPointer,
      "opaque": VoidPointer,
      "data_type": CInt,
      "adler": HostULong,
      "reserved": HostULong,
    }
    zeroed as makeZStream(): =ZStreamStorage
    address as zStreamAddress(of: *ZStreamStorage): ZStreamView
    end as endZStream(of: =ZStreamStorage): void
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
      "socket_descriptor": CInt,
      "sym_tls_client_method": DynamicSymbol,
      "sym_ctx_new": DynamicSymbol,
      "sym_ctx_free": DynamicSymbol,
      "sym_ctx_ctrl": DynamicSymbol,
      "sym_ctx_set_verify": DynamicSymbol,
      "sym_ctx_load_locations": DynamicSymbol,
      "sym_ctx_default_paths": DynamicSymbol,
      "sym_ssl_new": DynamicSymbol,
      "sym_ssl_free": DynamicSymbol,
      "sym_ssl_set_fd": DynamicSymbol,
      "sym_ssl_ctrl": DynamicSymbol,
      "sym_ssl_set1_host": DynamicSymbol,
      "sym_ssl_get0_param": DynamicSymbol,
      "sym_param_set1_ip": DynamicSymbol,
      "sym_ssl_connect": DynamicSymbol,
      "sym_ssl_read": DynamicSymbol,
      "sym_ssl_write": DynamicSymbol,
      "sym_ssl_get_error": DynamicSymbol,
      "sym_ssl_verify_result": DynamicSymbol,
      "sym_ssl_peer_certificate": DynamicSymbol,
      "sym_err_clear": DynamicSymbol,
      "sym_err_peek_last": DynamicSymbol,
      "sym_bio_f_ssl": DynamicSymbol,
      "sym_bio_new": DynamicSymbol,
      "sym_bio_ctrl": DynamicSymbol,
      "sym_ssl_set_bio": DynamicSymbol,
      "sym_inflate_init": DynamicSymbol,
      "sym_inflate_step": DynamicSymbol,
      "sym_inflate_end": DynamicSymbol,
      "sym_inflate_reset": DynamicSymbol,
      "sym_ssl_set_hostflags": DynamicSymbol,
      "sym_ssl_shutdown": DynamicSymbol,
      "zlib_version": ConstText,
      "tls_context": SslContextPointer,
      "tls_connection": SslPointer,
      "proxy_connection": SslPointer,
      "io_connection": SslPointer,
      "zstream": ZStreamView,
      "zstream_state": CInt,
      "method": CharView,
      "url": CharView,
      "proxy_url": CharView,
      "user_agent": CharView,
      "ca_bundle": CharView,
      "header_block": CharView,
      "proxy_header_block": CharView,
      "method_length": HostSize,
      "url_length": HostSize,
      "proxy_url_length": HostSize,
      "maximum_request_bytes": HostSize,
      "maximum_response_bytes": HostSize,
      "maximum_response_header_bytes": HostSize,
      "request_capacity": HostSize,
      "custom_user_agent": CInt,
      "custom_accept_encoding": CInt,
      "custom_proxy_user_agent": CInt,
      "decompress_response": CInt,
      "content_length": HostI64,
      "deadline_nanoseconds": HostI64,
      "maximum_redirects": CLong,
      "origin_host": CharView,
      "previous_host": CharView,
      "proxy_host": CharView,
      "target": CharView,
      "scratch": CharView,
      "request": CharView,
      "io": CharView,
      "upload": CharView,
      "inflated": CharView,
      "response_headers": CharView,
      "number_text": CharView,
      "address_bytes": CharView,
      "event_kind": ByteView,
      "io_octets": ByteView,
      "inflated_octets": ByteView,
      "event_word": VoidPointer,
      "arithmetic": I64View,
      "poll_items": PollView,
      "clock_output": TimespecView,
      "hints": AddressInfoView,
      "resolved": AddressInfoSlot,
      "option_value": IntView,
      "option_length": SocketLengthView,
      "origin_ipv6": CInt,
      "origin_port": CInt,
      "proxy_ipv6": CInt,
      "proxy_port": CInt,
      "proxy_tls": CInt,
      "parse_ipv6": CInt,
      "parse_port": CInt,
      "error_code": CInt,
      "final_head_sent": CInt,
      "response_chunked": CInt,
      "framing_seen": CInt,
      "response_has_location": CInt,
      "response_encoding": CInt,
      "encoding_seen": CInt,
      "redirects_followed": CInt,
      "use_get": CInt,
      "strip_credentials": CInt,
      "frame_open": CInt,
      "failure_grace": CInt,
      "uploading": CInt,
      "early_response": CInt,
      "tls_clean": CInt,
      "line_crlf": CInt,
      "grace_deadline": HostI64,
      "shutdown_deadline": HostI64,
      "send_body": CInt,
      "target_length": HostSize,
      "scratch_length": HostSize,
      "request_length": HostSize,
      "io_start": HostSize,
      "io_end": HostSize,
      "line_start": HostSize,
      "line_length": HostSize,
      "head_bytes": HostSize,
      "parse_host_start": HostSize,
      "parse_host_length": HostSize,
      "parse_target_start": HostSize,
      "parse_target_end": HostSize,
      "uploaded_bytes": HostSize,
      "body_replay": CharView,
      "replay_bytes": HostSize,
      "downloaded_bytes": HostSize,
      "response_header_bytes": HostSize,
      "location_offset": HostSize,
      "location_length": HostSize,
      "response_status": CLong,
      "error_detail": HostI64,
      "response_content_length": HostI64,
      "body_close_error": CInt,
      "event_close_error": CInt,
      "cancel_close_error": CInt,
      "lit_http_version": CharView,
      "lit_status_prefix": CharView,
      "lit_crlf": CharView,
      "lit_host_line": CharView,
      "lit_user_agent_line": CharView,
      "lit_accept_encoding_line": CharView,
      "lit_content_length_line": CharView,
      "lit_chunked_line": CharView,
      "lit_connection_close": CharView,
      "lit_connect": CharView,
      "lit_get": CharView,
      "lit_head": CharView,
      "lit_post": CharView,
      "lit_put": CharView,
      "lit_patch": CharView,
      "lit_https_scheme": CharView,
      "lit_https_name": CharView,
      "lit_http_name": CharView,
      "lit_content_length": CharView,
      "lit_transfer_encoding": CharView,
      "lit_location": CharView,
      "lit_content_encoding": CharView,
      "lit_authorization": CharView,
      "lit_cookie": CharView,
      "lit_digest": CharView,
      "lit_last_modified": CharView,
      "lit_proxy_authorization": CharView,
      "lit_chunked": CharView,
      "lit_gzip": CharView,
      "lit_x_gzip": CharView,
      "lit_deflate": CharView,
      "lit_identity": CharView,
      "lit_hex_format": CharView,
      "lit_decimal_format": CharView,
      "lit_last_chunk": CharView,
      "lit_slash": CharView,
    }
    zeroed as makeTaskStorage(): =TaskStorage
    address as taskAddress(of: *TaskStorage): VoidPointer
    set "body_descriptor" as initBodyDescriptor(of: *TaskStorage, to: RawDescriptor): void
    set "event_descriptor" as initEventDescriptor(of: *TaskStorage, to: RawDescriptor): void
    set "cancel_descriptor" as initCancelDescriptor(of: *TaskStorage, to: RawDescriptor): void
    set "socket_descriptor" as initSocketDescriptor(of: *TaskStorage, to: CInt): void
    set "sym_tls_client_method" as initSymTlsClientMethod(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ctx_new" as initSymCtxNew(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ctx_free" as initSymCtxFree(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ctx_ctrl" as initSymCtxCtrl(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ctx_set_verify" as initSymCtxSetVerify(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ctx_load_locations" as initSymCtxLoadLocations(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ctx_default_paths" as initSymCtxDefaultPaths(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_new" as initSymSslNew(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_free" as initSymSslFree(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_set_fd" as initSymSslSetFd(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_ctrl" as initSymSslCtrl(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_set1_host" as initSymSslSet1Host(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_get0_param" as initSymSslGet0Param(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_param_set1_ip" as initSymParamSet1Ip(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_connect" as initSymSslConnect(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_read" as initSymSslRead(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_write" as initSymSslWrite(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_get_error" as initSymSslGetError(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_verify_result" as initSymSslVerifyResult(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_peer_certificate" as initSymSslPeerCertificate(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_err_clear" as initSymErrClear(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_err_peek_last" as initSymErrPeekLast(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_bio_f_ssl" as initSymBioFSsl(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_bio_new" as initSymBioNew(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_bio_ctrl" as initSymBioCtrl(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_set_bio" as initSymSslSetBio(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_inflate_init" as initSymInflateInit(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_inflate_step" as initSymInflateStep(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_inflate_end" as initSymInflateEnd(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_inflate_reset" as initSymInflateReset(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_set_hostflags" as initSymSslSetHostflags(of: *TaskStorage, to: DynamicSymbol): void
    set "sym_ssl_shutdown" as initSymSslShutdown(of: *TaskStorage, to: DynamicSymbol): void
    set "zlib_version" as initZlibVersion(of: *TaskStorage, to: ConstText): void
    set "zstream" as initZstream(of: *TaskStorage, to: ZStreamView): void
    set "method" as initMethod(of: *TaskStorage, to: CharView): void
    set "url" as initUrl(of: *TaskStorage, to: CharView): void
    set "proxy_url" as initProxyUrl(of: *TaskStorage, to: CharView): void
    set "user_agent" as initUserAgent(of: *TaskStorage, to: CharView): void
    set "ca_bundle" as initCaBundle(of: *TaskStorage, to: CharView): void
    set "header_block" as initHeaderBlock(of: *TaskStorage, to: CharView): void
    set "proxy_header_block" as initProxyHeaderBlock(of: *TaskStorage, to: CharView): void
    set "method_length" as initMethodLength(of: *TaskStorage, to: HostSize): void
    set "url_length" as initUrlLength(of: *TaskStorage, to: HostSize): void
    set "proxy_url_length" as initProxyUrlLength(of: *TaskStorage, to: HostSize): void
    set "maximum_request_bytes" as initMaximumRequestBytes(of: *TaskStorage, to: HostSize): void
    set "maximum_response_bytes" as initMaximumResponseBytes(of: *TaskStorage, to: HostSize): void
    set "maximum_response_header_bytes" as initMaximumResponseHeaderBytes(of: *TaskStorage, to: HostSize): void
    set "request_capacity" as initRequestCapacity(of: *TaskStorage, to: HostSize): void
    set "custom_user_agent" as initCustomUserAgent(of: *TaskStorage, to: CInt): void
    set "custom_accept_encoding" as initCustomAcceptEncoding(of: *TaskStorage, to: CInt): void
    set "custom_proxy_user_agent" as initCustomProxyUserAgent(of: *TaskStorage, to: CInt): void
    set "decompress_response" as initDecompressResponse(of: *TaskStorage, to: CInt): void
    set "content_length" as initContentLength(of: *TaskStorage, to: HostI64): void
    set "deadline_nanoseconds" as initDeadlineNanoseconds(of: *TaskStorage, to: HostI64): void
    set "maximum_redirects" as initMaximumRedirects(of: *TaskStorage, to: CLong): void
    set "origin_host" as initOriginHost(of: *TaskStorage, to: CharView): void
    set "previous_host" as initPreviousHost(of: *TaskStorage, to: CharView): void
    set "proxy_host" as initProxyHost(of: *TaskStorage, to: CharView): void
    set "target" as initTarget(of: *TaskStorage, to: CharView): void
    set "scratch" as initScratch(of: *TaskStorage, to: CharView): void
    set "request" as initRequest(of: *TaskStorage, to: CharView): void
    set "io" as initIo(of: *TaskStorage, to: CharView): void
    set "upload" as initUpload(of: *TaskStorage, to: CharView): void
    set "inflated" as initInflated(of: *TaskStorage, to: CharView): void
    set "response_headers" as initResponseHeaders(of: *TaskStorage, to: CharView): void
    set "number_text" as initNumberText(of: *TaskStorage, to: CharView): void
    set "address_bytes" as initAddressBytes(of: *TaskStorage, to: CharView): void
    set "event_kind" as initEventKind(of: *TaskStorage, to: ByteView): void
    set "io_octets" as initIoOctets(of: *TaskStorage, to: ByteView): void
    set "inflated_octets" as initInflatedOctets(of: *TaskStorage, to: ByteView): void
    set "event_word" as initEventWord(of: *TaskStorage, to: VoidPointer): void
    set "arithmetic" as initArithmetic(of: *TaskStorage, to: I64View): void
    set "poll_items" as initPollItems(of: *TaskStorage, to: PollView): void
    set "clock_output" as initClockOutput(of: *TaskStorage, to: TimespecView): void
    set "hints" as initHints(of: *TaskStorage, to: AddressInfoView): void
    set "resolved" as initResolved(of: *TaskStorage, to: AddressInfoSlot): void
    set "option_value" as initOptionValue(of: *TaskStorage, to: IntView): void
    set "option_length" as initOptionLength(of: *TaskStorage, to: SocketLengthView): void
    set "send_body" as initSendBody(of: *TaskStorage, to: CInt): void
    set "body_replay" as initBodyReplay(of: *TaskStorage, to: CharView): void
    get "body_close_error" as storedBodyCloseError(of: *TaskStorage): CInt
    get "event_close_error" as storedEventCloseError(of: *TaskStorage): CInt
    get "cancel_close_error" as storedCancelCloseError(of: *TaskStorage): CInt
    set "lit_http_version" as initLitHttpVersion(of: *TaskStorage, to: CharView): void
    set "lit_status_prefix" as initLitStatusPrefix(of: *TaskStorage, to: CharView): void
    set "lit_crlf" as initLitCrlf(of: *TaskStorage, to: CharView): void
    set "lit_host_line" as initLitHostLine(of: *TaskStorage, to: CharView): void
    set "lit_user_agent_line" as initLitUserAgentLine(of: *TaskStorage, to: CharView): void
    set "lit_accept_encoding_line" as initLitAcceptEncodingLine(of: *TaskStorage, to: CharView): void
    set "lit_content_length_line" as initLitContentLengthLine(of: *TaskStorage, to: CharView): void
    set "lit_chunked_line" as initLitChunkedLine(of: *TaskStorage, to: CharView): void
    set "lit_connection_close" as initLitConnectionClose(of: *TaskStorage, to: CharView): void
    set "lit_connect" as initLitConnect(of: *TaskStorage, to: CharView): void
    set "lit_get" as initLitGet(of: *TaskStorage, to: CharView): void
    set "lit_head" as initLitHead(of: *TaskStorage, to: CharView): void
    set "lit_post" as initLitPost(of: *TaskStorage, to: CharView): void
    set "lit_put" as initLitPut(of: *TaskStorage, to: CharView): void
    set "lit_patch" as initLitPatch(of: *TaskStorage, to: CharView): void
    set "lit_https_scheme" as initLitHttpsScheme(of: *TaskStorage, to: CharView): void
    set "lit_https_name" as initLitHttpsName(of: *TaskStorage, to: CharView): void
    set "lit_http_name" as initLitHttpName(of: *TaskStorage, to: CharView): void
    set "lit_content_length" as initLitContentLength(of: *TaskStorage, to: CharView): void
    set "lit_transfer_encoding" as initLitTransferEncoding(of: *TaskStorage, to: CharView): void
    set "lit_location" as initLitLocation(of: *TaskStorage, to: CharView): void
    set "lit_content_encoding" as initLitContentEncoding(of: *TaskStorage, to: CharView): void
    set "lit_authorization" as initLitAuthorization(of: *TaskStorage, to: CharView): void
    set "lit_cookie" as initLitCookie(of: *TaskStorage, to: CharView): void
    set "lit_digest" as initLitDigest(of: *TaskStorage, to: CharView): void
    set "lit_last_modified" as initLitLastModified(of: *TaskStorage, to: CharView): void
    set "lit_proxy_authorization" as initLitProxyAuthorization(of: *TaskStorage, to: CharView): void
    set "lit_chunked" as initLitChunked(of: *TaskStorage, to: CharView): void
    set "lit_gzip" as initLitGzip(of: *TaskStorage, to: CharView): void
    set "lit_x_gzip" as initLitXGzip(of: *TaskStorage, to: CharView): void
    set "lit_deflate" as initLitDeflate(of: *TaskStorage, to: CharView): void
    set "lit_identity" as initLitIdentity(of: *TaskStorage, to: CharView): void
    set "lit_hex_format" as initLitHexFormat(of: *TaskStorage, to: CharView): void
    set "lit_decimal_format" as initLitDecimalFormat(of: *TaskStorage, to: CharView): void
    set "lit_last_chunk" as initLitLastChunk(of: *TaskStorage, to: CharView): void
    set "lit_slash" as initLitSlash(of: *TaskStorage, to: CharView): void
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
  function type "struct ssl_method_st const *(*)(void)" as =ClientMethodFunction {
    symbol as clientMethodFunction(of: DynamicSymbol): =ClientMethodFunction
    call as callClientMethod(fn: *=ClientMethodFunction): SslMethodPointer
    end as endClientMethod(fn: =ClientMethodFunction): void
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
    call as callLoadLocations(fn: *=LoadLocationsFunction, context: SslContextPointer, file: CharView, directory: ConstText): CInt
    end as endLoadLocations(fn: =LoadLocationsFunction): void
  }
  function type "int (*)(struct ssl_ctx_st *)" as =DefaultPathsFunction {
    symbol as defaultPathsFunction(of: DynamicSymbol): =DefaultPathsFunction
    call as callDefaultPaths(fn: *=DefaultPathsFunction, context: SslContextPointer): CInt
    end as endDefaultPaths(fn: =DefaultPathsFunction): void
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
  function type "int (*)(struct ssl_st *, int)" as =SslIntFunction {
    symbol as sslIntFunction(of: DynamicSymbol): =SslIntFunction
    call as callSslInt(fn: *=SslIntFunction, ssl: SslPointer, value: CInt): CInt
    end as endSslInt(fn: =SslIntFunction): void
  }
  function type "int (*)(struct ssl_st const *, int)" as =SslErrorFunction {
    symbol as sslErrorFunction(of: DynamicSymbol): =SslErrorFunction
    call as callSslError(fn: *=SslErrorFunction, ssl: SslPointer, result: CInt): CInt
    end as endSslError(fn: =SslErrorFunction): void
  }
  function type "void (*)(struct ssl_st *, unsigned int)" as =HostFlagsFunction {
    symbol as hostFlagsFunction(of: DynamicSymbol): =HostFlagsFunction
    call as callHostFlags(fn: *=HostFlagsFunction, ssl: SslPointer, flags: HostUInt): void
    end as endHostFlags(fn: =HostFlagsFunction): void
  }
  function type "int (*)(struct ssl_st *)" as =SslActionFunction {
    symbol as sslActionFunction(of: DynamicSymbol): =SslActionFunction
    call as callSslAction(fn: *=SslActionFunction, ssl: SslPointer): CInt
    end as endSslAction(fn: =SslActionFunction): void
  }
  function type "long (*)(struct ssl_st *, int, long, void *)" as =SslControlFunction {
    symbol as sslControlFunction(of: DynamicSymbol): =SslControlFunction
    call as callSslControl(fn: *=SslControlFunction, ssl: SslPointer, command: CInt, argument: CLong, pointer: CharView): CLong
    end as endSslControl(fn: =SslControlFunction): void
  }
  function type "int (*)(struct ssl_st *, char const *)" as =SetHostFunction {
    symbol as setHostFunction(of: DynamicSymbol): =SetHostFunction
    call as callSetHost(fn: *=SetHostFunction, ssl: SslPointer, host: CharView): CInt
    end as endSetHost(fn: =SetHostFunction): void
  }
  function type "struct x509_verify_param_st *(*)(struct ssl_st *)" as =GetParamFunction {
    symbol as getParamFunction(of: DynamicSymbol): =GetParamFunction
    call as callGetParam(fn: *=GetParamFunction, ssl: SslPointer): VerifyParamPointer
    end as endGetParam(fn: =GetParamFunction): void
  }
  function type "int (*)(struct x509_verify_param_st *, char const *)" as =SetIpFunction {
    symbol as setIpFunction(of: DynamicSymbol): =SetIpFunction
    call as callSetIp(fn: *=SetIpFunction, parameters: VerifyParamPointer, address: CharView): CInt
    end as endSetIp(fn: =SetIpFunction): void
  }
  function type "int (*)(struct ssl_st *, void *, int)" as =SslReadFunction {
    symbol as sslReadFunction(of: DynamicSymbol): =SslReadFunction
    call as callSslRead(fn: *=SslReadFunction, ssl: SslPointer, destination: CharView, capacity: CInt): CInt
    end as endSslRead(fn: =SslReadFunction): void
  }
  function type "int (*)(struct ssl_st *, void const *, int)" as =SslWriteFunction {
    symbol as sslWriteFunction(of: DynamicSymbol): =SslWriteFunction
    call as callSslWrite(fn: *=SslWriteFunction, ssl: SslPointer, source: CharView, length: CInt): CInt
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
  function type "long (*)(struct bio_st *, int, long, void *)" as =BioControlFunction {
    symbol as bioControlFunction(of: DynamicSymbol): =BioControlFunction
    call as callBioControl(fn: *=BioControlFunction, bio: BioPointer, command: CInt, argument: CLong, pointer: SslPointer): CLong
    end as endBioControl(fn: =BioControlFunction): void
  }
  function type "void (*)(struct ssl_st *, struct bio_st *, struct bio_st *)" as =SetBioFunction {
    symbol as setBioFunction(of: DynamicSymbol): =SetBioFunction
    call as callSetBio(fn: *=SetBioFunction, ssl: SslPointer, read: BioPointer, write: BioPointer): void
    end as endSetBio(fn: =SetBioFunction): void
  }

  function type "char const *(*)(void)" as =ZlibVersionFunction {
    symbol as zlibVersionFunction(of: DynamicSymbol): =ZlibVersionFunction
    call as callZlibVersion(fn: *=ZlibVersionFunction): ConstText
    end as endZlibVersion(fn: =ZlibVersionFunction): void
  }
  function type "int (*)(struct z_stream_s *, int, char const *, int)" as =InflateInitFunction {
    symbol as inflateInitFunction(of: DynamicSymbol): =InflateInitFunction
    call as callInflateInit(fn: *=InflateInitFunction, stream: ZStreamView, windowBits: CInt, version: ConstText, streamSize: CInt): CInt
    end as endInflateInit(fn: =InflateInitFunction): void
  }
  function type "int (*)(struct z_stream_s *, int)" as =InflateFunction {
    symbol as inflateFunction(of: DynamicSymbol): =InflateFunction
    call as callInflate(fn: *=InflateFunction, stream: ZStreamView, flush: CInt): CInt
    end as endInflate(fn: =InflateFunction): void
  }
  function type "int (*)(struct z_stream_s *)" as =InflateEndFunction {
    symbol as inflateEndFunction(of: DynamicSymbol): =InflateEndFunction
    call as callInflateEnd(fn: *=InflateEndFunction, stream: ZStreamView): CInt
    end as endInflateEnd(fn: =InflateEndFunction): void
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
  variadic function "fcntl" as socketFlags(descriptor: CInt, command: CInt): CInt
  variadic function "fcntl" as setSocketFlags(descriptor: CInt, command: CInt, flags: CInt): CInt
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

  function type "void *(*)(void *)" as WorkerCallback {
    call as callWorkerCallback(fn: WorkerCallback, context: VoidPointer): VoidPointer
  }

  constant "POLLIN" as pollReadable: CInt
  constant "POLLOUT" as pollWritable: CInt
  constant "CLOCK_MONOTONIC" as monotonicClock: CInt
  constant "EINTR" as interrupted: CInt
  constant "EAGAIN" as again: CInt
  constant "EWOULDBLOCK" as wouldBlock: CInt
  constant "EINPROGRESS" as inProgress: CInt
  constant "AF_UNSPEC" as anyFamily: CInt
  constant "AF_INET" as ipv4Family: CInt
  constant "AF_INET6" as ipv6Family: CInt
  constant "SOCK_STREAM" as streamSocket: CInt
  constant "AI_NUMERICSERV" as numericService: CInt
  constant "SOL_SOCKET" as socketLevel: CInt
  constant "SO_ERROR" as socketErrorOption: CInt
  constant "IPPROTO_TCP" as tcpLevel: CInt
  constant "TCP_NODELAY" as noDelayOption: CInt

  variable "errno" as hostErrno: CInt

  function "read" as hostRead(descriptor: CInt, destination: CharView, capacity: HostSize): HostSignedSize
  function "write" as hostWrite(descriptor: CInt, source: ByteView, length: HostSize): HostSignedSize
  function "write" as hostWriteChars(descriptor: CInt, source: CharView, length: HostSize): HostSignedSize
  function "close" as hostClose(descriptor: CInt): CInt
  function "poll" as hostPoll(items: PollView, count: HostDescriptorCount, milliseconds: CInt): CInt
  function "clock_gettime" as hostClock(clock: CInt, output: TimespecView): CInt
  function "strlen" as hostLength(text: CharView): HostSize
  function "memcmp" as hostCompareBytes(left: CharView, right: CharView, length: HostSize): CInt
  function "strncasecmp" as hostCompareCase(left: CharView, right: CharView, length: HostSize): CInt
  function "strcasecmp" as hostEqualCase(left: CharView, right: CharView): CInt
  function "memcpy" as hostCopyChars(destination: CharView, source: CharView, length: HostSize): CharView
  function "memmove" as hostMoveChars(destination: CharView, source: CharView, length: HostSize): CharView
  variadic function "snprintf" as hostFormat(
    destination: CharView,
    capacity: HostSize,
    format: CharView,
    value: HostLongLong,
  ): CInt
  macro function "htonl" as hostNetworkWord(value: HostU32): HostU32
  function "getaddrinfo" as hostResolve(
    node: CharView,
    service: CharView,
    hints: AddressInfoView,
    output: AddressInfoSlot,
  ): CInt
  function "freeaddrinfo" as hostFreeAddresses(list: AddressInfoView): void
  function "socket" as hostSocket(family: CInt, kind: CInt, protocol: CInt): CInt
  function "connect" as hostConnect(
    descriptor: CInt,
    address: SocketAddressPointer,
    length: HostSocketLength,
  ): CInt
  function "getsockopt" as hostGetOption(
    descriptor: CInt,
    level: CInt,
    option: CInt,
    value: IntView,
    length: SocketLengthView,
  ): CInt
  function "setsockopt" as hostSetOption(
    descriptor: CInt,
    level: CInt,
    option: CInt,
    value: IntView,
    length: HostSocketLength,
  ): CInt
  function "inet_pton" as hostParseAddress(family: CInt, text: CharView, output: CharView): CInt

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

  thread callback WorkerCallback as transferWorkerCallback implements transferWorker
}

// Worker protocol constants. These numbers are transmitted in the fixed error
// event and decoded by `failureMessage`; C defines no policy.

function requestBuffer(): TaskBuffer { return TaskBuffer(value: 0) }
function scratchBuffer(): TaskBuffer { return TaskBuffer(value: 1) }
function omitDefaultPort(): DefaultPort { return DefaultPort(value: 0) }
function writeDefaultPort(): DefaultPort { return DefaultPort(value: 1) }
function originTls(): TlsLayer { return TlsLayer(value: 0) }
function proxyTlsLayer(): TlsLayer { return TlsLayer(value: 1) }
function tunnelFields(): HeaderMode { return HeaderMode(value: 0) }
function collectFields(): HeaderMode { return HeaderMode(value: 1) }
function forwardFields(): HeaderForwarding { return HeaderForwarding(value: 0) }
function withholdFields(): HeaderForwarding { return HeaderForwarding(value: 1) }

function cancelledError(): CInt { return CInt(value: 1) }
function timeoutError(): CInt { return CInt(value: 2) }
function pipeError(): CInt { return CInt(value: 3) }
function requestEofError(): CInt { return CInt(value: 4) }
function requestBoundError(): CInt { return CInt(value: 5) }
function responseBoundError(): CInt { return CInt(value: 6) }
function headerBoundError(): CInt { return CInt(value: 7) }
function invalidHeadError(): CInt { return CInt(value: 8) }
function invalidBodyError(): CInt { return CInt(value: 9) }
function closedEarlyError(): CInt { return CInt(value: 10) }
function arithmeticError(): CInt { return CInt(value: 11) }
function resolveError(): CInt { return CInt(value: 12) }
function connectError(): CInt { return CInt(value: 13) }
function tlsSetupError(): CInt { return CInt(value: 14) }
function tlsHandshakeError(): CInt { return CInt(value: 15) }
function tlsVerifyError(): CInt { return CInt(value: 16) }
function tlsIoError(): CInt { return CInt(value: 17) }
function socketIoError(): CInt { return CInt(value: 18) }
function invalidRedirectError(): CInt { return CInt(value: 19) }
function tooManyRedirectsError(): CInt { return CInt(value: 20) }
function proxyRejectedError(): CInt { return CInt(value: 21) }
function decompressError(): CInt { return CInt(value: 22) }
function unsupportedEncodingError(): CInt { return CInt(value: 23) }
function invalidUrlError(): CInt { return CInt(value: 24) }
function requestHeadError(): CInt { return CInt(value: 25) }

// Fixed worker buffer sizes shared by the managed allocator and the worker.
function urlLimit(): Int { return 8192 }
function hostBytes(): Int { return 256 }
function targetBytes(): Int { return 8194 }
function scratchBytes(): Int { return 8193 }
function ioBytes(): Int { return 65536 }
function uploadChunkBytes(): Int { return 16384 }
function inflateBytes(): Int { return 16384 }
function numberBytes(): Int { return 32 }
function addressBytesCapacity(): Int { return 32 }

// OpenSSL 3 ABI numbers (stable public values from ssl.h / err.h).
function sslErrorSsl(): Int { return 1 }
function sslErrorWantRead(): Int { return 2 }
function sslErrorWantWrite(): Int { return 3 }
function sslErrorSyscall(): Int { return 5 }
function sslErrorZeroReturn(): Int { return 6 }
// ERR_PACK(ERR_LIB_SSL = 20, 0, SSL_R_UNEXPECTED_EOF_WHILE_READING = 294).
function unexpectedEofError(): Int { return 167772454 }
// zlib-side detail codes that are not zlib return values.
function truncatedCompressionDetail(): Int { return 1000 }
function trailingCompressionDetail(): Int { return 1001 }

function fail(task: TaskView, code: CInt, detail: Int): CInt {
  if (errorCode(of: task).value == 0) {
    setErrorCode(of: task, to: code)
    setErrorDetail(of: task, to: HostI64(value: detail))
  }
  return CInt(value: 0)
}

function record(task: TaskView, code: CInt, detail: Int): void {
  if (fail(task: task, code: code, detail: detail).value == 0) {
    return void
  }
  return void
}

function failed(task: TaskView): Int {
  return errorCode(of: task).value != 0 ? 1 : 0
}

function arithmeticResult(task: TaskView, overflow: CInt): Int {
  if (overflow.value != 0) {
    record(task: task, code: arithmeticError(), detail: 0)
    return 0
  }
  return readI64(of: arithmetic(of: task)).value
}

function plus(task: TaskView, left: Int, right: Int): Int {
  return arithmeticResult(task: task, overflow: hostAdd(
    left: HostI64(value: left),
    right: HostI64(value: right),
    output: arithmetic(of: task),
  ))
}

function minus(task: TaskView, left: Int, right: Int): Int {
  return arithmeticResult(task: task, overflow: hostSubtract(
    left: HostI64(value: left),
    right: HostI64(value: right),
    output: arithmetic(of: task),
  ))
}

function times(task: TaskView, left: Int, right: Int): Int {
  return arithmeticResult(task: task, overflow: hostMultiply(
    left: HostI64(value: left),
    right: HostI64(value: right),
    output: arithmetic(of: task),
  ))
}

function smaller(left: Int, right: Int): Int {
  if (left < right) {
    return left
  }
  return right
}

function nowNanoseconds(task: TaskView): Int {
  let status = hostClock(clock: monotonicClock, output: clockOutput(of: task))
  if (status.value != 0) {
    record(task: task, code: timeoutError(), detail: 0)
    return 0
  }
  let seconds = clockSeconds(of: clockOutput(of: task)).value
  let nanoseconds = clockNanoseconds(of: clockOutput(of: task)).value
  if (nanoseconds < 0 || nanoseconds >= 1000000000) {
    record(task: task, code: arithmeticError(), detail: 0)
    return 0
  }
  return plus(
    task: task,
    left: times(task: task, left: seconds, right: 1000000000),
    right: nanoseconds,
  )
}

function transferExpired(task: TaskView): CInt {
  let now = nowNanoseconds(task: task)
  if (failed(task: task) == 1) {
    return CInt(value: 1)
  }
  if (now >= deadlineNanoseconds(of: task).value) {
    record(task: task, code: timeoutError(), detail: 0)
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

/// While the failure event is being written, the transfer deadline (which
/// may be the very error being reported) is replaced by a short grace slice.
function waitExpired(task: TaskView): Int {
  if (failureGrace(of: task).value == 0) {
    return transferExpired(task: task).value
  }
  let now = nowNanoseconds(task: task)
  if (now == 0 || now >= graceDeadline(of: task).value) {
    record(task: task, code: timeoutError(), detail: 0)
    return 1
  }
  return 0
}

// Returns 1 only when the requested descriptor has an event. Every other
// outcome records an explicit task error (including cancellation). The 100 ms
// slice bounds how late the overall transfer deadline can be observed.
function waitForDescriptor(task: TaskView, descriptor: CInt, events: HostShort): CInt {
  if (waitExpired(task: task) == 1) {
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
    return fail(task: task, code: pipeError(), detail: code)
  }
  if (status.value == 0) {
    return waitForDescriptor(task: task, descriptor: descriptor, events: events)
  }
  if (pollReturned(of: second).value != 0) {
    return fail(task: task, code: cancelledError(), detail: 0)
  }
  if (pollReturned(of: first).value == 0) {
    return fail(task: task, code: pipeError(), detail: 0)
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
    record(task: task, code: cancelledError(), detail: 0)
    return CInt(value: 1)
  }
  if (status.value < 0 && hostErrno.value != interrupted.value) {
    record(task: task, code: pipeError(), detail: hostErrno.value)
    return CInt(value: 1)
  }
  return CInt(value: 0)
}

// Polled between nonblocking I/O steps so a continuously streaming peer still
// observes cancellation and the overall deadline promptly.
function stopRequested(task: TaskView): Int {
  return failed(task: task) == 1 || cancelledNow(task: task).value != 0
    || transferExpired(task: task).value != 0 ? 1 : 0
}

function writeBytes(task: TaskView, source: ByteView, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  if (length < 0) {
    return fail(task: task, code: arithmeticError(), detail: 0)
  }
  let chunk = smaller(left: length, right: 512)
  let written = hostWrite(
    descriptor: eventDescriptor(of: task),
    source: source,
    length: HostSize(value: chunk),
  )
  let code = hostErrno.value
  if (written.value > 0 && written.value <= chunk) {
    // Part of a frame is now on the pipe; only frame completion clears this.
    setFrameOpen(of: task, to: CInt(value: 1))
    // written <= chunk <= length, so this cannot overflow. Event writes must
    // not consult `failed`: they also carry the failure event itself.
    let remaining = minus(task: task, left: length, right: written.value)
    return writeBytes(
      task: task,
      source: byteOffset(of: source, by: HostSize(value: written.value)),
      length: remaining,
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
  return fail(task: task, code: pipeError(), detail: code)
}

function writeChars(task: TaskView, source: CharView, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  if (length < 0) {
    return fail(task: task, code: arithmeticError(), detail: 0)
  }
  let chunk = smaller(left: length, right: 65536)
  let written = hostWriteChars(
    descriptor: eventDescriptor(of: task),
    source: source,
    length: HostSize(value: chunk),
  )
  let code = hostErrno.value
  if (written.value > 0 && written.value <= chunk) {
    // Part of a frame is now on the pipe; only frame completion clears this.
    setFrameOpen(of: task, to: CInt(value: 1))
    // written <= chunk <= length, so this cannot overflow. Event writes must
    // not consult `failed`: they also carry the failure event itself.
    let remaining = minus(task: task, left: length, right: written.value)
    return writeChars(
      task: task,
      source: charOffset(of: source, by: HostSize(value: written.value)),
      length: remaining,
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
  return fail(task: task, code: pipeError(), detail: code)
}

function writeEventWord(task: TaskView, value: Int): CInt {
  if (value < 0 || value > 4294967295) {
    return fail(task: task, code: arithmeticError(), detail: 0)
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
    return fail(task: task, code: invalidHeadError(), detail: 0)
  }
  let total = plus(task: task, left: headerBytes, right: 4)
  if (failed(task: task) == 1
    || beginEvent(task: task, kind: HostByte(value: 1), length: total).value == 0
    || writeEventWord(task: task, value: status).value == 0
    || writeChars(task: task, source: responseHeaders(of: task), length: headerBytes).value == 0) {
    return CInt(value: 0)
  }
  setFrameOpen(of: task, to: CInt(value: 0))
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
  setFrameOpen(of: task, to: CInt(value: 0))
  return CInt(value: 1)
}

function sendFailure(task: TaskView): CInt {
  let rawDetail = errorDetail(of: task).value
  // Negative host codes (getaddrinfo, zlib) travel as their 32-bit two's
  // complement and are decoded with readI32Be on the managed side.
  let wireDetail = if (rawDetail < 0 && rawDetail >= -2147483648) {
    produce plus(task: task, left: rawDetail, right: 4294967296)
  } else if (rawDetail >= 0 && rawDetail <= 4294967295) {
    produce rawDetail
  } else {
    produce 0
  }
  if (beginEvent(task: task, kind: HostByte(value: 4), length: 8).value == 0
    || writeEventWord(task: task, value: errorCode(of: task).value).value == 0
    || writeEventWord(task: task, value: wireDetail).value == 0) {
    return CInt(value: 0)
  }
  setFrameOpen(of: task, to: CInt(value: 0))
  return CInt(value: 1)
}

function readRequestBody(task: TaskView, destination: CharView, capacity: Int): Int {
  if (stopRequested(task: task) == 1) {
    return -1
  }
  let received = hostRead(
    descriptor: bodyDescriptor(of: task),
    destination: destination,
    capacity: HostSize(value: capacity),
  )
  let code = hostErrno.value
  if (received.value >= 0) {
    return received.value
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
    return -1
  }
  record(task: task, code: pipeError(), detail: code)
  return -1
}

function at(view: CharView, index: Int): CharView {
  return charOffset(of: view, by: HostSize(value: index))
}

function charAt(view: CharView, index: Int): Int {
  return readChar(of: at(view: view, index: index)).value
}

function putChar(view: CharView, index: Int, code: Int): void {
  writeChar(of: at(view: view, index: index), to: HostChar(value: code))
  return void
}

function textLength(text: CharView): Int {
  return hostLength(text: text).value
}

function isDigit(code: Int): Int {
  return code >= 48 && code <= 57 ? 1 : 0
}

function isAlpha(code: Int): Int {
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122) ? 1 : 0
}

function isSpace(code: Int): Int {
  return code == 32 || code == 9 ? 1 : 0
}

function hexValue(task: TaskView, code: Int): Int {
  if (isDigit(code: code) == 1) {
    return minus(task: task, left: code, right: 48)
  }
  if (code >= 97 && code <= 102) {
    return minus(task: task, left: code, right: 87)
  }
  if (code >= 65 && code <= 70) {
    return minus(task: task, left: code, right: 55)
  }
  return -1
}

/// Case-insensitive comparison of `length` bytes against a NUL-terminated
/// literal of exactly that length.
function sameCaseless(text: CharView, length: Int, literal: CharView): Int {
  return length == textLength(text: literal) && hostCompareCase(
    left: text,
    right: literal,
    length: HostSize(value: length),
  ).value == 0 ? 1 : 0
}

function methodIs(task: TaskView, literal: CharView): Int {
  let length = methodLength(of: task).value
  return useGet(of: task).value == 0 && length == textLength(text: literal)
    && hostCompareCase(
      left: method(of: task),
      right: literal,
      length: HostSize(value: length),
    ).value == 0 ? 1 : 0
}

function indexOf(task: TaskView, view: CharView, from: Int, to: Int, code: Int): Int {
  if (from >= to || failed(task: task) == 1) {
    return -1
  }
  if (charAt(view: view, index: from) == code) {
    return from
  }
  return indexOf(task: task, view: view, from: plus(task: task, left: from, right: 1), to: to, code: code)
}

function lastIndexOf(task: TaskView, view: CharView, from: Int, to: Int, code: Int): Int {
  if (to <= from || failed(task: task) == 1) {
    return -1
  }
  let last = minus(task: task, left: to, right: 1)
  if (charAt(view: view, index: last) == code) {
    return last
  }
  return lastIndexOf(task: task, view: view, from: from, to: last, code: code)
}

function skipSpaces(task: TaskView, view: CharView, from: Int, to: Int): Int {
  if (from >= to || isSpace(code: charAt(view: view, index: from)) == 0 || failed(task: task) == 1) {
    return from
  }
  return skipSpaces(task: task, view: view, from: plus(task: task, left: from, right: 1), to: to)
}

function trimSpaces(task: TaskView, view: CharView, from: Int, to: Int): Int {
  if (to <= from || failed(task: task) == 1) {
    return to
  }
  let last = minus(task: task, left: to, right: 1)
  if (isSpace(code: charAt(view: view, index: last)) == 0) {
    return to
  }
  return trimSpaces(task: task, view: view, from: from, to: last)
}

/// Parses ASCII decimal digits in [index, end). Returns -1 for a non-digit or
/// a value above `limit`. The caller guarantees at least one digit.
function parseDecimal(task: TaskView, view: CharView, index: Int, end: Int, value: Int, limit: Int): Int {
  if (index >= end) {
    return value
  }
  let code = charAt(view: view, index: index)
  if (isDigit(code: code) == 0) {
    return -1
  }
  let next = plus(
    task: task,
    left: times(task: task, left: value, right: 10),
    right: minus(task: task, left: code, right: 48),
  )
  if (failed(task: task) == 1 || next > limit) {
    return -1
  }
  return parseDecimal(
    task: task,
    view: view,
    index: plus(task: task, left: index, right: 1),
    end: end,
    value: next,
    limit: limit,
  )
}

function parseHex(task: TaskView, view: CharView, index: Int, end: Int, value: Int): Int {
  if (index >= end) {
    return value
  }
  let digit = hexValue(task: task, code: charAt(view: view, index: index))
  if (digit < 0 || failed(task: task) == 1) {
    return -1
  }
  return parseHex(
    task: task,
    view: view,
    index: plus(task: task, left: index, right: 1),
    end: end,
    value: plus(task: task, left: times(task: task, left: value, right: 16), right: digit),
  )
}

function hexEnd(task: TaskView, view: CharView, index: Int, end: Int): Int {
  if (index >= end || hexValue(task: task, code: charAt(view: view, index: index)) < 0) {
    return index
  }
  return hexEnd(task: task, view: view, index: plus(task: task, left: index, right: 1), end: end)
}

/// Copies `length` bytes to destination[used..] and NUL-terminates. Returns
/// the new length, or -1 after recording `overflowCode` when it would not fit.
function copyInto(
  task: TaskView,
  destination: CharView,
  used: Int,
  capacity: Int,
  source: CharView,
  length: Int,
  overflowCode: CInt,
  overflowDetail: Int,
): Int {
  if (used < 0 || length < 0) {
    record(task: task, code: arithmeticError(), detail: 0)
    return -1
  }
  let next = plus(task: task, left: used, right: length)
  if (failed(task: task) == 1) {
    return -1
  }
  if (next >= capacity) {
    record(task: task, code: overflowCode, detail: overflowDetail)
    return -1
  }
  if (length > 0) {
    let target = at(view: destination, index: used)
    let copied = hostCopyChars(
      destination: target,
      source: source,
      length: HostSize(value: length),
    )
    if (copied != target) {
      record(task: task, code: pipeError(), detail: 0)
      return -1
    }
  }
  putChar(view: destination, index: next, code: 0)
  return next
}

// The request head and redirect scratch URL share one bounded append
// discipline; `buffer` selects which owner buffer is written.
function append(task: TaskView, buffer: TaskBuffer, source: CharView, length: Int): CInt {
  if (buffer.value == scratchBuffer().value) {
    let next = copyInto(
      task: task,
      destination: scratch(of: task),
      used: scratchLength(of: task).value,
      capacity: scratchBytes(),
      source: source,
      length: length,
      overflowCode: invalidRedirectError(),
      overflowDetail: 4,
    )
    if (next < 0) {
      return CInt(value: 0)
    }
    setScratchLength(of: task, to: HostSize(value: next))
    return CInt(value: 1)
  }
  let next = copyInto(
    task: task,
    destination: request(of: task),
    used: requestLength(of: task).value,
    capacity: requestCapacity(of: task).value,
    source: source,
    length: length,
    overflowCode: requestHeadError(),
    overflowDetail: 0,
  )
  if (next < 0) {
    return CInt(value: 0)
  }
  setRequestLength(of: task, to: HostSize(value: next))
  return CInt(value: 1)
}

function appendText(task: TaskView, buffer: TaskBuffer, text: CharView): CInt {
  return append(task: task, buffer: buffer, source: text, length: textLength(text: text))
}

function appendCode(task: TaskView, buffer: TaskBuffer, code: Int): CInt {
  let digits = numberText(of: task)
  putChar(view: digits, index: 0, code: code)
  return append(task: task, buffer: buffer, source: digits, length: 1)
}

function appendNumber(task: TaskView, buffer: TaskBuffer, value: Int): CInt {
  let written = hostFormat(
    destination: numberText(of: task),
    capacity: HostSize(value: numberBytes()),
    format: litDecimalFormat(of: task),
    value: HostLongLong(value: value),
  )
  if (written.value < 1 || written.value >= numberBytes()) {
    return fail(task: task, code: arithmeticError(), detail: 0)
  }
  return append(
    task: task,
    buffer: buffer,
    source: numberText(of: task),
    length: written.value,
  )
}

function appendAuthority(
  task: TaskView,
  buffer: TaskBuffer,
  host: CharView,
  ipv6: Int,
  port: Int,
  defaultPort: DefaultPort,
): CInt {
  if ((ipv6 != 0 && appendCode(task: task, buffer: buffer, code: 91).value == 0)
    || appendText(task: task, buffer: buffer, text: host).value == 0
    || (ipv6 != 0 && appendCode(task: task, buffer: buffer, code: 93).value == 0)) {
    return CInt(value: 0)
  }
  if (defaultPort.value == omitDefaultPort().value && port == 443) {
    return CInt(value: 1)
  }
  if (appendCode(task: task, buffer: buffer, code: 58).value == 0) {
    return CInt(value: 0)
  }
  return appendNumber(task: task, buffer: buffer, value: port)
}

function authorityEnd(task: TaskView, source: CharView, index: Int, length: Int): Int {
  if (index >= length || failed(task: task) == 1) {
    return length
  }
  let code = charAt(view: source, index: index)
  if (code == 47 || code == 63 || code == 35) {
    return index
  }
  return authorityEnd(task: task, source: source, index: plus(task: task, left: index, right: 1), length: length)
}

function validHostChars(task: TaskView, source: CharView, index: Int, end: Int, ipv6: Int): Int {
  if (index >= end || failed(task: task) == 1) {
    return failed(task: task) == 0 ? 1 : 0
  }
  let code = charAt(view: source, index: index)
  let valid = isAlpha(code: code) == 1 || isDigit(code: code) == 1 || code == 45 || code == 46
    || (ipv6 == 0 && code == 95) || (ipv6 != 0 && code == 58)
  if (!valid) {
    return 0
  }
  return validHostChars(
    task: task,
    source: source,
    index: plus(task: task, left: index, right: 1),
    end: end,
    ipv6: ipv6,
  )
}

/// Request targets must already be percent-encoded visible ASCII.
function validTargetChars(task: TaskView, source: CharView, index: Int, end: Int): Int {
  if (index >= end || failed(task: task) == 1) {
    return failed(task: task) == 0 ? 1 : 0
  }
  let code = charAt(view: source, index: index)
  if (code <= 32 || code >= 127) {
    return 0
  }
  return validTargetChars(task: task, source: source, index: plus(task: task, left: index, right: 1), end: end)
}

function portNumber(task: TaskView, source: CharView, portStart: Int, end: Int, defaultPort: Int): Int {
  if (portStart >= end) {
    return defaultPort
  }
  let digits = plus(task: task, left: portStart, right: 1)
  if (digits >= end) {
    return defaultPort
  }
  if (minus(task: task, left: end, right: digits) > 5) {
    return -1
  }
  let port = parseDecimal(task: task, view: source, index: digits, end: end, value: 0, limit: 65535)
  if (port < 1) {
    return -1
  }
  return port
}

/// Parses source[0..length) with a scheme prefix (including "://") of
/// `schemeLength` bytes into the parse_* fields. Userinfo is rejected.
function parseUrl(
  task: TaskView,
  source: CharView,
  length: Int,
  schemeLength: Int,
  defaultPort: Int,
  detail: Int,
): CInt {
  if (length > urlLimit() || length <= schemeLength) {
    return fail(task: task, code: invalidUrlError(), detail: detail)
  }
  let end = authorityEnd(task: task, source: source, index: schemeLength, length: length)
  if (end == schemeLength || indexOf(task: task, view: source, from: schemeLength, to: end, code: 64) >= 0) {
    return fail(task: task, code: invalidUrlError(), detail: detail)
  }
  if (charAt(view: source, index: schemeLength) == 91) {
    let hostStart = plus(task: task, left: schemeLength, right: 1)
    let close = indexOf(task: task, view: source, from: hostStart, to: end, code: 93)
    if (close < 0) {
      return fail(task: task, code: invalidUrlError(), detail: detail)
    }
    let after = plus(task: task, left: close, right: 1)
    if (after < end && charAt(view: source, index: after) != 58) {
      return fail(task: task, code: invalidUrlError(), detail: detail)
    }
    return finishAuthority(
      task: task, source: source, length: length, hostStart: hostStart, hostEnd: close,
      portStart: after, end: end, ipv6: 1, defaultPort: defaultPort, detail: detail,
    )
  }
  let colon = indexOf(task: task, view: source, from: schemeLength, to: end, code: 58)
  let hostEnd = if (colon < 0) { produce end } else { produce colon }
  return finishAuthority(
    task: task, source: source, length: length, hostStart: schemeLength, hostEnd: hostEnd,
    portStart: hostEnd, end: end, ipv6: 0, defaultPort: defaultPort, detail: detail,
  )
}

function finishAuthority(
  task: TaskView,
  source: CharView,
  length: Int,
  hostStart: Int,
  hostEnd: Int,
  portStart: Int,
  end: Int,
  ipv6: Int,
  defaultPort: Int,
  detail: Int,
): CInt {
  let hostLength = minus(task: task, left: hostEnd, right: hostStart)
  if (hostLength < 1 || hostLength >= hostBytes()
    || validHostChars(task: task, source: source, index: hostStart, end: hostEnd, ipv6: ipv6) == 0) {
    return fail(task: task, code: invalidUrlError(), detail: detail)
  }
  let port = portNumber(task: task, source: source, portStart: portStart, end: end, defaultPort: defaultPort)
  let fragment = indexOf(task: task, view: source, from: end, to: length, code: 35)
  let targetEnd = if (fragment < 0) { produce length } else { produce fragment }
  if (port < 1 || validTargetChars(task: task, source: source, index: end, end: targetEnd) == 0) {
    return fail(task: task, code: invalidUrlError(), detail: detail)
  }
  setParseHostStart(of: task, to: HostSize(value: hostStart))
  setParseHostLength(of: task, to: HostSize(value: hostLength))
  setParseIpv6(of: task, to: CInt(value: ipv6))
  setParsePort(of: task, to: CInt(value: port))
  setParseTargetStart(of: task, to: HostSize(value: end))
  setParseTargetEnd(of: task, to: HostSize(value: targetEnd))
  return CInt(value: 1)
}

function copyParsedHost(task: TaskView, source: CharView, destination: CharView, detail: Int): CInt {
  let copied = copyInto(
    task: task,
    destination: destination,
    used: 0,
    capacity: hostBytes(),
    source: at(view: source, index: parseHostStart(of: task).value),
    length: parseHostLength(of: task).value,
    overflowCode: invalidUrlError(),
    overflowDetail: detail,
  )
  if (copied < 0) {
    return CInt(value: 0)
  }
  if (parseIpv6(of: task).value != 0 && hostParseAddress(
    family: ipv6Family,
    text: destination,
    output: addressBytes(of: task),
  ).value != 1) {
    return fail(task: task, code: invalidUrlError(), detail: detail)
  }
  return CInt(value: 1)
}

function commitOrigin(task: TaskView, source: CharView, detail: Int): CInt {
  if (copyParsedHost(task: task, source: source, destination: originHost(of: task), detail: detail).value == 0) {
    return CInt(value: 0)
  }
  setOriginIpv6(of: task, to: parseIpv6(of: task))
  setOriginPort(of: task, to: parsePort(of: task))
  let start = parseTargetStart(of: task).value
  let end = parseTargetEnd(of: task).value
  let query = indexOf(task: task, view: source, from: start, to: end, code: 63)
  let pathEnd = if (query < 0) { produce end } else { produce query }
  // An empty path is sent as origin-form "/"; otherwise dot segments are
  // removed (RFC 3986 section 5.2.4). The query is copied unchanged.
  let used = removeDotSegments(
    task: task, source: source, index: start, end: pathEnd, used: 0, detail: detail,
  )
  if (used < 0) {
    return CInt(value: 0)
  }
  let rooted = if (used == 0) {
    produce appendTarget(task: task, source: litSlash(of: task), from: 0, to: 1, used: 0, detail: detail)
  } else {
    produce used
  }
  let total = appendTarget(task: task, source: source, from: pathEnd, to: end, used: rooted, detail: detail)
  if (total < 0) {
    return CInt(value: 0)
  }
  setTargetLength(of: task, to: HostSize(value: total))
  return CInt(value: 1)
}

function appendTarget(task: TaskView, source: CharView, from: Int, to: Int, used: Int, detail: Int): Int {
  if (used < 0) {
    return -1
  }
  return copyInto(
    task: task,
    destination: target(of: task),
    used: used,
    capacity: targetBytes(),
    source: at(view: source, index: from),
    length: minus(task: task, left: to, right: from),
    overflowCode: invalidUrlError(),
    overflowDetail: detail,
  )
}

/// Drops the last segment and its preceding "/" from the target being built.
function popSegment(task: TaskView, used: Int): Int {
  let slash = lastIndexOf(task: task, view: target(of: task), from: 0, to: used, code: 47)
  if (slash < 0) {
    return 0
  }
  return slash
}

function charIs(view: CharView, index: Int, end: Int, code: Int): Int {
  return index < end && charAt(view: view, index: index) == code ? 1 : 0
}

/// RFC 3986 section 5.2.4 remove_dot_segments over source[index, end),
/// appending the result to `target`. Percent-encoded octets are untouched.
function removeDotSegments(task: TaskView, source: CharView, index: Int, end: Int, used: Int, detail: Int): Int {
  if (used < 0 || failed(task: task) == 1) {
    return -1
  }
  if (index >= end) {
    return used
  }
  let one = plus(task: task, left: index, right: 1)
  let two = plus(task: task, left: index, right: 2)
  let three = plus(task: task, left: index, right: 3)
  let slash0 = charIs(view: source, index: index, end: end, code: 47) == 1
  let dot0 = charIs(view: source, index: index, end: end, code: 46) == 1
  let dot1 = charIs(view: source, index: one, end: end, code: 46) == 1
  let slash1 = charIs(view: source, index: one, end: end, code: 47) == 1
  let dot2 = charIs(view: source, index: two, end: end, code: 46) == 1
  let slash2 = charIs(view: source, index: two, end: end, code: 47) == 1
  let slash3 = charIs(view: source, index: three, end: end, code: 47) == 1
  // A: "../" or "./"
  if (dot0 && dot1 && slash2) {
    return removeDotSegments(task: task, source: source, index: three, end: end, used: used, detail: detail)
  }
  if (dot0 && slash1) {
    return removeDotSegments(task: task, source: source, index: two, end: end, used: used, detail: detail)
  }
  // B: "/./" or a final "/."
  if (slash0 && dot1 && slash2) {
    return removeDotSegments(task: task, source: source, index: two, end: end, used: used, detail: detail)
  }
  if (slash0 && dot1 && two == end) {
    return appendTarget(task: task, source: source, from: index, to: one, used: used, detail: detail)
  }
  // C: "/../" or a final "/.." (also removes the previous output segment)
  if (slash0 && dot1 && dot2 && slash3) {
    return removeDotSegments(
      task: task, source: source, index: three, end: end,
      used: popSegment(task: task, used: used), detail: detail,
    )
  }
  if (slash0 && dot1 && dot2 && three == end) {
    return appendTarget(
      task: task, source: source, from: index, to: one,
      used: popSegment(task: task, used: used), detail: detail,
    )
  }
  // D: a lone "." or ".."
  if ((dot0 && one == end) || (dot0 && dot1 && two == end)) {
    return used
  }
  // E: move the first segment (with its leading "/") to the output.
  let segmentStart = if (slash0) { produce one } else { produce index }
  let slash = indexOf(task: task, view: source, from: segmentStart, to: end, code: 47)
  let segmentEnd = if (slash < 0) { produce end } else { produce slash }
  return removeDotSegments(
    task: task, source: source, index: segmentEnd, end: end,
    used: appendTarget(task: task, source: source, from: index, to: segmentEnd, used: used, detail: detail),
    detail: detail,
  )
}

function parseInitialTargets(task: TaskView): CInt {
  if (parseUrl(
    task: task, source: url(of: task), length: urlLength(of: task).value,
    schemeLength: 8, defaultPort: 443, detail: 1,
  ).value == 0 || commitOrigin(task: task, source: url(of: task), detail: 1).value == 0) {
    return CInt(value: 0)
  }
  let proxyLength = proxyUrlLength(of: task).value
  if (proxyLength == 0) {
    return CInt(value: 1)
  }
  let proxy = proxyUrl(of: task)
  let secure = proxyLength > 8 && hostCompareCase(
    left: proxy,
    right: litHttpsScheme(of: task),
    length: HostSize(value: 8),
  ).value == 0
  setProxyTls(of: task, to: CInt(value: if (secure) { produce 1 } else { produce 0 }))
  // An http:// proxy without a port uses the conventional default 1080.
  let parsed = if (secure) {
    produce parseUrl(task: task, source: proxy, length: proxyLength, schemeLength: 8, defaultPort: 443, detail: 2)
  } else {
    produce parseUrl(task: task, source: proxy, length: proxyLength, schemeLength: 7, defaultPort: 1080, detail: 2)
  }
  if (parsed.value == 0
    || copyParsedHost(task: task, source: proxy, destination: proxyHost(of: task), detail: 2).value == 0) {
    return CInt(value: 0)
  }
  setProxyIpv6(of: task, to: parseIpv6(of: task))
  setProxyPort(of: task, to: parsePort(of: task))
  return CInt(value: 1)
}

function socketError(task: TaskView, descriptor: CInt): Int {
  writeInt(of: optionValue(of: task), to: CInt(value: 0))
  writeSocketLength(of: optionLength(of: task), to: HostSocketLength(value: 4))
  let status = hostGetOption(
    descriptor: descriptor,
    level: socketLevel,
    option: socketErrorOption,
    value: optionValue(of: task),
    length: optionLength(of: task),
  )
  if (status.value != 0) {
    return hostErrno.value
  }
  return readInt(of: optionValue(of: task)).value
}

/// A freshly created socket has neither FD_CLOEXEC nor O_NONBLOCK, so the
/// flag words are extended by addition without a bitwise OR.
function configureSocket(task: TaskView, descriptor: CInt): Int {
  if (setSocketFlags(descriptor: descriptor, command: setDescriptorFlags, flags: closeOnExecFlag).value < 0) {
    return hostErrno.value
  }
  let status = socketFlags(descriptor: descriptor, command: getStatusFlags)
  if (status.value < 0) {
    return hostErrno.value
  }
  let nonblocking = plus(task: task, left: status.value, right: nonblockingFlag.value)
  if (failed(task: task) == 1
    || setSocketFlags(descriptor: descriptor, command: setStatusFlags, flags: CInt(value: nonblocking)).value < 0) {
    return hostErrno.value
  }
  return 0
}

function adoptSocket(task: TaskView, descriptor: CInt): CInt {
  setSocketDescriptor(of: task, to: descriptor)
  writeInt(of: optionValue(of: task), to: CInt(value: 1))
  if (hostSetOption(
    descriptor: descriptor,
    level: tcpLevel,
    option: noDelayOption,
    value: optionValue(of: task),
    length: HostSocketLength(value: 4),
  ).value != 0) {
    return fail(task: task, code: connectError(), detail: hostErrno.value)
  }
  return CInt(value: 1)
}

function discardSocket(descriptor: CInt): void {
  // A connect attempt that never carried data has no close result to report.
  if (hostClose(descriptor: descriptor).value != 0) {
    return void
  }
  return void
}

function connectAddresses(task: TaskView, entry: AddressInfoView, lastError: Int): CInt {
  if (entry == nullAddressInfo) {
    return fail(task: task, code: connectError(), detail: lastError)
  }
  if (stopRequested(task: task) == 1) {
    return CInt(value: 0)
  }
  let descriptor = hostSocket(
    family: addressFamily(of: entry),
    kind: addressSocketType(of: entry),
    protocol: addressProtocol(of: entry),
  )
  let socketCode = hostErrno.value
  if (descriptor.value < 0) {
    return connectAddresses(task: task, entry: nextAddress(of: entry), lastError: socketCode)
  }
  let configured = configureSocket(task: task, descriptor: descriptor)
  if (configured != 0) {
    discardSocket(descriptor: descriptor)
    return connectAddresses(task: task, entry: nextAddress(of: entry), lastError: configured)
  }
  let started = hostConnect(
    descriptor: descriptor,
    address: socketAddress(of: entry),
    length: socketAddressLength(of: entry),
  )
  let connectCode = hostErrno.value
  if (started.value == 0) {
    return adoptSocket(task: task, descriptor: descriptor)
  }
  if (connectCode != inProgress.value) {
    discardSocket(descriptor: descriptor)
    return connectAddresses(task: task, entry: nextAddress(of: entry), lastError: connectCode)
  }
  if (waitForDescriptor(
    task: task,
    descriptor: descriptor,
    events: HostShort(value: pollWritable.value),
  ).value == 0) {
    discardSocket(descriptor: descriptor)
    return CInt(value: 0)
  }
  let result = socketError(task: task, descriptor: descriptor)
  if (result == 0) {
    return adoptSocket(task: task, descriptor: descriptor)
  }
  discardSocket(descriptor: descriptor)
  return connectAddresses(task: task, entry: nextAddress(of: entry), lastError: result)
}

// getaddrinfo is the one blocking step: it is not interruptible by the cancel
// pipe, so cancellation during DNS waits for the system resolver's own bound.
function connectTcp(task: TaskView, host: CharView, port: Int): CInt {
  if (stopRequested(task: task) == 1) {
    return CInt(value: 0)
  }
  let written = hostFormat(
    destination: numberText(of: task),
    capacity: HostSize(value: numberBytes()),
    format: litDecimalFormat(of: task),
    value: HostLongLong(value: port),
  )
  if (written.value < 1 || written.value >= numberBytes()) {
    return fail(task: task, code: arithmeticError(), detail: 0)
  }
  let status = hostResolve(
    node: host,
    service: numberText(of: task),
    hints: hints(of: task),
    output: resolved(of: task),
  )
  if (status.value != 0) {
    return fail(task: task, code: resolveError(), detail: status.value)
  }
  let list = resolvedAddress(of: resolved(of: task))
  let connected = connectAddresses(task: task, entry: list, lastError: 0)
  hostFreeAddresses(list: list)
  return connected
}

function clearTlsErrors(task: TaskView): void {
  let =fn = clearErrorsFunction(of: symErrClear(of: task))
  callClearErrors(fn: *fn)
  endClearErrors(fn: fn)
  return void
}

function lastTlsError(task: TaskView): Int {
  let =fn = unsignedLongFunction(of: symErrPeekLast(of: task))
  let code = callUnsignedLong(fn: *fn)
  endUnsignedLong(fn: fn)
  return code.value
}

function sslError(task: TaskView, ssl: SslPointer, result: CInt): Int {
  let =fn = sslErrorFunction(of: symSslGetError(of: task))
  let code = callSslError(fn: *fn, ssl: ssl, result: result)
  endSslError(fn: fn)
  return code.value
}

function createTlsContext(task: TaskView): CInt {
  let =methodFn = clientMethodFunction(of: symTlsClientMethod(of: task))
  let clientMethod = callClientMethod(fn: *methodFn)
  endClientMethod(fn: methodFn)
  if (clientMethod == nullSslMethod) {
    return fail(task: task, code: tlsSetupError(), detail: 1)
  }
  let =newFn = contextNewFunction(of: symCtxNew(of: task))
  let context = callContextNew(fn: *newFn, method: clientMethod)
  endContextNew(fn: newFn)
  if (context == nullSslContext) {
    return fail(task: task, code: tlsSetupError(), detail: 2)
  }
  setTlsContext(of: task, to: context)
  // SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION):
  // SSL_CTRL_SET_MIN_PROTO_VERSION = 123, TLS1_2_VERSION = 0x0303.
  let =controlFn = contextControlFunction(of: symCtxCtrl(of: task))
  let minimum = callContextControl(
    fn: *controlFn,
    context: context,
    command: CInt(value: 123),
    argument: CLong(value: 771),
    pointer: nullVoid,
  )
  endContextControl(fn: controlFn)
  if (minimum.value != 1) {
    return fail(task: task, code: tlsSetupError(), detail: 3)
  }
  // SSL_VERIFY_PEER = 1 with OpenSSL's default chain verification callback.
  let =verifyFn = contextVerifyFunction(of: symCtxSetVerify(of: task))
  let =defaultVerifier = verifyCallback(of: nullSymbol)
  callContextVerify(fn: *verifyFn, context: context, mode: CInt(value: 1), callback: *defaultVerifier)
  endVerifyCallback(fn: defaultVerifier)
  endContextVerify(fn: verifyFn)
  if (readChar(of: caBundle(of: task)).value != 0) {
    let =loadFn = loadLocationsFunction(of: symCtxLoadLocations(of: task))
    let loaded = callLoadLocations(
      fn: *loadFn,
      context: context,
      file: caBundle(of: task),
      directory: nullConstText,
    )
    endLoadLocations(fn: loadFn)
    if (loaded.value != 1) {
      return fail(task: task, code: tlsSetupError(), detail: 4)
    }
    return CInt(value: 1)
  }
  let =defaultFn = defaultPathsFunction(of: symCtxDefaultPaths(of: task))
  let defaults = callDefaultPaths(fn: *defaultFn, context: context)
  endDefaultPaths(fn: defaultFn)
  if (defaults.value != 1) {
    return fail(task: task, code: tlsSetupError(), detail: 5)
  }
  return CInt(value: 1)
}

function releaseTlsContext(task: TaskView): void {
  let context = tlsContext(of: task)
  if (context != nullSslContext) {
    let =fn = contextFreeFunction(of: symCtxFree(of: task))
    callContextFree(fn: *fn, context: context)
    endContextFree(fn: fn)
    setTlsContext(of: task, to: nullSslContext)
  }
  return void
}

function isIpLiteral(task: TaskView, host: CharView): Int {
  return hostParseAddress(family: ipv4Family, text: host, output: addressBytes(of: task)).value == 1
    || hostParseAddress(family: ipv6Family, text: host, output: addressBytes(of: task)).value == 1 ? 1 : 0
}

/// Creates one client SSL object, records it in its owning task slot before
/// configuring it, and binds SNI plus strict DNS-name or IP-address checks.
function newTls(task: TaskView, host: CharView, layer: TlsLayer): CInt {
  let =newFn = sslNewFunction(of: symSslNew(of: task))
  let ssl = callSslNew(fn: *newFn, context: tlsContext(of: task))
  endSslNew(fn: newFn)
  if (ssl == nullSsl) {
    return fail(task: task, code: tlsSetupError(), detail: 6)
  }
  if (layer.value == proxyTlsLayer().value) {
    setProxyConnection(of: task, to: ssl)
  } else {
    setTlsConnection(of: task, to: ssl)
  }
  if (isIpLiteral(task: task, host: host) == 1) {
    // RFC 6066 forbids SNI for IP literals; verify the iPAddress SAN.
    let =paramFn = getParamFunction(of: symSslGet0Param(of: task))
    let parameters = callGetParam(fn: *paramFn, ssl: ssl)
    endGetParam(fn: paramFn)
    let =ipFn = setIpFunction(of: symParamSet1Ip(of: task))
    let pinned = callSetIp(fn: *ipFn, parameters: parameters, address: host)
    endSetIp(fn: ipFn)
    if (pinned.value != 1) {
      return fail(task: task, code: tlsSetupError(), detail: 9)
    }
    return CInt(value: 1)
  }
  // SSL_set_tlsext_host_name: SSL_CTRL_SET_TLSEXT_HOSTNAME = 55,
  // TLSEXT_NAMETYPE_host_name = 0.
  let =controlFn = sslControlFunction(of: symSslCtrl(of: task))
  let named = callSslControl(
    fn: *controlFn,
    ssl: ssl,
    command: CInt(value: 55),
    argument: CLong(value: 0),
    pointer: host,
  )
  endSslControl(fn: controlFn)
  if (named.value != 1) {
    return fail(task: task, code: tlsSetupError(), detail: 7)
  }
  // X509_CHECK_FLAG_NEVER_CHECK_SUBJECT (0x20): a DNS name must match a
  // subjectAltName dNSName (no legacy subject-CN fallback).
  // X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS (0x04): only a whole leftmost
  // label may be "*" (RFC 9525 section 6.3).
  let =flagsFn = hostFlagsFunction(of: symSslSetHostflags(of: task))
  callHostFlags(fn: *flagsFn, ssl: ssl, flags: HostUInt(value: 36))
  endHostFlags(fn: flagsFn)
  let =hostFn = setHostFunction(of: symSslSet1Host(of: task))
  let pinned = callSetHost(fn: *hostFn, ssl: ssl, host: host)
  endSetHost(fn: hostFn)
  if (pinned.value != 1) {
    return fail(task: task, code: tlsSetupError(), detail: 8)
  }
  return CInt(value: 1)
}

function attachSocket(task: TaskView, ssl: SslPointer): CInt {
  let =fn = sslIntFunction(of: symSslSetFd(of: task))
  let attached = callSslInt(fn: *fn, ssl: ssl, value: socketDescriptor(of: task))
  endSslInt(fn: fn)
  if (attached.value != 1) {
    return fail(task: task, code: tlsSetupError(), detail: 10)
  }
  return CInt(value: 1)
}

/// TLS-in-TLS for an https:// CONNECT proxy: the origin SSL object reads and
/// writes through a BIO_f_ssl filter over the proxy SSL object.
function attachTunnel(task: TaskView, inner: SslPointer, outer: SslPointer): CInt {
  let =methodFn = bioMethodFunction(of: symBioFSsl(of: task))
  let filter = callBioMethod(fn: *methodFn)
  endBioMethod(fn: methodFn)
  let =newFn = bioNewFunction(of: symBioNew(of: task))
  let bio = callBioNew(fn: *newFn, method: filter)
  endBioNew(fn: newFn)
  if (bio == nullBio) {
    return fail(task: task, code: tlsSetupError(), detail: 11)
  }
  // The origin SSL object owns the filter BIO from here on.
  let =setFn = setBioFunction(of: symSslSetBio(of: task))
  callSetBio(fn: *setFn, ssl: inner, read: bio, write: bio)
  endSetBio(fn: setFn)
  // BIO_set_ssl(bio, outer, BIO_NOCLOSE): BIO_C_SET_SSL = 109.
  let =controlFn = bioControlFunction(of: symBioCtrl(of: task))
  let linked = callBioControl(
    fn: *controlFn,
    bio: bio,
    command: CInt(value: 109),
    argument: CLong(value: 0),
    pointer: outer,
  )
  endBioControl(fn: controlFn)
  if (linked.value != 1) {
    return fail(task: task, code: tlsSetupError(), detail: 12)
  }
  return CInt(value: 1)
}

function verifyPeer(task: TaskView, ssl: SslPointer): CInt {
  let =resultFn = verifyResultFunction(of: symSslVerifyResult(of: task))
  let verdict = callVerifyResult(fn: *resultFn, ssl: ssl)
  endVerifyResult(fn: resultFn)
  if (verdict.value != 0) {
    return fail(task: task, code: tlsVerifyError(), detail: verdict.value)
  }
  let =peerFn = peerCertificateFunction(of: symSslPeerCertificate(of: task))
  let certificate = callPeerCertificate(fn: *peerFn, ssl: ssl)
  endPeerCertificate(fn: peerFn)
  if (certificate == nullCertificate) {
    return fail(task: task, code: tlsVerifyError(), detail: 0)
  }
  return CInt(value: 1)
}

function handshake(task: TaskView, ssl: SslPointer): CInt {
  if (stopRequested(task: task) == 1) {
    return CInt(value: 0)
  }
  clearTlsErrors(task: task)
  let =connectFn = sslActionFunction(of: symSslConnect(of: task))
  let result = callSslAction(fn: *connectFn, ssl: ssl)
  endSslAction(fn: connectFn)
  if (result.value == 1) {
    return verifyPeer(task: task, ssl: ssl)
  }
  let code = sslError(task: task, ssl: ssl, result: result)
  if (code == sslErrorWantRead() || code == sslErrorWantWrite()) {
    let events = if (code == sslErrorWantRead()) { produce pollReadable.value } else { produce pollWritable.value }
    if (waitForDescriptor(
      task: task,
      descriptor: socketDescriptor(of: task),
      events: HostShort(value: events),
    ).value == 0) {
      return CInt(value: 0)
    }
    return handshake(task: task, ssl: ssl)
  }
  let =resultFn = verifyResultFunction(of: symSslVerifyResult(of: task))
  let verdict = callVerifyResult(fn: *resultFn, ssl: ssl)
  endVerifyResult(fn: resultFn)
  if (verdict.value != 0) {
    return fail(task: task, code: tlsVerifyError(), detail: verdict.value)
  }
  return fail(task: task, code: tlsHandshakeError(), detail: lastTlsError(task: task))
}

function releaseSsl(task: TaskView, ssl: SslPointer): void {
  if (ssl != nullSsl) {
    let =fn = sslFreeFunction(of: symSslFree(of: task))
    callSslFree(fn: *fn, ssl: ssl)
    endSslFree(fn: fn)
  }
  return void
}

/// Frees the origin SSL object (and any tunnel BIO it owns) before the proxy
/// SSL object it reads through, then closes the socket. Connections are never
/// reused: every request is sent with `Connection: close`.
/// Graceful TLS closure (RFC 8446 section 6.1): send close_notify, then read
/// (and discard) until the peer's close_notify arrives, for at most 100 ms.
/// Closing the socket right after our alert would make the peer's reply hit
/// a closed socket and reset the connection. Only used after a successful
/// exchange on a connection whose TLS state never failed.
function shutdownTls(task: TaskView, ssl: SslPointer): void {
  if (ssl == nullSsl) {
    return void
  }
  clearTlsErrors(task: task)
  let =fn = sslActionFunction(of: symSslShutdown(of: task))
  let result = callSslAction(fn: *fn, ssl: ssl)
  endSslAction(fn: fn)
  clearTlsErrors(task: task)
  // 1: both alerts already exchanged; < 0: ours could not be sent.
  if (result.value != 0) {
    return void
  }
  let now = nowNanoseconds(task: task)
  setShutdownDeadline(of: task, to: HostI64(value: plus(task: task, left: now, right: 100000000)))
  awaitCloseNotify(task: task, ssl: ssl)
  return void
}

function awaitCloseNotify(task: TaskView, ssl: SslPointer): void {
  let now = nowNanoseconds(task: task)
  if (now == 0 || now >= shutdownDeadline(of: task).value) {
    return void
  }
  clearTlsErrors(task: task)
  let =readFn = sslReadFunction(of: symSslRead(of: task))
  let received = callSslRead(fn: *readFn, ssl: ssl, destination: io(of: task), capacity: CInt(value: ioBytes()))
  endSslRead(fn: readFn)
  if (received.value > 0) {
    return awaitCloseNotify(task: task, ssl: ssl)
  }
  let code = sslError(task: task, ssl: ssl, result: received)
  clearTlsErrors(task: task)
  // ZERO_RETURN is the peer's close_notify; anything else ends the attempt.
  if (code != sslErrorWantRead()) {
    return void
  }
  let first = pollItems(of: task)
  let second = pollOffset(of: first, by: HostSize(value: 1))
  configurePollItem(item: first, descriptor: socketDescriptor(of: task), events: HostShort(value: pollReadable.value))
  configurePollItem(item: second, descriptor: cancelDescriptor(of: task), events: HostShort(value: pollReadable.value))
  let status = hostPoll(items: first, count: HostDescriptorCount(value: 2), milliseconds: CInt(value: 10))
  if (status.value < 0 && hostErrno.value != interrupted.value) {
    return void
  }
  if (status.value > 0 && pollReturned(of: second).value != 0) {
    return void
  }
  return awaitCloseNotify(task: task, ssl: ssl)
}

function closeConnection(task: TaskView): void {
  if (tlsClean(of: task).value != 0 && earlyResponse(of: task).value == 0
    && errorCode(of: task).value == 0) {
    shutdownTls(task: task, ssl: tlsConnection(of: task))
    shutdownTls(task: task, ssl: proxyConnection(of: task))
  }
  setTlsClean(of: task, to: CInt(value: 0))
  releaseSsl(task: task, ssl: tlsConnection(of: task))
  setTlsConnection(of: task, to: nullSsl)
  releaseSsl(task: task, ssl: proxyConnection(of: task))
  setProxyConnection(of: task, to: nullSsl)
  setIoConnection(of: task, to: nullSsl)
  let descriptor = socketDescriptor(of: task).value
  if (descriptor >= 0) {
    discardSocket(descriptor: CInt(value: descriptor))
    setSocketDescriptor(of: task, to: CInt(value: -1))
  }
  setIoStart(of: task, to: HostSize(value: 0))
  setIoEnd(of: task, to: HostSize(value: 0))
  return void
}

function waitSocket(task: TaskView, events: CInt): CInt {
  return waitForDescriptor(
    task: task,
    descriptor: socketDescriptor(of: task),
    events: HostShort(value: events.value),
  )
}

function transportWrite(task: TaskView, source: CharView, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  if (length < 0) {
    return fail(task: task, code: arithmeticError(), detail: 0)
  }
  if (stopRequested(task: task) == 1) {
    return CInt(value: 0)
  }
  let chunk = smaller(left: length, right: 1048576)
  let ssl = ioConnection(of: task)
  if (ssl == nullSsl) {
    let written = hostWriteChars(
      descriptor: socketDescriptor(of: task),
      source: source,
      length: HostSize(value: chunk),
    )
    let code = hostErrno.value
    if (written.value > 0 && written.value <= chunk) {
      return transportWrite(
        task: task,
        source: at(view: source, index: written.value),
        length: minus(task: task, left: length, right: written.value),
      )
    }
    if (written.value < 0 && code == interrupted.value) {
      return transportWrite(task: task, source: source, length: length)
    }
    if (written.value < 0 && (code == again.value || code == wouldBlock.value)) {
      if (waitSocket(task: task, events: pollWritable).value == 0) {
        return CInt(value: 0)
      }
      return transportWrite(task: task, source: source, length: length)
    }
    return fail(task: task, code: socketIoError(), detail: code)
  }
  clearTlsErrors(task: task)
  let =writeFn = sslWriteFunction(of: symSslWrite(of: task))
  let written = callSslWrite(fn: *writeFn, ssl: ssl, source: source, length: CInt(value: chunk))
  endSslWrite(fn: writeFn)
  if (written.value > 0 && written.value <= chunk) {
    return transportWrite(
      task: task,
      source: at(view: source, index: written.value),
      length: minus(task: task, left: length, right: written.value),
    )
  }
  let code = sslError(task: task, ssl: ssl, result: written)
  if (code == sslErrorWantRead() || code == sslErrorWantWrite()) {
    // OpenSSL requires the identical buffer and length on retry, and no
    // SSL_read may run while this write is pending (a TLS 1.3 KeyUpdate
    // reply would be emitted on top of the unfinished record). Early
    // responses are therefore only probed between completed writes.
    if (waitSocket(task: task, events: code == sslErrorWantRead() ? pollReadable : pollWritable).value == 0) {
      return CInt(value: 0)
    }
    return transportWrite(task: task, source: source, length: length)
  }
  setTlsClean(of: task, to: CInt(value: 0))
  return fail(task: task, code: tlsIoError(), detail: code)
}

function socketReadable(task: TaskView): Int {
  let item = pollItems(of: task)
  configurePollItem(
    item: item,
    descriptor: socketDescriptor(of: task),
    events: HostShort(value: pollReadable.value),
  )
  let status = hostPoll(
    items: item,
    count: HostDescriptorCount(value: 1),
    milliseconds: CInt(value: 0),
  )
  if (status.value > 0 && pollReturned(of: item).value != 0) {
    return 1
  }
  return 0
}

/// During an upload, and only between completed writes, checks without
/// blocking whether the origin has already sent its final response (or ended
/// the connection). TLS post-handshake messages (session tickets, KeyUpdate)
/// are consumed by SSL_read; interim 1xx heads (100 Continue, 103 Early
/// Hints) are parsed, charged to the head budget and discarded so the upload
/// continues. A final head stays in `io` for the response parser. Returns 1
/// once the upload must stop (callers check `failed` first).
function probeResponse(task: TaskView): CInt {
  if (earlyResponse(of: task).value != 0) {
    return CInt(value: 1)
  }
  let ssl = ioConnection(of: task)
  if (ssl == nullSsl || compactInput(task: task) < 0) {
    return CInt(value: 0)
  }
  let used = ioEnd(of: task).value
  if (used >= ioBytes() || socketReadable(task: task) == 0) {
    return CInt(value: 0)
  }
  clearTlsErrors(task: task)
  let =readFn = sslReadFunction(of: symSslRead(of: task))
  let received = callSslRead(
    fn: *readFn,
    ssl: ssl,
    destination: at(view: io(of: task), index: used),
    capacity: CInt(value: minus(task: task, left: ioBytes(), right: used)),
  )
  endSslRead(fn: readFn)
  if (received.value > 0) {
    setIoEnd(of: task, to: HostSize(value: plus(task: task, left: used, right: received.value)))
    return classifyBufferedHeads(task: task)
  }
  let code = sslError(task: task, ssl: ssl, result: received)
  if (code == sslErrorWantRead() || code == sslErrorWantWrite()) {
    return CInt(value: 0)
  }
  // The origin ended the connection; the response parser reports how.
  if (code != sslErrorZeroReturn()) {
    setTlsClean(of: task, to: CInt(value: 0))
  }
  setEarlyResponse(of: task, to: CInt(value: 1))
  return CInt(value: 1)
}

/// True when io[from, end) holds a complete response head (a line feed
/// followed by an empty CRLF or LF line).
function headBuffered(task: TaskView, from: Int, end: Int): Int {
  let newline = indexOf(task: task, view: io(of: task), from: from, to: end, code: 10)
  if (newline < 0) {
    return 0
  }
  let next = plus(task: task, left: newline, right: 1)
  let after = plus(task: task, left: newline, right: 2)
  if (charIs(view: io(of: task), index: next, end: end, code: 10) == 1
    || (charIs(view: io(of: task), index: next, end: end, code: 13) == 1
      && charIs(view: io(of: task), index: after, end: end, code: 10) == 1)) {
    return 1
  }
  return headBuffered(task: task, from: next, end: end)
}

/// Discards complete interim heads at the front of `io`. Stops the upload
/// (returning 1) at the first final head, which is rewound so readFinalHead
/// parses and charges it exactly once.
function classifyBufferedHeads(task: TaskView): CInt {
  let start = ioStart(of: task).value
  if (headBuffered(task: task, from: start, end: ioEnd(of: task).value) == 0) {
    return CInt(value: 0)
  }
  let budget = headBytes(of: task)
  if (readHead(task: task, fields: collectFields()).value == 0) {
    return CInt(value: 1)
  }
  let status = responseStatus(of: task).value
  if (status >= 100 && status < 200 && status != 101) {
    return classifyBufferedHeads(task: task)
  }
  setIoStart(of: task, to: HostSize(value: start))
  setHeadBytes(of: task, to: budget)
  setEarlyResponse(of: task, to: CInt(value: 1))
  return CInt(value: 1)
}

/// A body write failed: if the origin closed after sending its final
/// response, that response (still readable from the socket) is the result.
function recoverEarlyResponse(task: TaskView): CInt {
  let code = errorCode(of: task)
  let detail = errorDetail(of: task)
  if (code.value != tlsIoError().value && code.value != socketIoError().value) {
    return CInt(value: 0)
  }
  setErrorCode(of: task, to: CInt(value: 0))
  setErrorDetail(of: task, to: HostI64(value: 0))
  setEarlyResponse(of: task, to: CInt(value: 0))
  let probed = probeResponse(task: task)
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  if (probed.value != 0 && ioEnd(of: task).value > ioStart(of: task).value) {
    return CInt(value: 1)
  }
  setErrorCode(of: task, to: code)
  setErrorDetail(of: task, to: detail)
  return CInt(value: 0)
}

/// Returns bytes read (> 0), 0 at a clean end of zs (TCP EOF or TLS
/// close_notify), -2 when TLS ended without close_notify, and -1 after
/// recording an error.
function transportRead(task: TaskView, destination: CharView, capacity: Int): Int {
  if (stopRequested(task: task) == 1) {
    return -1
  }
  let ssl = ioConnection(of: task)
  if (ssl == nullSsl) {
    let received = hostRead(
      descriptor: socketDescriptor(of: task),
      destination: destination,
      capacity: HostSize(value: capacity),
    )
    let code = hostErrno.value
    if (received.value >= 0) {
      return received.value
    }
    if (code == interrupted.value) {
      return transportRead(task: task, destination: destination, capacity: capacity)
    }
    if (code == again.value || code == wouldBlock.value) {
      if (waitSocket(task: task, events: pollReadable).value == 0) {
        return -1
      }
      return transportRead(task: task, destination: destination, capacity: capacity)
    }
    record(task: task, code: socketIoError(), detail: code)
    return -1
  }
  clearTlsErrors(task: task)
  let =readFn = sslReadFunction(of: symSslRead(of: task))
  let received = callSslRead(fn: *readFn, ssl: ssl, destination: destination, capacity: CInt(value: capacity))
  endSslRead(fn: readFn)
  if (received.value > 0 && received.value <= capacity) {
    return received.value
  }
  let code = sslError(task: task, ssl: ssl, result: received)
  if (code == sslErrorZeroReturn()) {
    return 0
  }
  if (code == sslErrorWantRead() || code == sslErrorWantWrite()) {
    if (waitSocket(task: task, events: code == sslErrorWantRead() ? pollReadable : pollWritable).value == 0) {
      return -1
    }
    return transportRead(task: task, destination: destination, capacity: capacity)
  }
  setTlsClean(of: task, to: CInt(value: 0))
  let packed = lastTlsError(task: task)
  if ((code == sslErrorSsl() && packed == unexpectedEofError())
    || (code == sslErrorSyscall() && packed == 0 && received.value == 0)) {
    return -2
  }
  record(task: task, code: tlsIoError(), detail: code)
  return -1
}

/// Compacts unread input to the front of `io` and reads more after it.
/// Returns transportRead's result, or -3 when the buffer is already full.
/// Moves unread input to the front of `io`. Returns 0, or -1 after an error.
function compactInput(task: TaskView): Int {
  let start = ioStart(of: task).value
  if (start == 0) {
    return 0
  }
  let pending = minus(task: task, left: ioEnd(of: task).value, right: start)
  if (pending > 0) {
    let moved = hostMoveChars(
      destination: io(of: task),
      source: at(view: io(of: task), index: start),
      length: HostSize(value: pending),
    )
    if (moved != io(of: task)) {
      record(task: task, code: pipeError(), detail: 0)
      return -1
    }
  }
  setIoStart(of: task, to: HostSize(value: 0))
  setIoEnd(of: task, to: HostSize(value: pending))
  return 0
}

function fillInput(task: TaskView): Int {
  if (compactInput(task: task) < 0) {
    return -1
  }
  let used = ioEnd(of: task).value
  if (used >= ioBytes()) {
    return -3
  }
  let received = transportRead(
    task: task,
    destination: at(view: io(of: task), index: used),
    capacity: minus(task: task, left: ioBytes(), right: used),
  )
  if (received > 0) {
    setIoEnd(of: task, to: HostSize(value: plus(task: task, left: used, right: received)))
  }
  return received
}

/// Makes the next LF-terminated line available as [line_start, +line_length)
/// in `io` (without its CR LF) and consumes it.
function nextLine(task: TaskView, scanned: Int, tooLong: CInt): CInt {
  let start = ioStart(of: task).value
  let end = ioEnd(of: task).value
  let newline = indexOf(
    task: task,
    view: io(of: task),
    from: plus(task: task, left: start, right: scanned),
    to: end,
    code: 10,
  )
  if (newline >= 0) {
    let beforeNewline = minus(task: task, left: newline, right: 1)
    let lineEnd = if (newline > start && charAt(view: io(of: task), index: beforeNewline) == 13) {
      produce beforeNewline
    } else {
      produce newline
    }
    setLineStart(of: task, to: HostSize(value: start))
    setLineLength(of: task, to: HostSize(value: minus(task: task, left: lineEnd, right: start)))
    setLineCrlf(of: task, to: CInt(value: if (lineEnd == newline) { produce 0 } else { produce 1 }))
    setIoStart(of: task, to: HostSize(value: plus(task: task, left: newline, right: 1)))
    return CInt(value: 1)
  }
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  let pending = minus(task: task, left: end, right: start)
  let received = fillInput(task: task)
  if (received == -3) {
    return fail(task: task, code: tooLong, detail: 0)
  }
  if (received == 0 || received == -2) {
    return fail(task: task, code: closedEarlyError(), detail: 1)
  }
  if (received < 0) {
    return CInt(value: 0)
  }
  return nextLine(task: task, scanned: pending, tooLong: tooLong)
}

function accountHead(task: TaskView, length: Int): CInt {
  let next = plus(task: task, left: headBytes(of: task).value, right: length)
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  if (next > maximumResponseHeaderBytes(of: task).value) {
    return fail(task: task, code: headerBoundError(), detail: 0)
  }
  setHeadBytes(of: task, to: HostSize(value: next))
  return CInt(value: 1)
}

function parseStatusLine(task: TaskView): CInt {
  let line = at(view: io(of: task), index: lineStart(of: task).value)
  let length = lineLength(of: task).value
  // HTTP-version is case-sensitive (RFC 9112 section 2.3).
  if (length < 12 || hostCompareBytes(
    left: line,
    right: litStatusPrefix(of: task),
    length: HostSize(value: 7),
  ).value != 0) {
    return fail(task: task, code: invalidHeadError(), detail: 1)
  }
  let minor = charAt(view: line, index: 7)
  let first = charAt(view: line, index: 9)
  let second = charAt(view: line, index: 10)
  let third = charAt(view: line, index: 11)
  if ((minor != 48 && minor != 49) || charAt(view: line, index: 8) != 32
    || first < 49 || first > 57 || isDigit(code: second) == 0 || isDigit(code: third) == 0
    || (length > 12 && charAt(view: line, index: 12) != 32)) {
    return fail(task: task, code: invalidHeadError(), detail: 1)
  }
  let status = parseDecimal(task: task, view: line, index: 9, end: 12, value: 0, limit: 999)
  if (status < 100) {
    return fail(task: task, code: invalidHeadError(), detail: 1)
  }
  if (minor == 48) {
    // HTTP/1.0 has no transfer codings (RFC 9112 section 6.1), so its first
    // Transfer-Encoding line is as wrong as a second one.
    setFramingSeen(of: task, to: CInt(value: 1))
  }
  setResponseStatus(of: task, to: CLong(value: status))
  return CInt(value: 1)
}

function resetHead(task: TaskView): void {
  setResponseHeaderBytes(of: task, to: HostSize(value: 0))
  setResponseContentLength(of: task, to: HostI64(value: -1))
  setResponseChunked(of: task, to: CInt(value: 0))
  setFramingSeen(of: task, to: CInt(value: 0))
  setResponseHasLocation(of: task, to: CInt(value: 0))
  setResponseEncoding(of: task, to: CInt(value: 0))
  setEncodingSeen(of: task, to: CInt(value: 0))
  setResponseStatus(of: task, to: CLong(value: 0))
  return void
}

/// Reads one status line plus header fields. With `collectFields`, field lines
/// are forwarded (CRLF-normalized) in `response_headers` for the head event.
/// Every line, including status lines of skipped 1xx responses, is charged
/// against `head_bytes`, which the caller resets once per request.
function readHead(task: TaskView, fields: HeaderMode): CInt {
  resetHead(task: task)
  if (nextLine(task: task, scanned: 0, tooLong: headerBoundError()).value == 0
    || accountHead(task: task, length: plus(task: task, left: lineLength(of: task).value, right: 2)).value == 0
    || parseStatusLine(task: task).value == 0
    || readHeaderFields(task: task, fields: fields).value == 0) {
    return CInt(value: 0)
  }
  if (responseChunked(of: task).value != 0 && responseContentLength(of: task).value >= 0) {
    // RFC 9112 section 6.3: both framings at once is a smuggling vector, in an
    // interim response too.
    return fail(task: task, code: invalidHeadError(), detail: 6)
  }
  return CInt(value: 1)
}

function tokenChar(code: Int): Int {
  return isAlpha(code: code) == 1 || isDigit(code: code) == 1
    || code == 33 || (code >= 35 && code <= 39) || code == 42 || code == 43
    || code == 45 || code == 46 || code == 94 || code == 95 || code == 96
    || code == 124 || code == 126 ? 1 : 0
}

/// RFC 9110 section 5.1: a field name is a non-empty token.
function validFieldName(task: TaskView, line: CharView, index: Int, end: Int): Int {
  if (index >= end || failed(task: task) == 1) {
    return failed(task: task) == 0 ? 1 : 0
  }
  if (tokenChar(code: charAt(view: line, index: index)) == 0) {
    return 0
  }
  return validFieldName(task: task, line: line, index: plus(task: task, left: index, right: 1), end: end)
}

/// RFC 9110 section 5.5: field values exclude NUL and every CTL except HTAB
/// (obs-text bytes >= 0x80 are allowed).
function validFieldValue(task: TaskView, line: CharView, index: Int, end: Int): Int {
  if (index >= end || failed(task: task) == 1) {
    return failed(task: task) == 0 ? 1 : 0
  }
  let code = charAt(view: line, index: index)
  if ((code >= 0 && code < 32 && code != 9) || code == 127) {
    return 0
  }
  return validFieldValue(task: task, line: line, index: plus(task: task, left: index, right: 1), end: end)
}

function readHeaderFields(task: TaskView, fields: HeaderMode): CInt {
  if (nextLine(task: task, scanned: 0, tooLong: headerBoundError()).value == 0) {
    return CInt(value: 0)
  }
  let length = lineLength(of: task).value
  if (length == 0) {
    return CInt(value: 1)
  }
  if (accountHead(task: task, length: plus(task: task, left: length, right: 2)).value == 0) {
    return CInt(value: 0)
  }
  let line = at(view: io(of: task), index: lineStart(of: task).value)
  // Obsolete line folding and whitespace before the colon are rejected
  // (RFC 9112 section 5): they are classic response-splitting vectors.
  if (isSpace(code: charAt(view: line, index: 0)) == 1) {
    return fail(task: task, code: invalidHeadError(), detail: 2)
  }
  let colon = indexOf(task: task, view: line, from: 0, to: length, code: 58)
  if (colon < 1 || validFieldName(task: task, line: line, index: 0, end: colon) == 0
    || validFieldValue(task: task, line: line, index: plus(task: task, left: colon, right: 1), end: length) == 0) {
    return fail(task: task, code: invalidHeadError(), detail: 3)
  }
  let valueStart = skipSpaces(task: task, view: line, from: plus(task: task, left: colon, right: 1), to: length)
  let valueEnd = trimSpaces(task: task, view: line, from: valueStart, to: length)
  let offset = responseHeaderBytes(of: task).value
  if (fields.value == collectFields().value && collectHeaderLine(task: task, line: line, length: length).value == 0) {
    return CInt(value: 0)
  }
  if (interpretHeader(
    task: task, line: line, nameLength: colon, valueStart: valueStart, valueEnd: valueEnd,
    offset: offset, fields: fields,
  ).value == 0) {
    return CInt(value: 0)
  }
  return readHeaderFields(task: task, fields: fields)
}

function collectHeaderLine(task: TaskView, line: CharView, length: Int): CInt {
  let capacity = plus(task: task, left: maximumResponseHeaderBytes(of: task).value, right: 1)
  let withLine = copyInto(
    task: task, destination: responseHeaders(of: task), used: responseHeaderBytes(of: task).value,
    capacity: capacity, source: line, length: length,
    overflowCode: headerBoundError(), overflowDetail: 0,
  )
  if (withLine < 0) {
    return CInt(value: 0)
  }
  let withEnd = copyInto(
    task: task, destination: responseHeaders(of: task), used: withLine,
    capacity: capacity, source: litCrlf(of: task), length: 2,
    overflowCode: headerBoundError(), overflowDetail: 0,
  )
  if (withEnd < 0) {
    return CInt(value: 0)
  }
  setResponseHeaderBytes(of: task, to: HostSize(value: withEnd))
  return CInt(value: 1)
}

function interpretHeader(
  task: TaskView,
  line: CharView,
  nameLength: Int,
  valueStart: Int,
  valueEnd: Int,
  offset: Int,
  fields: HeaderMode,
): CInt {
  let status = responseStatus(of: task).value
  if (fields.value == tunnelFields().value && status >= 200 && status < 300) {
    // The framing fields of a successful CONNECT response are ignored
    // (RFC 9110 section 9.3.6).
    return CInt(value: 1)
  }
  let value = at(view: line, index: valueStart)
  let valueLength = minus(task: task, left: valueEnd, right: valueStart)
  if (sameCaseless(text: line, length: nameLength, literal: litContentLength(of: task)) == 1) {
    let parsed = if (valueLength > 0) {
      produce parseDecimal(task: task, view: line, index: valueStart, end: valueEnd, value: 0, limit: 4503599627370496)
    } else {
      produce -1
    }
    let previous = responseContentLength(of: task).value
    if (parsed < 0 || (previous >= 0 && previous != parsed)) {
      return fail(task: task, code: invalidHeadError(), detail: 4)
    }
    setResponseContentLength(of: task, to: HostI64(value: parsed))
    return CInt(value: 1)
  }
  if (sameCaseless(text: line, length: nameLength, literal: litTransferEncoding(of: task)) == 1) {
    if (framingSeen(of: task).value != 0
      || sameCaseless(text: value, length: valueLength, literal: litChunked(of: task)) == 0) {
      return fail(task: task, code: unsupportedEncodingError(), detail: 2)
    }
    setFramingSeen(of: task, to: CInt(value: 1))
    setResponseChunked(of: task, to: CInt(value: 1))
    return CInt(value: 1)
  }
  if (fields.value == tunnelFields().value) {
    // The other fields of a CONNECT response describe the proxy hop only.
    return CInt(value: 1)
  }
  if (sameCaseless(text: line, length: nameLength, literal: litLocation(of: task)) == 1) {
    setResponseHasLocation(of: task, to: CInt(value: 1))
    setLocationOffset(of: task, to: HostSize(value: plus(task: task, left: offset, right: valueStart)))
    setLocationLength(of: task, to: HostSize(value: valueLength))
    return CInt(value: 1)
  }
  if (decompressResponse(of: task).value != 0
    && sameCaseless(text: line, length: nameLength, literal: litContentEncoding(of: task)) == 1) {
    let gzip = sameCaseless(text: value, length: valueLength, literal: litGzip(of: task)) == 1
      || sameCaseless(text: value, length: valueLength, literal: litXGzip(of: task)) == 1
    let deflate = sameCaseless(text: value, length: valueLength, literal: litDeflate(of: task)) == 1
    let identity = sameCaseless(text: value, length: valueLength, literal: litIdentity(of: task)) == 1
    // 0 identity, 1 gzip, 2 unsupported, 3 deflate.
    let encoding = if (encodingSeen(of: task).value != 0) {
      produce 2
    } else if (gzip) {
      produce 1
    } else if (deflate) {
      produce 3
    } else if (identity) {
      produce 0
    } else {
      produce 2
    }
    setEncodingSeen(of: task, to: CInt(value: 1))
    setResponseEncoding(of: task, to: CInt(value: encoding))
    return CInt(value: 1)
  }
  return CInt(value: 1)
}

function readFinalHead(task: TaskView): CInt {
  if (readHead(task: task, fields: collectFields()).value == 0) {
    return CInt(value: 0)
  }
  let status = responseStatus(of: task).value
  if (status >= 100 && status < 200) {
    if (status == 101) {
      return fail(task: task, code: invalidHeadError(), detail: 5)
    }
    return readFinalHead(task: task)
  }
  return CInt(value: 1)
}

function lineEndIndex(task: TaskView, block: CharView, index: Int): Int {
  let code = charAt(view: block, index: index)
  if (code == 0 || code == 10 || failed(task: task) == 1) {
    return index
  }
  return lineEndIndex(task: task, block: block, index: plus(task: task, left: index, right: 1))
}

function credentialHeader(task: TaskView, line: CharView, length: Int): Int {
  let colon = indexOf(task: task, view: line, from: 0, to: length, code: 58)
  return colon > 0 && (sameCaseless(text: line, length: colon, literal: litAuthorization(of: task)) == 1
    || sameCaseless(text: line, length: colon, literal: litCookie(of: task)) == 1
    || sameCaseless(text: line, length: colon, literal: litProxyAuthorization(of: task)) == 1) ? 1 : 0
}

/// A field that describes the request body: every `Content-*` field, and the
/// others that RFC 9110 section 15.4 names.
function contentHeader(task: TaskView, line: CharView, length: Int): Int {
  let colon = indexOf(task: task, view: line, from: 0, to: length, code: 58)
  return (colon > 8 && hostCompareCase(
    left: line,
    // Its first 8 characters are `content-`.
    right: litContentLength(of: task),
    length: HostSize(value: 8),
  ).value == 0)
    || sameCaseless(text: line, length: colon, literal: litDigest(of: task)) == 1
    || sameCaseless(text: line, length: colon, literal: litLastModified(of: task)) == 1 ? 1 : 0
}

/// Appends the LF-separated caller header block as CRLF lines. Credentials
/// are withheld once a redirect has left the original origin, and fields about
/// the body once a redirect has dropped it.
function appendHeaderLines(
  task: TaskView,
  block: CharView,
  offset: Int,
  credentials: HeaderForwarding,
  content: HeaderForwarding,
): CInt {
  if (charAt(view: block, index: offset) == 0) {
    return CInt(value: 1)
  }
  let end = lineEndIndex(task: task, block: block, index: offset)
  let length = minus(task: task, left: end, right: offset)
  let next = if (charAt(view: block, index: end) == 10) { produce plus(task: task, left: end, right: 1) } else { produce end }
  let line = at(view: block, index: offset)
  let colon = indexOf(task: task, view: line, from: 0, to: length, code: 58)
  if (colon < 1 || indexOf(task: task, view: line, from: 0, to: colon, code: 32) >= 0
    || indexOf(task: task, view: line, from: 0, to: colon, code: 9) >= 0) {
    // Every caller line must be `name: value` with a whitespace-free name.
    return fail(task: task, code: requestHeadError(), detail: 1)
  }
  if (!(credentials.value == withholdFields().value && credentialHeader(task: task, line: line, length: length) == 1)
    && !(content.value == withholdFields().value && contentHeader(task: task, line: line, length: length) == 1)) {
    if (append(task: task, buffer: requestBuffer(), source: line, length: length).value == 0
      || appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task)).value == 0) {
      return CInt(value: 0)
    }
  }
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  return appendHeaderLines(
    task: task, block: block, offset: next,
    credentials: credentials, content: content,
  )
}

function bodyMethod(task: TaskView): Int {
  return methodIs(task: task, literal: litPost(of: task)) == 1 || methodIs(task: task, literal: litPut(of: task)) == 1
    || methodIs(task: task, literal: litPatch(of: task)) == 1 ? 1 : 0
}

function appendFraming(task: TaskView): CInt {
  if (sendBody(of: task).value == 0) {
    return CInt(value: 1)
  }
  let declared = contentLength(of: task).value
  if (declared < 0) {
    return appendText(task: task, buffer: requestBuffer(), text: litChunkedLine(of: task))
  }
  if (declared == 0 && bodyMethod(task: task) == 0) {
    return CInt(value: 1)
  }
  if (appendText(task: task, buffer: requestBuffer(), text: litContentLengthLine(of: task)).value == 0
    || appendNumber(task: task, buffer: requestBuffer(), value: declared).value == 0) {
    return CInt(value: 0)
  }
  return appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task))
}

function composeRequest(task: TaskView): CInt {
  setRequestLength(of: task, to: HostSize(value: 0))
  let methodWritten = if (useGet(of: task).value != 0) {
    produce appendText(task: task, buffer: requestBuffer(), text: litGet(of: task))
  } else {
    produce append(task: task, buffer: requestBuffer(), source: method(of: task), length: methodLength(of: task).value)
  }
  if (methodWritten.value == 0
    || appendCode(task: task, buffer: requestBuffer(), code: 32).value == 0
    || append(task: task, buffer: requestBuffer(), source: target(of: task), length: targetLength(of: task).value).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litHttpVersion(of: task)).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litHostLine(of: task)).value == 0
    || appendAuthority(
      task: task, buffer: requestBuffer(), host: originHost(of: task),
      ipv6: originIpv6(of: task).value, port: originPort(of: task).value, defaultPort: omitDefaultPort(),
    ).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task)).value == 0) {
    return CInt(value: 0)
  }
  if (customUserAgent(of: task).value == 0 && (
    appendText(task: task, buffer: requestBuffer(), text: litUserAgentLine(of: task)).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: userAgent(of: task)).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task)).value == 0)) {
    return CInt(value: 0)
  }
  if (decompressResponse(of: task).value != 0 && customAcceptEncoding(of: task).value == 0
    && appendText(task: task, buffer: requestBuffer(), text: litAcceptEncodingLine(of: task)).value == 0) {
    return CInt(value: 0)
  }
  if (appendHeaderLines(
    task: task, block: headerBlock(of: task), offset: 0,
    credentials: stripCredentials(of: task).value != 0 ? withholdFields() : forwardFields(),
    content: sendBody(of: task).value == 0 ? withholdFields() : forwardFields(),
  ).value == 0 || appendFraming(task: task).value == 0) {
    return CInt(value: 0)
  }
  return appendText(task: task, buffer: requestBuffer(), text: litConnectionClose(of: task))
}

/// Sends the body from its start or from where an earlier call stopped. With a
/// replay buffer the body passes through that buffer, so a redirect that keeps
/// it can send what was already read again before reading the rest.
function sendFixedBody(task: TaskView, declared: Int): CInt {
  let uploaded = uploadedBytes(of: task).value
  if (uploaded == declared) {
    return CInt(value: 1)
  }
  let probed = probeResponse(task: task)
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  if (probed.value != 0) {
    return CInt(value: 1)
  }
  let available = minus(task: task, left: maximumRequestBytes(of: task).value, right: uploaded)
  let capacity = smaller(left: minus(task: task, left: declared, right: uploaded), right: uploadChunkBytes())
  if (failed(task: task) == 1 || capacity <= 0 || available < 0) {
    return fail(task: task, code: requestBoundError(), detail: 0)
  }
  let replayable = bodyReplay(of: task) != nullChar
  let data = if (replayable) {
    produce at(view: bodyReplay(of: task), index: uploaded)
  } else {
    produce at(view: upload(of: task), index: 6)
  }
  let kept = minus(task: task, left: replayBytes(of: task).value, right: uploaded)
  let received = if (kept > 0) {
    produce smaller(left: capacity, right: kept)
  } else {
    produce readRequestBody(task: task, destination: data, capacity: capacity)
  }
  if (received < 0) {
    return CInt(value: 0)
  }
  if (received == 0) {
    return fail(task: task, code: requestEofError(), detail: 0)
  }
  if (received > available) {
    return fail(task: task, code: requestBoundError(), detail: 0)
  }
  if (replayable && kept <= 0) {
    setReplayBytes(of: task, to: HostSize(value: plus(task: task, left: uploaded, right: received)))
  }
  if (transportWrite(task: task, source: data, length: received).value == 0) {
    return recoverEarlyResponse(task: task)
  }
  setUploadedBytes(of: task, to: HostSize(value: plus(task: task, left: uploaded, right: received)))
  return sendFixedBody(task: task, declared: declared)
}

/// Unknown-length bodies need one bounded look-ahead byte to distinguish an
/// exact-bound EOF from an over-bound stream. Each chunk is framed in place as
/// four fixed hex digits, CRLF, data, CRLF (leading zeros are valid).
function sendChunkedBody(task: TaskView): CInt {
  let probed = probeResponse(task: task)
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  if (probed.value != 0) {
    return CInt(value: 1)
  }
  let uploaded = uploadedBytes(of: task).value
  let available = minus(task: task, left: maximumRequestBytes(of: task).value, right: uploaded)
  if (failed(task: task) == 1 || available < 0) {
    return fail(task: task, code: requestBoundError(), detail: 0)
  }
  let capacity = smaller(left: plus(task: task, left: available, right: 1), right: uploadChunkBytes())
  let buffer = upload(of: task)
  let received = readRequestBody(task: task, destination: at(view: buffer, index: 6), capacity: capacity)
  if (received < 0) {
    return CInt(value: 0)
  }
  if (received == 0) {
    if (transportWrite(task: task, source: litLastChunk(of: task), length: 5).value == 0) {
      return recoverEarlyResponse(task: task)
    }
    return CInt(value: 1)
  }
  if (received > available) {
    return fail(task: task, code: requestBoundError(), detail: 0)
  }
  let digits = hostFormat(
    destination: buffer,
    capacity: HostSize(value: 5),
    format: litHexFormat(of: task),
    value: HostLongLong(value: received),
  )
  if (digits.value != 4) {
    return fail(task: task, code: arithmeticError(), detail: 0)
  }
  let dataEnd = plus(task: task, left: received, right: 6)
  putChar(view: buffer, index: 4, code: 13)
  putChar(view: buffer, index: 5, code: 10)
  putChar(view: buffer, index: dataEnd, code: 13)
  putChar(view: buffer, index: plus(task: task, left: dataEnd, right: 1), code: 10)
  if (failed(task: task) == 1) {
    return CInt(value: 0)
  }
  if (transportWrite(task: task, source: buffer, length: plus(task: task, left: dataEnd, right: 2)).value == 0) {
    return recoverEarlyResponse(task: task)
  }
  setUploadedBytes(of: task, to: HostSize(value: plus(task: task, left: uploaded, right: received)))
  return sendChunkedBody(task: task)
}

/// Streams the request body. An origin that sends its final response early
/// (e.g. 413 without reading the body) ends the upload; that response is then
/// the transfer's result and `uploaded_bytes` reports what was written.
function sendRequestBody(task: TaskView): CInt {
  if (sendBody(of: task).value == 0) {
    return CInt(value: 1)
  }
  let declared = contentLength(of: task).value
  if (declared == 0) {
    return CInt(value: 1)
  }
  setUploading(of: task, to: CInt(value: 1))
  let sent = if (declared > 0) {
    produce sendFixedBody(task: task, declared: declared)
  } else {
    produce sendChunkedBody(task: task)
  }
  setUploading(of: task, to: CInt(value: 0))
  return sent
}

/// Response heads of one request share one `maximumResponseHeaderBytes`
/// budget, including every interim 1xx response.
function startHeadBudget(task: TaskView): CInt {
  setHeadBytes(of: task, to: HostSize(value: 0))
  return CInt(value: 1)
}

/// The CONNECT response, after any interim 1xx responses (RFC 9110 15.2).
function readProxyHead(task: TaskView): CInt {
  if (readHead(task: task, fields: tunnelFields()).value == 0) {
    return CInt(value: 0)
  }
  let status = responseStatus(of: task).value
  if (status >= 100 && status < 200) {
    if (status == 101) {
      return fail(task: task, code: invalidHeadError(), detail: 5)
    }
    return readProxyHead(task: task)
  }
  return CInt(value: 1)
}

function openTunnel(task: TaskView): CInt {
  setRequestLength(of: task, to: HostSize(value: 0))
  if (appendText(task: task, buffer: requestBuffer(), text: litConnect(of: task)).value == 0
    || appendAuthority(
      task: task, buffer: requestBuffer(), host: originHost(of: task),
      ipv6: originIpv6(of: task).value, port: originPort(of: task).value, defaultPort: writeDefaultPort(),
    ).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litHttpVersion(of: task)).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litHostLine(of: task)).value == 0
    || appendAuthority(
      task: task, buffer: requestBuffer(), host: originHost(of: task),
      ipv6: originIpv6(of: task).value, port: originPort(of: task).value, defaultPort: writeDefaultPort(),
    ).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task)).value == 0) {
    return CInt(value: 0)
  }
  if (customProxyUserAgent(of: task).value == 0 && (
    appendText(task: task, buffer: requestBuffer(), text: litUserAgentLine(of: task)).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: userAgent(of: task)).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task)).value == 0)) {
    return CInt(value: 0)
  }
  if (appendHeaderLines(
    task: task, block: proxyHeaderBlock(of: task), offset: 0,
    credentials: forwardFields(), content: forwardFields(),
  ).value == 0
    || appendText(task: task, buffer: requestBuffer(), text: litCrlf(of: task)).value == 0
    || transportWrite(task: task, source: request(of: task), length: requestLength(of: task).value).value == 0
    || startHeadBudget(task: task).value == 0
    || readProxyHead(task: task).value == 0) {
    return CInt(value: 0)
  }
  let status = responseStatus(of: task).value
  if (status < 200 || status > 299) {
    return fail(task: task, code: proxyRejectedError(), detail: status)
  }
  // The origin speaks first only after our ClientHello; earlier bytes are a
  // proxy protocol violation.
  if (ioStart(of: task).value != ioEnd(of: task).value) {
    return fail(task: task, code: proxyRejectedError(), detail: 1)
  }
  return CInt(value: 1)
}

function openConnection(task: TaskView): CInt {
  setIoStart(of: task, to: HostSize(value: 0))
  setIoEnd(of: task, to: HostSize(value: 0))
  setIoConnection(of: task, to: nullSsl)
  setEarlyResponse(of: task, to: CInt(value: 0))
  if (proxyUrlLength(of: task).value == 0) {
    if (connectTcp(task: task, host: originHost(of: task), port: originPort(of: task).value).value == 0
      || newTls(task: task, host: originHost(of: task), layer: originTls()).value == 0
      || attachSocket(task: task, ssl: tlsConnection(of: task)).value == 0) {
      return CInt(value: 0)
    }
    return finishHandshake(task: task)
  }
  if (connectTcp(task: task, host: proxyHost(of: task), port: proxyPort(of: task).value).value == 0) {
    return CInt(value: 0)
  }
  let secureProxy = proxyTls(of: task).value != 0
  if (secureProxy) {
    if (newTls(task: task, host: proxyHost(of: task), layer: proxyTlsLayer()).value == 0
      || attachSocket(task: task, ssl: proxyConnection(of: task)).value == 0
      || handshake(task: task, ssl: proxyConnection(of: task)).value == 0) {
      return CInt(value: 0)
    }
    setIoConnection(of: task, to: proxyConnection(of: task))
  }
  if (openTunnel(task: task).value == 0
    || newTls(task: task, host: originHost(of: task), layer: originTls()).value == 0) {
    return CInt(value: 0)
  }
  let attached = if (secureProxy) {
    produce attachTunnel(task: task, inner: tlsConnection(of: task), outer: proxyConnection(of: task))
  } else {
    produce attachSocket(task: task, ssl: tlsConnection(of: task))
  }
  if (attached.value == 0) {
    return CInt(value: 0)
  }
  return finishHandshake(task: task)
}

function finishHandshake(task: TaskView): CInt {
  if (handshake(task: task, ssl: tlsConnection(of: task)).value == 0) {
    return CInt(value: 0)
  }
  setIoConnection(of: task, to: tlsConnection(of: task))
  setTlsClean(of: task, to: CInt(value: 1))
  setIoStart(of: task, to: HostSize(value: 0))
  setIoEnd(of: task, to: HostSize(value: 0))
  return CInt(value: 1)
}

function redirectStatus(status: Int): Int {
  return status == 300 || status == 301 || status == 302 || status == 303
    || status == 307 || status == 308 ? 1 : 0
}

function shouldRedirect(task: TaskView): Int {
  return maximumRedirects(of: task).value > 0 && responseHasLocation(of: task).value != 0
    && redirectStatus(status: responseStatus(of: task).value) == 1 ? 1 : 0
}

function schemeColon(task: TaskView, view: CharView, index: Int, length: Int): Int {
  if (index >= length || failed(task: task) == 1) {
    return -1
  }
  let code = charAt(view: view, index: index)
  if (code == 58) {
    if (index > 0) {
      return index
    }
    return -1
  }
  if (isAlpha(code: code) == 1
    || (index > 0 && (isDigit(code: code) == 1 || code == 43 || code == 45 || code == 46))) {
    return schemeColon(task: task, view: view, index: plus(task: task, left: index, right: 1), length: length)
  }
  return -1
}

function resolveAbsolute(task: TaskView, location: CharView, length: Int, colon: Int): CInt {
  if (colon == 5 && sameCaseless(text: location, length: 5, literal: litHttpsName(of: task)) == 1) {
    if (length < 8 || charAt(view: location, index: 6) != 47 || charAt(view: location, index: 7) != 47) {
      return fail(task: task, code: invalidRedirectError(), detail: 3)
    }
    if (appendText(task: task, buffer: scratchBuffer(), text: litHttpsScheme(of: task)).value == 0) {
      return CInt(value: 0)
    }
    return append(
      task: task,
      buffer: scratchBuffer(),
      source: at(view: location, index: 8),
      length: minus(task: task, left: length, right: 8),
    )
  }
  if (colon == 4 && sameCaseless(text: location, length: 4, literal: litHttpName(of: task)) == 1) {
    // Never downgrade an HTTPS transfer to cleartext.
    return fail(task: task, code: invalidRedirectError(), detail: 2)
  }
  return fail(task: task, code: invalidRedirectError(), detail: 3)
}

/// Resolves Location (RFC 3986 section 5.2, without dot-segment removal)
/// against the current origin and target into `scratch`.
function resolveLocation(task: TaskView): CInt {
  let location = at(view: responseHeaders(of: task), index: locationOffset(of: task).value)
  let length = locationLength(of: task).value
  setScratchLength(of: task, to: HostSize(value: 0))
  if (length == 0) {
    return fail(task: task, code: invalidRedirectError(), detail: 1)
  }
  let colon = schemeColon(task: task, view: location, index: 0, length: length)
  if (colon >= 0) {
    return resolveAbsolute(task: task, location: location, length: length, colon: colon)
  }
  let first = charAt(view: location, index: 0)
  if (length >= 2 && first == 47 && charAt(view: location, index: 1) == 47) {
    if (appendText(task: task, buffer: scratchBuffer(), text: litHttpsName(of: task)).value == 0
      || appendCode(task: task, buffer: scratchBuffer(), code: 58).value == 0) {
      return CInt(value: 0)
    }
    return append(task: task, buffer: scratchBuffer(), source: location, length: length)
  }
  if (appendText(task: task, buffer: scratchBuffer(), text: litHttpsScheme(of: task)).value == 0
    || appendAuthority(
      task: task, buffer: scratchBuffer(), host: originHost(of: task),
      ipv6: originIpv6(of: task).value, port: originPort(of: task).value, defaultPort: writeDefaultPort(),
    ).value == 0) {
    return CInt(value: 0)
  }
  let current = target(of: task)
  let currentLength = targetLength(of: task).value
  let query = indexOf(task: task, view: current, from: 0, to: currentLength, code: 63)
  let pathEnd = if (query < 0) { produce currentLength } else { produce query }
  let baseLength = if (first == 47) {
    produce 0
  } else if (first == 63) {
    produce pathEnd
  } else if (first == 35) {
    produce currentLength
  } else {
    produce plus(task: task, left: lastIndexOf(task: task, view: current, from: 0, to: pathEnd, code: 47), right: 1)
  }
  let locationPart = if (first == 35) { produce 0 } else { produce length }
  if (append(task: task, buffer: scratchBuffer(), source: current, length: baseLength).value == 0) {
    return CInt(value: 0)
  }
  return append(task: task, buffer: scratchBuffer(), source: location, length: locationPart)
}

/// 303 drops the body and becomes a GET unless the method is HEAD, and 301/302
/// after POST become a bodiless GET. Every other redirect sends the same method
/// and body again, which needs a replay buffer.
/// `uno:http/client_protocol#decideRedirect` states these rules.
function adjustMethod(task: TaskView, status: Int): CInt {
  let isHead = methodIs(task: task, literal: litHead(of: task)) == 1
  let isPost = methodIs(task: task, literal: litPost(of: task)) == 1
  if (status == 303 || ((status == 301 || status == 302) && isPost)) {
    if (!isHead) {
      setUseGet(of: task, to: CInt(value: 1))
    }
    setSendBody(of: task, to: CInt(value: 0))
    return CInt(value: 1)
  }
  if (sendBody(of: task).value != 0 && contentLength(of: task).value != 0) {
    if (bodyReplay(of: task) == nullChar) {
      return fail(task: task, code: invalidRedirectError(), detail: 5)
    }
    setUploadedBytes(of: task, to: HostSize(value: 0))
  }
  return CInt(value: 1)
}

function prepareRedirect(task: TaskView): CInt {
  let followed = redirectsFollowed(of: task).value
  let maximum = maximumRedirects(of: task).value
  if (followed >= maximum) {
    return fail(task: task, code: tooManyRedirectsError(), detail: maximum)
  }
  let previousPort = originPort(of: task).value
  if (adjustMethod(task: task, status: responseStatus(of: task).value).value == 0
    || resolveLocation(task: task).value == 0
    || copyInto(
      task: task, destination: previousHost(of: task), used: 0, capacity: hostBytes(),
      source: originHost(of: task), length: textLength(text: originHost(of: task)),
      overflowCode: invalidUrlError(), overflowDetail: 3,
    ) < 0
    || parseUrl(
      task: task, source: scratch(of: task), length: scratchLength(of: task).value,
      schemeLength: 8, defaultPort: 443, detail: 3,
    ).value == 0
    || commitOrigin(task: task, source: scratch(of: task), detail: 3).value == 0) {
    return CInt(value: 0)
  }
  if (previousPort != originPort(of: task).value
    || hostEqualCase(left: previousHost(of: task), right: originHost(of: task)).value != 0) {
    // Credentials never follow a redirect to another origin (sticky).
    setStripCredentials(of: task, to: CInt(value: 1))
  }
  setRedirectsFollowed(of: task, to: CInt(value: plus(task: task, left: followed, right: 1)))
  return CInt(value: 1)
}

function emitBody(task: TaskView, source: CharView, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  let downloaded = downloadedBytes(of: task).value
  let available = minus(task: task, left: maximumResponseBytes(of: task).value, right: downloaded)
  if (failed(task: task) == 1 || length > available) {
    return fail(task: task, code: responseBoundError(), detail: 0)
  }
  if (beginEvent(task: task, kind: HostByte(value: 2), length: length).value == 0
    || writeChars(task: task, source: source, length: length).value == 0) {
    return CInt(value: 0)
  }
  setFrameOpen(of: task, to: CInt(value: 0))
  setDownloadedBytes(of: task, to: HostSize(value: plus(task: task, left: downloaded, right: length)))
  return CInt(value: 1)
}

function inflatePump(task: TaskView): CInt {
  let zs = zstream(of: task)
  setInflateOutput(of: zs, to: inflatedOctets(of: task))
  setInflateOutputBytes(of: zs, to: HostUInt(value: inflateBytes()))
  let =fn = inflateFunction(of: symInflateStep(of: task))
  let result = callInflate(fn: *fn, stream: zs, flush: CInt(value: 0))
  endInflate(fn: fn)
  let produced = minus(task: task, left: inflateBytes(), right: inflateOutputBytes(of: zs).value)
  if (failed(task: task) == 1 || emitBody(task: task, source: inflated(of: task), length: produced).value == 0) {
    return CInt(value: 0)
  }
  let remaining = inflateInputBytes(of: zs).value
  if (result.value == 1) {
    setZstreamState(of: task, to: CInt(value: 2))
    if (remaining > 0) {
      if (nextGzipMember(task: task).value == 0) {
        return CInt(value: 0)
      }
      return inflatePump(task: task)
    }
    return CInt(value: 1)
  }
  if (result.value == 0 || result.value == -5) {
    if (remaining == 0 && produced < inflateBytes()) {
      return CInt(value: 1)
    }
    if (result.value == -5 && produced == 0) {
      if (remaining == 0) {
        return CInt(value: 1)
      }
      return fail(task: task, code: decompressError(), detail: -5)
    }
    return inflatePump(task: task)
  }
  return fail(task: task, code: decompressError(), detail: result.value)
}

/// RFC 1952 section 2.2: a gzip body may hold several members. Bytes after a
/// finished member start the next one (inflateReset keeps the gzip-only
/// window bits, so anything that is not a gzip member fails as Z_DATA_ERROR).
/// A deflate body is exactly one zlib stream.
function nextGzipMember(task: TaskView): CInt {
  if (responseEncoding(of: task).value != 1) {
    return fail(task: task, code: decompressError(), detail: trailingCompressionDetail())
  }
  let =fn = inflateEndFunction(of: symInflateReset(of: task))
  let reset = callInflateEnd(fn: *fn, stream: zstream(of: task))
  endInflateEnd(fn: fn)
  if (reset.value != 0) {
    return fail(task: task, code: decompressError(), detail: reset.value)
  }
  setZstreamState(of: task, to: CInt(value: 1))
  return CInt(value: 1)
}

/// Decodes io[start, start + length) (`io_octets` is the same memory typed as
/// zlib's `Bytef *`).
function inflateInput(task: TaskView, start: Int, length: Int): CInt {
  let state = zstreamState(of: task).value
  if (state == 2 && nextGzipMember(task: task).value == 0) {
    return CInt(value: 0)
  }
  let zs = zstream(of: task)
  if (state == 0) {
    // windowBits 15 + 16 accepts only a gzip wrapper (gzip, x-gzip) and 15
    // only a zlib wrapper (deflate); neither auto-detects the other.
    // 112 is sizeof(z_stream) on LP64; zlib rejects any mismatch.
    let windowBits = if (responseEncoding(of: task).value == 1) { produce 31 } else { produce 15 }
    let =initFn = inflateInitFunction(of: symInflateInit(of: task))
    let initialized = callInflateInit(
      fn: *initFn,
      stream: zs,
      windowBits: CInt(value: windowBits),
      version: zlibVersion(of: task),
      streamSize: CInt(value: 112),
    )
    endInflateInit(fn: initFn)
    if (initialized.value != 0) {
      return fail(task: task, code: decompressError(), detail: initialized.value)
    }
    setZstreamState(of: task, to: CInt(value: 1))
  }
  setInflateInput(of: zs, to: byteOffset(of: ioOctets(of: task), by: HostSize(value: start)))
  setInflateInputBytes(of: zs, to: HostUInt(value: length))
  return inflatePump(task: task)
}

function releaseInflate(task: TaskView): void {
  if (zstreamState(of: task).value != 0) {
    let =fn = inflateEndFunction(of: symInflateEnd(of: task))
    let ended = callInflateEnd(fn: *fn, stream: zstream(of: task))
    endInflateEnd(fn: fn)
    setZstreamState(of: task, to: CInt(value: 0))
    if (ended.value != 0) {
      record(task: task, code: decompressError(), detail: ended.value)
    }
  }
  return void
}

/// Delivers the response body bytes io[start, start + length).
function deliver(task: TaskView, start: Int, length: Int): CInt {
  if (length == 0) {
    return CInt(value: 1)
  }
  let encoding = responseEncoding(of: task).value
  if (encoding == 2) {
    return fail(task: task, code: unsupportedEncodingError(), detail: 1)
  }
  if (encoding == 1 || encoding == 3) {
    return inflateInput(task: task, start: start, length: length)
  }
  return emitBody(task: task, source: at(view: io(of: task), index: start), length: length)
}

function finishDecoding(task: TaskView): CInt {
  if (zstreamState(of: task).value == 1) {
    return fail(task: task, code: decompressError(), detail: truncatedCompressionDetail())
  }
  return CInt(value: 1)
}

function readFixed(task: TaskView, remaining: Int): CInt {
  if (remaining == 0) {
    return CInt(value: 1)
  }
  if (ioStart(of: task).value == ioEnd(of: task).value) {
    let received = fillInput(task: task)
    if (received == 0 || received == -2) {
      return fail(task: task, code: closedEarlyError(), detail: 1)
    }
    if (received < 0) {
      return CInt(value: 0)
    }
  }
  let start = ioStart(of: task).value
  let take = smaller(left: minus(task: task, left: ioEnd(of: task).value, right: start), right: remaining)
  setIoStart(of: task, to: HostSize(value: plus(task: task, left: start, right: take)))
  if (failed(task: task) == 1 || deliver(task: task, start: start, length: take).value == 0) {
    return CInt(value: 0)
  }
  return readFixed(task: task, remaining: minus(task: task, left: remaining, right: take))
}

function readUntilClose(task: TaskView): CInt {
  let start = ioStart(of: task).value
  let end = ioEnd(of: task).value
  if (start < end) {
    setIoStart(of: task, to: HostSize(value: end))
    if (deliver(task: task, start: start, length: minus(task: task, left: end, right: start)).value == 0) {
      return CInt(value: 0)
    }
  }
  let received = fillInput(task: task)
  if (received == 0) {
    return finishDecoding(task: task)
  }
  if (received == -2) {
    // Without close_notify an EOF-delimited body may have been truncated.
    return fail(task: task, code: closedEarlyError(), detail: 2)
  }
  if (received < 0) {
    return CInt(value: 0)
  }
  return readUntilClose(task: task)
}

/// chunk-size [ BWS ";" chunk-ext ] (RFC 9112 section 7.1). Anything after
/// the hex digits other than optional whitespace and ";" is rejected.
function parseChunkSize(task: TaskView, line: CharView, length: Int): Int {
  let end = hexEnd(task: task, view: line, index: 0, end: length)
  if (end == 0 || end > 15) {
    return -1
  }
  if (end < length) {
    let extension = skipSpaces(task: task, view: line, from: end, to: length)
    if (extension >= length || charAt(view: line, index: extension) != 59) {
      return -1
    }
  }
  return parseHex(task: task, view: line, index: 0, end: end, value: 0)
}

/// Chunked framing lines must end in CRLF (RFC 9112 section 7.1).
function nextChunkLine(task: TaskView, tooLong: CInt): CInt {
  if (nextLine(task: task, scanned: 0, tooLong: tooLong).value == 0) {
    return CInt(value: 0)
  }
  if (lineCrlf(of: task).value == 0) {
    return fail(task: task, code: invalidBodyError(), detail: 3)
  }
  return CInt(value: 1)
}

function readTrailers(task: TaskView): CInt {
  if (nextChunkLine(task: task, tooLong: headerBoundError()).value == 0) {
    return CInt(value: 0)
  }
  let length = lineLength(of: task).value
  if (length == 0) {
    return finishDecoding(task: task)
  }
  if (accountHead(task: task, length: plus(task: task, left: length, right: 2)).value == 0) {
    return CInt(value: 0)
  }
  return readTrailers(task: task)
}

function readChunks(task: TaskView): CInt {
  if (nextChunkLine(task: task, tooLong: invalidBodyError()).value == 0) {
    return CInt(value: 0)
  }
  let size = parseChunkSize(
    task: task,
    line: at(view: io(of: task), index: lineStart(of: task).value),
    length: lineLength(of: task).value,
  )
  if (size < 0) {
    return fail(task: task, code: invalidBodyError(), detail: 1)
  }
  if (size == 0) {
    return readTrailers(task: task)
  }
  if (readFixed(task: task, remaining: size).value == 0
    || nextChunkLine(task: task, tooLong: invalidBodyError()).value == 0) {
    return CInt(value: 0)
  }
  if (lineLength(of: task).value != 0) {
    return fail(task: task, code: invalidBodyError(), detail: 2)
  }
  return readChunks(task: task)
}

/// HEAD, 204 and 304 responses never carry a body (RFC 9112 section 6.3).
function bodyless(task: TaskView): Int {
  let status = responseStatus(of: task).value
  return status == 204 || status == 304 || methodIs(task: task, literal: litHead(of: task)) == 1 ? 1 : 0
}

function readBody(task: TaskView): CInt {
  if (bodyless(task: task) == 1) {
    return CInt(value: 1)
  }
  if (responseChunked(of: task).value != 0) {
    return readChunks(task: task)
  }
  let declared = responseContentLength(of: task).value
  if (declared >= 0) {
    if (readFixed(task: task, remaining: declared).value == 0) {
      return CInt(value: 0)
    }
    return finishDecoding(task: task)
  }
  return readUntilClose(task: task)
}

function attempt(task: TaskView): CInt {
  if (openConnection(task: task).value == 0
    || composeRequest(task: task).value == 0
    || transportWrite(task: task, source: request(of: task), length: requestLength(of: task).value).value == 0
    || startHeadBudget(task: task).value == 0
    || sendRequestBody(task: task).value == 0
    || readFinalHead(task: task).value == 0) {
    return CInt(value: 0)
  }
  if (shouldRedirect(task: task) == 1) {
    if (prepareRedirect(task: task).value == 0) {
      return CInt(value: 0)
    }
    closeConnection(task: task)
    return attempt(task: task)
  }
  // With decoding requested, a body-bearing response in an unsupported
  // content-coding is rejected even when that body is empty.
  if (bodyless(task: task) == 0 && responseEncoding(of: task).value == 2) {
    return fail(task: task, code: unsupportedEncodingError(), detail: 1)
  }
  if (sendResponseHead(task: task).value == 0) {
    return CInt(value: 0)
  }
  return readBody(task: task)
}

function runTransfer(task: TaskView): CInt {
  if (parseInitialTargets(task: task).value == 0 || createTlsContext(task: task).value == 0) {
    return CInt(value: 0)
  }
  return attempt(task: task)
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

function transferWorkerTask(task: TaskView): VoidPointer {
  let completed = runTransfer(task: task)
  if (completed.value == 0 && errorCode(of: task).value == 0) {
    record(task: task, code: pipeError(), detail: 0)
  }
  // The response is complete: report it before the bounded TLS closure.
  let delivered = if (errorCode(of: task).value == 0) {
    produce sendDone(task: task).value
  } else {
    produce 0
  }
  if (delivered == 0 && errorCode(of: task).value == 0) {
    record(task: task, code: pipeError(), detail: 0)
  }
  closeConnection(task: task)
  releaseTlsContext(task: task)
  releaseInflate(task: task)
  // OpenSSL's error queue is thread-local; leave nothing behind on exit.
  clearTlsErrors(task: task)
  // After the done event nothing more may be emitted, whatever teardown saw.
  if (delivered == 0) {
    reportFailure(task: task)
  }
  closeWorkerDescriptors(task: task)
  return nullVoid
}

/// Emits the failure event only at a frame boundary: a frame that was cut
/// short must never be followed by bytes that the reader would take as its
/// remaining payload. The failure write gets its own 100 ms grace slice, so a
/// timeout is still reported after the transfer deadline has passed.
function reportFailure(task: TaskView): void {
  let code = errorCode(of: task).value
  if (code == 0 || code == cancelledError().value || frameOpen(of: task).value != 0) {
    return void
  }
  let now = nowNanoseconds(task: task)
  setGraceDeadline(of: task, to: HostI64(value: plus(task: task, left: now, right: 100000000)))
  setFailureGrace(of: task, to: CInt(value: 1))
  if (sendFailure(task: task).value == 0) {
    return void
  }
  return void
}

function transferWorker(context: VoidPointer): VoidPointer {
  return transferWorkerTask(task: taskView(of: context))
}

/// Whether gzip and deflate response bodies are decoded before delivery.
export type ResponseDecoding =
  | DecodeResponse
  | RawResponse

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
  decoding: ResponseDecoding,
  proxyUrl: String,
  proxyHeaderBlock: String,
  userAgent: String,
  caBundle: String,
)

type TlsSymbols = TlsSymbols(
  tlsClientMethod: DynamicSymbol,
  ctxNew: DynamicSymbol,
  ctxFree: DynamicSymbol,
  ctxCtrl: DynamicSymbol,
  ctxSetVerify: DynamicSymbol,
  ctxLoadLocations: DynamicSymbol,
  ctxDefaultPaths: DynamicSymbol,
  sslNew: DynamicSymbol,
  sslFree: DynamicSymbol,
  sslSetFd: DynamicSymbol,
  sslCtrl: DynamicSymbol,
  sslSet1Host: DynamicSymbol,
  sslGet0Param: DynamicSymbol,
  paramSet1Ip: DynamicSymbol,
  sslConnect: DynamicSymbol,
  sslRead: DynamicSymbol,
  sslWrite: DynamicSymbol,
  sslGetError: DynamicSymbol,
  sslVerifyResult: DynamicSymbol,
  sslPeerCertificate: DynamicSymbol,
  errClear: DynamicSymbol,
  errPeekLast: DynamicSymbol,
  bioFSsl: DynamicSymbol,
  bioNew: DynamicSymbol,
  bioCtrl: DynamicSymbol,
  sslSetBio: DynamicSymbol,
  sslSetHostflags: DynamicSymbol,
  sslShutdown: DynamicSymbol,
)

type ZlibSymbols = ZlibSymbols(
  version: ConstText,
  inflateInit: DynamicSymbol,
  inflate: DynamicSymbol,
  inflateEnd: DynamicSymbol,
  inflateReset: DynamicSymbol,
)

/// zlib is loaded only for transfers that requested response decoding.
type Zlib =
  | ZlibNotRequested
  | ZlibLoaded(library: DynamicLibrary, symbols: ZlibSymbols)

type =Provider = Provider(
  library: DynamicLibrary,
  symbols: TlsSymbols,
  zlib: Zlib,
)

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
type =RunningWorker = RunningWorker(thread: =Thread, resources: =Resources)

/// Every byte the worker touches. `arena` holds all strings, literals and
/// I/O buffers; the remaining storages are typed host objects.
type =Resources = Resources(
  task: =TaskStorage,
  arena: =CharStorage,
  eventKind: =ByteStorage,
  eventWord: =WordStorage,
  arithmetic: =I64Storage,
  pollItems: =PollStorage,
  clockOutput: =TimespecStorage,
  hints: =HintsStorage,
  resolved: =AddressSlotStorage,
  optionValue: =IntStorage,
  optionLength: =SocketLengthStorage,
  zstream: =ZStreamStorage,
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

let zlibCandidates: List<String> = [
  "/usr/lib/libz.1.dylib",
  "libz.1.dylib",
  "libz.dylib",
  "libz.so.1",
  "libz.so",
]

function minimumOpenSslVersion(): Int {
  // OPENSSL_VERSION_NUMBER for 3.0.0: 0x30000000.
  return 805306368
}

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
    return panic("dlclose failed while " + context)
  }
  return void
}

function openFirstLibrary(
  candidates: List<String>,
  missing: String,
): Result<DynamicLibrary, SetupError> {
  return match candidates {
    [] => Err(SetupError(message: missing)),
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
        produce openFirstLibrary(candidates: rest, missing: missing)
      }
    },
  }
}

function symbol(
  library: DynamicLibrary,
  name: String,
  owner: String,
): Result<DynamicSymbol, SetupError> {
  clearLoaderError(unused: 0)
  let found = loadSymbol(library: library, name: *name)
  let error = loaderError()
  return if (found != nullSymbol && error == nullDynamicError) {
    produce Ok(found)
  } else {
    produce Err(SetupError(message: owner + " is missing required symbol " + name))
  }
}

// dlsym on the libssl handle also searches its libcrypto dependency.
function loadTlsSymbols(library: DynamicLibrary): Result<TlsSymbols, SetupError> {
  let owner = "OpenSSL 3 libssl"
  return Ok(TlsSymbols(
    tlsClientMethod: try symbol(library: library, name: "TLS_client_method", owner: owner),
    ctxNew: try symbol(library: library, name: "SSL_CTX_new", owner: owner),
    ctxFree: try symbol(library: library, name: "SSL_CTX_free", owner: owner),
    ctxCtrl: try symbol(library: library, name: "SSL_CTX_ctrl", owner: owner),
    ctxSetVerify: try symbol(library: library, name: "SSL_CTX_set_verify", owner: owner),
    ctxLoadLocations: try symbol(library: library, name: "SSL_CTX_load_verify_locations", owner: owner),
    ctxDefaultPaths: try symbol(library: library, name: "SSL_CTX_set_default_verify_paths", owner: owner),
    sslNew: try symbol(library: library, name: "SSL_new", owner: owner),
    sslFree: try symbol(library: library, name: "SSL_free", owner: owner),
    sslSetFd: try symbol(library: library, name: "SSL_set_fd", owner: owner),
    sslCtrl: try symbol(library: library, name: "SSL_ctrl", owner: owner),
    sslSet1Host: try symbol(library: library, name: "SSL_set1_host", owner: owner),
    sslGet0Param: try symbol(library: library, name: "SSL_get0_param", owner: owner),
    paramSet1Ip: try symbol(library: library, name: "X509_VERIFY_PARAM_set1_ip_asc", owner: owner),
    sslConnect: try symbol(library: library, name: "SSL_connect", owner: owner),
    sslRead: try symbol(library: library, name: "SSL_read", owner: owner),
    sslWrite: try symbol(library: library, name: "SSL_write", owner: owner),
    sslGetError: try symbol(library: library, name: "SSL_get_error", owner: owner),
    sslVerifyResult: try symbol(library: library, name: "SSL_get_verify_result", owner: owner),
    sslPeerCertificate: try symbol(library: library, name: "SSL_get0_peer_certificate", owner: owner),
    errClear: try symbol(library: library, name: "ERR_clear_error", owner: owner),
    errPeekLast: try symbol(library: library, name: "ERR_peek_last_error", owner: owner),
    bioFSsl: try symbol(library: library, name: "BIO_f_ssl", owner: owner),
    bioNew: try symbol(library: library, name: "BIO_new", owner: owner),
    bioCtrl: try symbol(library: library, name: "BIO_ctrl", owner: owner),
    sslSetBio: try symbol(library: library, name: "SSL_set_bio", owner: owner),
    sslSetHostflags: try symbol(library: library, name: "SSL_set_hostflags", owner: owner),
    sslShutdown: try symbol(library: library, name: "SSL_shutdown", owner: owner),
  ))
}

function verifyOpenSsl(library: DynamicLibrary): Result<TlsSymbols, SetupError> {
  let versionSymbol = try symbol(library: library, name: "OpenSSL_version_num", owner: "OpenSSL 3 libssl")
  let =versionFn = unsignedLongFunction(of: versionSymbol)
  let version = callUnsignedLong(fn: *versionFn)
  endUnsignedLong(fn: versionFn)
  if (version.value < minimumOpenSslVersion()) {
    return Err(SetupError(
      message: "POSIX HTTPS requires OpenSSL >= 3.0; the loaded libssl reports version number "
        + inspect(version.value),
    ))
  }
  let symbols = try loadTlsSymbols(library: library)
  // Explicit, idempotent and thread-safe library initialization.
  let initSymbol = try symbol(library: library, name: "OPENSSL_init_ssl", owner: "OpenSSL 3 libssl")
  let =initFn = initSslFunction(of: initSymbol)
  let initialized = callInitSsl(fn: *initFn, options: HostU64(value: 0), settings: nullInitSettings)
  endInitSsl(fn: initFn)
  if (initialized.value != 1) {
    return Err(SetupError(message: "OPENSSL_init_ssl failed"))
  }
  return Ok(symbols)
}

function loadZlibSymbols(library: DynamicLibrary): Result<ZlibSymbols, SetupError> {
  let versionSymbol = try symbol(library: library, name: "zlibVersion", owner: "zlib")
  let inflateInit = try symbol(library: library, name: "inflateInit2_", owner: "zlib")
  let inflate = try symbol(library: library, name: "inflate", owner: "zlib")
  let inflateEnd = try symbol(library: library, name: "inflateEnd", owner: "zlib")
  let inflateReset = try symbol(library: library, name: "inflateReset", owner: "zlib")
  let =versionFn = zlibVersionFunction(of: versionSymbol)
  let version = callZlibVersion(fn: *versionFn)
  endZlibVersion(fn: versionFn)
  if (version == nullConstText) {
    return Err(SetupError(message: "zlibVersion returned NULL"))
  }
  return Ok(ZlibSymbols(
    version: version,
    inflateInit: inflateInit,
    inflate: inflate,
    inflateEnd: inflateEnd,
    inflateReset: inflateReset,
  ))
}

function openZlib(decoding: ResponseDecoding): Result<Zlib, SetupError> {
  if (decoding == RawResponse) {
    return Ok(ZlibNotRequested)
  }
  let library = try openFirstLibrary(
    candidates: zlibCandidates,
    missing: "response decompression requires zlib (libz.so.1 / libz.1.dylib), which is unavailable",
  )
  return match loadZlibSymbols(library: library) {
    Err(error) => {
      closeLibraryOrPanic(library: library, context: "rejecting an incomplete zlib")
      produce Err(error)
    },
    Ok(symbols) => Ok(ZlibLoaded(library: library, symbols: symbols)),
  }
}

function releaseZlib(zlib: Zlib): void {
  return match zlib {
    ZlibNotRequested => void,
    ZlibLoaded(library, _) => closeLibraryOrPanic(library: library, context: "releasing zlib"),
  }
}

function releaseProvider(provider: =Provider): void {
  let Provider(library, _, zlib) = provider
  releaseZlib(zlib: zlib)
  closeLibraryOrPanic(library: library, context: "releasing OpenSSL libssl")
  return void
}

function openProvider(decoding: ResponseDecoding): Result<=Provider, SetupError> {
  let library = try openFirstLibrary(
    candidates: sslCandidates,
    missing: "POSIX HTTPS requires OpenSSL 3 libssl (libssl.so.3 / libssl.3.dylib), which is unavailable",
  )
  return match verifyOpenSsl(library: library) {
    Err(error) => {
      closeLibraryOrPanic(library: library, context: "rejecting an unusable libssl")
      produce Err(error)
    },
    Ok(symbols) => match openZlib(decoding: decoding) {
      Err(error) => {
        closeLibraryOrPanic(library: library, context: "rejecting a transfer without zlib")
        produce Err(error)
      },
      Ok(zlib) => Ok(Provider(library: library, symbols: symbols, zlib: zlib)),
    },
  }
}

function releaseResources(resources: =Resources): String {
  let Resources(
    =task,
    =arena,
    =eventKind,
    =eventWord,
    =arithmetic,
    =pollItems,
    =clockOutput,
    =hints,
    =resolved,
    =optionValue,
    =optionLength,
    =zstream,
  ) = resources
  let bodyCloseCode = storedBodyCloseError(of: *task).value
  let eventCloseCode = storedEventCloseError(of: *task).value
  let cancelCloseCode = storedCancelCloseError(of: *task).value
  endTaskStorage(of: task)
  endChars(of: arena)
  endBytes(of: eventKind)
  endWord(of: eventWord)
  endI64(of: arithmetic)
  endPollStorage(of: pollItems)
  endTimespec(of: clockOutput)
  endHints(of: hints)
  endAddressSlot(of: resolved)
  endInt(of: optionValue)
  endSocketLength(of: optionLength)
  endZStream(of: zstream)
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

/// True when an LF-separated header block has a line whose field name is
/// `name` (lowercase). Field names never contain whitespace or LF, and the
/// worker rejects whitespace before a colon, so a line-start match is exact.
function headerBlockNames(block: String, name: String): CInt {
  return CInt(value: string.contains(
    of: "\n" + string.toLowerCase(of: block),
    substring: "\n" + name + ":",
  ) ? 1 : 0)
}

/// HTTP framing and routing headers belong to the transfer kernel.
function ownedHeader(block: String): CInt {
  return CInt(value: headerBlockNames(block: block, name: "host").value != 0
    || headerBlockNames(block: block, name: "content-length").value != 0
    || headerBlockNames(block: block, name: "transfer-encoding").value != 0
    || headerBlockNames(block: block, name: "connection").value != 0 ? 1 : 0)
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
  if (methodBytes < 1 || methodBytes > 32 || urlBytes < 1 || urlBytes > urlLimit()
    || headerBytes > 65536 || proxyUrlBytes > urlLimit() || proxyHeaderBytes > 65536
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
  if (string.contains(of: method, substring: " ") || string.contains(of: method, substring: "\t")) {
    return Some("native transfer method must not contain whitespace")
  }
  if (ownedHeader(block: headerBlock).value != 0 || ownedHeader(block: proxyHeaderBlock).value != 0) {
    return Some("native transfer headers must not set Host, Content-Length, Transfer-Encoding, or Connection; the transfer kernel owns HTTP/1.1 framing")
  }
  return None
}

function advance(offset: Int, size: Int): Int {
  return match offset + size {
    Ok(value) => value,
    Err(_) => panic("HTTP worker arena size overflow"),
  }
}

function textRegion(offset: Int, text: String): Int {
  return advance(offset: advance(offset: offset, size: string.utf8ByteLength(of: text)), size: 1)
}

/// Copies `text` plus its NUL terminator into the arena at `offset`.
function placeText(base: CharView, offset: Int, limit: Int, text: String): void {
  let length = string.utf8ByteLength(of: text)
  if (offset < 0 || textRegion(offset: offset, text: text) > limit) {
    return panic("HTTP worker arena layout exceeded its capacity")
  }
  let destination = at(view: base, index: offset)
  let copied = copyStringToChars(
    destination: destination,
    source: *text,
    length: HostSize(value: length),
  )
  if (copied != destination) {
    return panic("memcpy returned a different HTTP string address")
  }
  putChar(view: base, index: advance(offset: offset, size: length), code: 0)
  return void
}

/// Place one literal and return the offset where the next one starts.
function placeLiteral(base: CharView, offset: Int, limit: Int, text: String): Int {
  placeText(base: base, offset: offset, limit: limit, text: text)
  return textRegion(offset: offset, text: text)
}

function literalBytes(): Int {
  return 375
}

function makeResources(
  config: Config,
  symbols: TlsSymbols,
  zlib: Zlib,
  bodyDescriptor: RawDescriptor,
  eventDescriptor: RawDescriptor,
  cancelDescriptor: RawDescriptor,
  deadline: Int,
): Result<=RunningWorker, SetupError> {
  let Config(
    method,
    url,
    headerBlock,
    contentLength,
    _,
    maximumRequestBytes,
    maximumResponseBytes,
    maximumResponseHeaderBytes,
    maximumRedirects,
    decoding,
    proxyUrl,
    proxyHeaderBlock,
    userAgent,
    caBundle,
  ) = config
  let requestCapacityBytes = advance(
    offset: advance(offset: 12288, size: string.utf8ByteLength(of: userAgent)),
    size: advance(
      offset: advance(offset: string.utf8ByteLength(of: headerBlock), size: string.utf8ByteLength(of: headerBlock)),
      size: advance(offset: string.utf8ByteLength(of: proxyHeaderBlock), size: string.utf8ByteLength(of: proxyHeaderBlock)),
    ),
  )
  // Arena layout: caller strings, literals, then fixed worker buffers.
  let methodAt = 0
  let urlAt = textRegion(offset: methodAt, text: method)
  let proxyUrlAt = textRegion(offset: urlAt, text: url)
  let userAgentAt = textRegion(offset: proxyUrlAt, text: proxyUrl)
  let caBundleAt = textRegion(offset: userAgentAt, text: userAgent)
  let headerBlockAt = textRegion(offset: caBundleAt, text: caBundle)
  let proxyHeaderBlockAt = textRegion(offset: headerBlockAt, text: headerBlock)
  let literalStart = textRegion(offset: proxyHeaderBlockAt, text: proxyHeaderBlock)
  let originHostAt = advance(offset: literalStart, size: literalBytes())
  let previousHostAt = advance(offset: originHostAt, size: hostBytes())
  let proxyHostAt = advance(offset: previousHostAt, size: hostBytes())
  let targetAt = advance(offset: proxyHostAt, size: hostBytes())
  let scratchAt = advance(offset: targetAt, size: targetBytes())
  let requestAt = advance(offset: scratchAt, size: scratchBytes())
  let ioAt = advance(offset: requestAt, size: requestCapacityBytes)
  let uploadAt = advance(offset: ioAt, size: advance(offset: ioBytes(), size: 1))
  let inflatedAt = advance(offset: uploadAt, size: advance(offset: uploadChunkBytes(), size: 9))
  let responseHeadersAt = advance(offset: inflatedAt, size: inflateBytes())
  let numberAt = advance(offset: responseHeadersAt, size: advance(offset: maximumResponseHeaderBytes, size: 1))
  let addressAt = advance(offset: numberAt, size: numberBytes())
  let bodyReplayAt = advance(offset: addressAt, size: addressBytesCapacity())
  // Only a body of known length that a redirect may ask for again is kept.
  let bodyReplayBytes = if (maximumRedirects > 0 && contentLength > 0) {
    produce contentLength
  } else {
    produce 0
  }
  let arenaCapacity = advance(offset: bodyReplayAt, size: bodyReplayBytes)

  let =arena = makeChars(capacity: arenaCapacity)
  let arenaPointer = charsPointer(of: *arena)
  let arenaBase = charView(of: arenaPointer)
  placeText(base: arenaBase, offset: methodAt, limit: arenaCapacity, text: method)
  placeText(base: arenaBase, offset: urlAt, limit: arenaCapacity, text: url)
  placeText(base: arenaBase, offset: proxyUrlAt, limit: arenaCapacity, text: proxyUrl)
  placeText(base: arenaBase, offset: userAgentAt, limit: arenaCapacity, text: userAgent)
  placeText(base: arenaBase, offset: caBundleAt, limit: arenaCapacity, text: caBundle)
  placeText(base: arenaBase, offset: headerBlockAt, limit: arenaCapacity, text: headerBlock)
  placeText(base: arenaBase, offset: proxyHeaderBlockAt, limit: arenaCapacity, text: proxyHeaderBlock)

  let =eventKind = makeBytes(capacity: 1)
  let =eventWord = makeWord()
  let =arithmetic = makeI64()
  let =pollItems = makePollStorage()
  let =clockOutput = makeTimespec()
  let =hints = makeHints()
  let =resolved = makeAddressSlot()
  let =optionValue = makeInt()
  let =optionLength = makeSocketLength()
  let =zstream = makeZStream()
  let =task = makeTaskStorage()

  let hintsView = hintsAddress(of: *hints)
  setHintFamily(of: hintsView, to: anyFamily)
  setHintSocketType(of: hintsView, to: streamSocket)
  setHintFlags(of: hintsView, to: numericService)

  let literalEnd0 = placeLiteral(base: arenaBase, offset: literalStart, limit: arenaCapacity, text: " HTTP/1.1\u{D}\n")
  initLitHttpVersion(of: *task, to: at(view: arenaBase, index: literalStart))
  let literalEnd1 = placeLiteral(base: arenaBase, offset: literalEnd0, limit: arenaCapacity, text: "HTTP/1.")
  initLitStatusPrefix(of: *task, to: at(view: arenaBase, index: literalEnd0))
  let literalEnd2 = placeLiteral(base: arenaBase, offset: literalEnd1, limit: arenaCapacity, text: "\u{D}\n")
  initLitCrlf(of: *task, to: at(view: arenaBase, index: literalEnd1))
  let literalEnd3 = placeLiteral(base: arenaBase, offset: literalEnd2, limit: arenaCapacity, text: "Host: ")
  initLitHostLine(of: *task, to: at(view: arenaBase, index: literalEnd2))
  let literalEnd4 = placeLiteral(base: arenaBase, offset: literalEnd3, limit: arenaCapacity, text: "User-Agent: ")
  initLitUserAgentLine(of: *task, to: at(view: arenaBase, index: literalEnd3))
  let literalEnd5 = placeLiteral(base: arenaBase, offset: literalEnd4, limit: arenaCapacity, text: "Accept-Encoding: gzip, deflate\u{D}\n")
  initLitAcceptEncodingLine(of: *task, to: at(view: arenaBase, index: literalEnd4))
  let literalEnd6 = placeLiteral(base: arenaBase, offset: literalEnd5, limit: arenaCapacity, text: "Content-Length: ")
  initLitContentLengthLine(of: *task, to: at(view: arenaBase, index: literalEnd5))
  let literalEnd7 = placeLiteral(base: arenaBase, offset: literalEnd6, limit: arenaCapacity, text: "Transfer-Encoding: chunked\u{D}\n")
  initLitChunkedLine(of: *task, to: at(view: arenaBase, index: literalEnd6))
  let literalEnd8 = placeLiteral(base: arenaBase, offset: literalEnd7, limit: arenaCapacity, text: "Connection: close\u{D}\n\u{D}\n")
  initLitConnectionClose(of: *task, to: at(view: arenaBase, index: literalEnd7))
  let literalEnd9 = placeLiteral(base: arenaBase, offset: literalEnd8, limit: arenaCapacity, text: "CONNECT ")
  initLitConnect(of: *task, to: at(view: arenaBase, index: literalEnd8))
  let literalEnd10 = placeLiteral(base: arenaBase, offset: literalEnd9, limit: arenaCapacity, text: "GET")
  initLitGet(of: *task, to: at(view: arenaBase, index: literalEnd9))
  let literalEnd11 = placeLiteral(base: arenaBase, offset: literalEnd10, limit: arenaCapacity, text: "HEAD")
  initLitHead(of: *task, to: at(view: arenaBase, index: literalEnd10))
  let literalEnd12 = placeLiteral(base: arenaBase, offset: literalEnd11, limit: arenaCapacity, text: "POST")
  initLitPost(of: *task, to: at(view: arenaBase, index: literalEnd11))
  let literalEnd13 = placeLiteral(base: arenaBase, offset: literalEnd12, limit: arenaCapacity, text: "PUT")
  initLitPut(of: *task, to: at(view: arenaBase, index: literalEnd12))
  let literalEnd14 = placeLiteral(base: arenaBase, offset: literalEnd13, limit: arenaCapacity, text: "PATCH")
  initLitPatch(of: *task, to: at(view: arenaBase, index: literalEnd13))
  let literalEnd15 = placeLiteral(base: arenaBase, offset: literalEnd14, limit: arenaCapacity, text: "https://")
  initLitHttpsScheme(of: *task, to: at(view: arenaBase, index: literalEnd14))
  let literalEnd16 = placeLiteral(base: arenaBase, offset: literalEnd15, limit: arenaCapacity, text: "https")
  initLitHttpsName(of: *task, to: at(view: arenaBase, index: literalEnd15))
  let literalEnd17 = placeLiteral(base: arenaBase, offset: literalEnd16, limit: arenaCapacity, text: "http")
  initLitHttpName(of: *task, to: at(view: arenaBase, index: literalEnd16))
  let literalEnd18 = placeLiteral(base: arenaBase, offset: literalEnd17, limit: arenaCapacity, text: "content-length")
  initLitContentLength(of: *task, to: at(view: arenaBase, index: literalEnd17))
  let literalEnd19 = placeLiteral(base: arenaBase, offset: literalEnd18, limit: arenaCapacity, text: "transfer-encoding")
  initLitTransferEncoding(of: *task, to: at(view: arenaBase, index: literalEnd18))
  let literalEnd20 = placeLiteral(base: arenaBase, offset: literalEnd19, limit: arenaCapacity, text: "location")
  initLitLocation(of: *task, to: at(view: arenaBase, index: literalEnd19))
  let literalEnd21 = placeLiteral(base: arenaBase, offset: literalEnd20, limit: arenaCapacity, text: "content-encoding")
  initLitContentEncoding(of: *task, to: at(view: arenaBase, index: literalEnd20))
  let literalEnd22 = placeLiteral(base: arenaBase, offset: literalEnd21, limit: arenaCapacity, text: "authorization")
  initLitAuthorization(of: *task, to: at(view: arenaBase, index: literalEnd21))
  let literalEnd23 = placeLiteral(base: arenaBase, offset: literalEnd22, limit: arenaCapacity, text: "cookie")
  initLitCookie(of: *task, to: at(view: arenaBase, index: literalEnd22))
  let literalEnd24 = placeLiteral(base: arenaBase, offset: literalEnd23, limit: arenaCapacity, text: "proxy-authorization")
  initLitProxyAuthorization(of: *task, to: at(view: arenaBase, index: literalEnd23))
  let literalEnd25 = placeLiteral(base: arenaBase, offset: literalEnd24, limit: arenaCapacity, text: "chunked")
  initLitChunked(of: *task, to: at(view: arenaBase, index: literalEnd24))
  let literalEnd26 = placeLiteral(base: arenaBase, offset: literalEnd25, limit: arenaCapacity, text: "gzip")
  initLitGzip(of: *task, to: at(view: arenaBase, index: literalEnd25))
  let literalEnd27 = placeLiteral(base: arenaBase, offset: literalEnd26, limit: arenaCapacity, text: "x-gzip")
  initLitXGzip(of: *task, to: at(view: arenaBase, index: literalEnd26))
  let literalEnd28 = placeLiteral(base: arenaBase, offset: literalEnd27, limit: arenaCapacity, text: "deflate")
  initLitDeflate(of: *task, to: at(view: arenaBase, index: literalEnd27))
  let literalEnd29 = placeLiteral(base: arenaBase, offset: literalEnd28, limit: arenaCapacity, text: "identity")
  initLitIdentity(of: *task, to: at(view: arenaBase, index: literalEnd28))
  let literalEnd30 = placeLiteral(base: arenaBase, offset: literalEnd29, limit: arenaCapacity, text: "%04llx")
  initLitHexFormat(of: *task, to: at(view: arenaBase, index: literalEnd29))
  let literalEnd31 = placeLiteral(base: arenaBase, offset: literalEnd30, limit: arenaCapacity, text: "%lld")
  initLitDecimalFormat(of: *task, to: at(view: arenaBase, index: literalEnd30))
  let literalEnd32 = placeLiteral(base: arenaBase, offset: literalEnd31, limit: arenaCapacity, text: "0\u{D}\n\u{D}\n")
  initLitLastChunk(of: *task, to: at(view: arenaBase, index: literalEnd31))
  let literalEnd33 = placeLiteral(base: arenaBase, offset: literalEnd32, limit: arenaCapacity, text: "/")
  initLitSlash(of: *task, to: at(view: arenaBase, index: literalEnd32))
  let literalEnd34 = placeLiteral(base: arenaBase, offset: literalEnd33, limit: arenaCapacity, text: "digest")
  initLitDigest(of: *task, to: at(view: arenaBase, index: literalEnd33))
  let literalEnd35 = placeLiteral(base: arenaBase, offset: literalEnd34, limit: arenaCapacity, text: "last-modified")
  initLitLastModified(of: *task, to: at(view: arenaBase, index: literalEnd34))
  // literalEnd35 is the end of the literal region (literalBytes() = 375).
  if (literalEnd35 != originHostAt) {
    endChars(of: arena)
    endBytes(of: eventKind)
    endWord(of: eventWord)
    endI64(of: arithmetic)
    endPollStorage(of: pollItems)
    endTimespec(of: clockOutput)
    endHints(of: hints)
    endAddressSlot(of: resolved)
    endInt(of: optionValue)
    endSocketLength(of: optionLength)
    endZStream(of: zstream)
    endTaskStorage(of: task)
    return panic("HTTP worker literal layout disagrees with literalBytes()")
  }

  let TlsSymbols(
    tlsClientMethod, ctxNew, ctxFree, ctxCtrl, ctxSetVerify, ctxLoadLocations, ctxDefaultPaths,
    sslNew, sslFree, sslSetFd, sslCtrl, sslSet1Host, sslGet0Param, paramSet1Ip, sslConnect,
    sslRead, sslWrite, sslGetError, sslVerifyResult, sslPeerCertificate, errClear, errPeekLast,
    bioFSsl, bioNew, bioCtrl, sslSetBio, sslSetHostflags, sslShutdown,
  ) = symbols
  initBodyDescriptor(of: *task, to: bodyDescriptor)
  initEventDescriptor(of: *task, to: eventDescriptor)
  initCancelDescriptor(of: *task, to: cancelDescriptor)
  initSocketDescriptor(of: *task, to: CInt(value: -1))
  initSymTlsClientMethod(of: *task, to: tlsClientMethod)
  initSymCtxNew(of: *task, to: ctxNew)
  initSymCtxFree(of: *task, to: ctxFree)
  initSymCtxCtrl(of: *task, to: ctxCtrl)
  initSymCtxSetVerify(of: *task, to: ctxSetVerify)
  initSymCtxLoadLocations(of: *task, to: ctxLoadLocations)
  initSymCtxDefaultPaths(of: *task, to: ctxDefaultPaths)
  initSymSslNew(of: *task, to: sslNew)
  initSymSslFree(of: *task, to: sslFree)
  initSymSslSetFd(of: *task, to: sslSetFd)
  initSymSslCtrl(of: *task, to: sslCtrl)
  initSymSslSet1Host(of: *task, to: sslSet1Host)
  initSymSslGet0Param(of: *task, to: sslGet0Param)
  initSymParamSet1Ip(of: *task, to: paramSet1Ip)
  initSymSslConnect(of: *task, to: sslConnect)
  initSymSslRead(of: *task, to: sslRead)
  initSymSslWrite(of: *task, to: sslWrite)
  initSymSslGetError(of: *task, to: sslGetError)
  initSymSslVerifyResult(of: *task, to: sslVerifyResult)
  initSymSslPeerCertificate(of: *task, to: sslPeerCertificate)
  initSymErrClear(of: *task, to: errClear)
  initSymErrPeekLast(of: *task, to: errPeekLast)
  initSymBioFSsl(of: *task, to: bioFSsl)
  initSymBioNew(of: *task, to: bioNew)
  initSymBioCtrl(of: *task, to: bioCtrl)
  initSymSslSetBio(of: *task, to: sslSetBio)
  initSymSslSetHostflags(of: *task, to: sslSetHostflags)
  initSymSslShutdown(of: *task, to: sslShutdown)
  match zlib {
    ZlibNotRequested => {
      initSymInflateInit(of: *task, to: nullSymbol)
      initSymInflateStep(of: *task, to: nullSymbol)
      initSymInflateEnd(of: *task, to: nullSymbol)
      initSymInflateReset(of: *task, to: nullSymbol)
      initZlibVersion(of: *task, to: nullConstText)
    },
    ZlibLoaded(_, ZlibSymbols(version, inflateInit, inflate, inflateEnd, inflateReset)) => {
      initSymInflateInit(of: *task, to: inflateInit)
      initSymInflateStep(of: *task, to: inflate)
      initSymInflateEnd(of: *task, to: inflateEnd)
      initSymInflateReset(of: *task, to: inflateReset)
      initZlibVersion(of: *task, to: version)
    },
  }
  initZstream(of: *task, to: zStreamAddress(of: *zstream))
  initMethod(of: *task, to: at(view: arenaBase, index: methodAt))
  initMethodLength(of: *task, to: HostSize(value: string.utf8ByteLength(of: method)))
  initUrl(of: *task, to: at(view: arenaBase, index: urlAt))
  initUrlLength(of: *task, to: HostSize(value: string.utf8ByteLength(of: url)))
  initProxyUrl(of: *task, to: at(view: arenaBase, index: proxyUrlAt))
  initProxyUrlLength(of: *task, to: HostSize(value: string.utf8ByteLength(of: proxyUrl)))
  initUserAgent(of: *task, to: at(view: arenaBase, index: userAgentAt))
  initCaBundle(of: *task, to: at(view: arenaBase, index: caBundleAt))
  initHeaderBlock(of: *task, to: at(view: arenaBase, index: headerBlockAt))
  initProxyHeaderBlock(of: *task, to: at(view: arenaBase, index: proxyHeaderBlockAt))
  initCustomUserAgent(of: *task, to: headerBlockNames(block: headerBlock, name: "user-agent"))
  initCustomAcceptEncoding(of: *task, to: headerBlockNames(block: headerBlock, name: "accept-encoding"))
  initCustomProxyUserAgent(of: *task, to: headerBlockNames(block: proxyHeaderBlock, name: "user-agent"))
  initDecompressResponse(of: *task, to: CInt(value: decoding == DecodeResponse ? 1 : 0))
  initContentLength(of: *task, to: HostI64(value: contentLength))
  initDeadlineNanoseconds(of: *task, to: HostI64(value: deadline))
  initMaximumRequestBytes(of: *task, to: HostSize(value: maximumRequestBytes))
  initMaximumResponseBytes(of: *task, to: HostSize(value: maximumResponseBytes))
  initMaximumResponseHeaderBytes(of: *task, to: HostSize(value: maximumResponseHeaderBytes))
  initMaximumRedirects(of: *task, to: CLong(value: maximumRedirects))
  initRequestCapacity(of: *task, to: HostSize(value: requestCapacityBytes))
  initSendBody(of: *task, to: CInt(value: 1))
  initOriginHost(of: *task, to: at(view: arenaBase, index: originHostAt))
  initPreviousHost(of: *task, to: at(view: arenaBase, index: previousHostAt))
  initProxyHost(of: *task, to: at(view: arenaBase, index: proxyHostAt))
  initTarget(of: *task, to: at(view: arenaBase, index: targetAt))
  initScratch(of: *task, to: at(view: arenaBase, index: scratchAt))
  initRequest(of: *task, to: at(view: arenaBase, index: requestAt))
  initIo(of: *task, to: at(view: arenaBase, index: ioAt))
  // The same arena memory typed as zlib's `Bytef *` for the decoder.
  let arenaBytes = byteView(of: arenaPointer)
  initIoOctets(of: *task, to: byteOffset(of: arenaBytes, by: HostSize(value: ioAt)))
  initInflatedOctets(of: *task, to: byteOffset(of: arenaBytes, by: HostSize(value: inflatedAt)))
  initUpload(of: *task, to: at(view: arenaBase, index: uploadAt))
  initInflated(of: *task, to: at(view: arenaBase, index: inflatedAt))
  initResponseHeaders(of: *task, to: at(view: arenaBase, index: responseHeadersAt))
  initNumberText(of: *task, to: at(view: arenaBase, index: numberAt))
  initAddressBytes(of: *task, to: at(view: arenaBase, index: addressAt))
  initBodyReplay(of: *task, to: if (bodyReplayBytes > 0) {
    produce at(view: arenaBase, index: bodyReplayAt)
  } else {
    produce nullChar
  })
  initEventKind(of: *task, to: bytesAddress(of: *eventKind))
  initEventWord(of: *task, to: wordAddress(of: *eventWord))
  initArithmetic(of: *task, to: i64Address(of: *arithmetic))
  initPollItems(of: *task, to: pollAddress(of: *pollItems))
  initClockOutput(of: *task, to: timespecAddress(of: *clockOutput))
  initHints(of: *task, to: hintsView)
  initResolved(of: *task, to: addressSlotAddress(of: *resolved))
  initOptionValue(of: *task, to: intAddress(of: *optionValue))
  initOptionLength(of: *task, to: socketLengthAddress(of: *optionLength))

  // Observe the task address while its unique storage authority is local,
  // then move that authority into Resources before publishing it to pthread.
  // The only operation which can reclaim Resources is a successful join.
  let context = taskAddress(of: *task)
  let =resources = Resources(
    task: task,
    arena: arena,
    eventKind: eventKind,
    eventWord: eventWord,
    arithmetic: arithmetic,
    pollItems: pollItems,
    clockOutput: clockOutput,
    hints: hints,
    resolved: resolved,
    optionValue: optionValue,
    optionLength: optionLength,
    zstream: zstream,
  )
  return match blockBrokenPipeForChild(unused: 0) {
    Err(error) => {
      let resourceError = releaseResources(resources: resources)
      produce Err(SetupError(message: cleanupMessage(
        first: error.message,
        second: resourceError,
      )))
    },
    Ok(=maskGuard) => {
      // The worker inherits SIGPIPE blocked, so socket writes to a closed
      // peer surface as EPIPE instead of terminating the process.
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
  return match openProvider(decoding: config.decoding) {
    Err(error) => KernelStartFailed(message: error.message),
    Ok(=provider) => match makeTransferPipes(unused: 0) {
      Err(error) => {
        releaseProvider(provider: provider)
        produce KernelStartFailed(message: error.message)
      },
      Ok(=pipes) => startWithPipes(
        config: config,
        deadline: deadline,
        provider: provider,
        pipes: pipes,
      ),
    },
  }
}

function startWithPipes(
  config: Config,
  deadline: Int,
  provider: =Provider,
  pipes: =TransferPipes,
): =Start {
  let Provider(library, symbols, zlib) = provider
  let TransferPipes(=bodyPipe, =eventPipe, =cancelPipe) = pipes
  let RawPipe(bodyRead, bodyWrite) = bodyPipe
  let RawPipe(eventRead, eventWrite) = eventPipe
  let RawPipe(cancelRead, cancelWrite) = cancelPipe
  return match makeResources(
    config: config,
    symbols: symbols,
    zlib: zlib,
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
      releaseProvider(provider: Provider(library: library, symbols: symbols, zlib: zlib))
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
          provider: Provider(library: library, symbols: symbols, zlib: zlib),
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
    Ok(code) => match bytes.readI32Be(of: payload, at: 4) {
      Err(_) => "invalid native transfer failure detail",
      Ok(detail) => failureMessageWithDetail(code: code, detail: detail),
    },
  }
}

function errnoSuffix(detail: Int): String {
  return if (detail == 0) { produce "" } else { produce " (errno " + inspect(detail) + ")" }
}

function openSslError(detail: Int): String {
  // ERR_SYSTEM_FLAG (bit 31) marks a packed errno.
  if (detail < 0) {
    return match detail + 2147483648 {
      Ok(code) => "system errno " + inspect(code),
      Err(_) => "OpenSSL error " + inspect(detail),
    }
  }
  if (detail == 0) {
    return "no OpenSSL error queued"
  }
  return match detail / 8388608 {
    Err(_) => "OpenSSL error " + inspect(detail),
    Ok(library) => match detail % 8388608 {
      Err(_) => "OpenSSL error " + inspect(detail),
      Ok(reason) => "OpenSSL library " + inspect(library) + " reason " + inspect(reason),
    },
  }
}

function x509Reason(detail: Int): String {
  let reason = match detail {
    0 => "the server presented no certificate",
    2 => "unable to get issuer certificate",
    9 => "certificate is not yet valid",
    10 => "certificate has expired",
    18 => "self-signed certificate",
    19 => "self-signed certificate in certificate chain",
    20 => "unable to get local issuer certificate",
    21 => "unable to verify the first certificate",
    23 => "certificate revoked",
    26 => "unsupported certificate purpose",
    62 => "hostname mismatch",
    64 => "IP address mismatch",
    _ => "verification error",
  }
  return reason + "; X509 verify code " + inspect(detail)
}

function tlsSetupStep(detail: Int): String {
  return match detail {
    1 => "TLS_client_method returned NULL",
    2 => "SSL_CTX_new failed",
    3 => "setting minimum protocol TLS 1.2 failed",
    4 => "loading the configured CA bundle failed",
    5 => "loading the default trust store failed",
    6 => "SSL_new failed",
    7 => "setting SNI failed",
    8 => "setting the expected hostname failed",
    9 => "setting the expected IP address failed",
    10 => "SSL_set_fd failed",
    11 => "BIO_new(BIO_f_ssl()) failed",
    12 => "linking the proxy TLS tunnel failed",
    _ => "unknown step " + inspect(detail),
  }
}

function redirectReason(detail: Int): String {
  return match detail {
    1 => "empty Location header",
    2 => "HTTPS-to-HTTP downgrade is not allowed",
    3 => "Location must be an https:// URL or a relative reference",
    4 => "resolved Location exceeds 8192 bytes",
    5 => "the redirect requires replaying a streamed request body",
    _ => "unknown reason " + inspect(detail),
  }
}

function zlibReason(detail: Int): String {
  return match detail {
    1000 => "compressed body ended before the end of its stream",
    1001 => "data followed the end of the compressed stream",
    _ => "zlib code " + inspect(detail),
  }
}

function failureMessageWithDetail(code: Int, detail: Int): String {
  return match code {
    1 => "native transfer was cancelled",
    2 => "native transfer timed out",
    3 => "native transfer pipe operation failed" + errnoSuffix(detail: detail),
    4 => "request body ended before its declared length",
    5 => "request body exceeded its configured transfer bound",
    6 => "response body exceeded its configured transfer bound",
    7 => "response headers exceeded their configured transfer bound",
    8 => "upstream emitted an invalid response head (reason " + inspect(detail) + ")",
    9 => "upstream emitted invalid chunked framing (reason " + inspect(detail) + ")",
    10 => if (detail == 2) {
      produce "upstream closed TLS without close_notify, so the connection-delimited body may be truncated"
    } else {
      produce "upstream closed the connection before the response completed"
    },
    11 => "native transfer arithmetic overflowed",
    12 => "DNS resolution failed (getaddrinfo code " + inspect(detail) + ")",
    13 => "TCP connect failed" + errnoSuffix(detail: detail),
    14 => "TLS setup failed: " + tlsSetupStep(detail: detail),
    15 => "TLS handshake failed (" + openSslError(detail: detail) + ")",
    16 => "TLS certificate verification failed (" + x509Reason(detail: detail) + ")",
    17 => "TLS I/O failed (SSL_get_error " + inspect(detail) + ")",
    18 => "socket I/O failed" + errnoSuffix(detail: detail),
    19 => "redirect rejected: " + redirectReason(detail: detail),
    20 => "too many redirects (maximum " + inspect(detail) + ")",
    21 => if (detail == 1) {
      produce "CONNECT proxy sent data before the origin TLS handshake"
    } else {
      produce "CONNECT proxy rejected the tunnel with status " + inspect(detail)
    },
    22 => "response decompression failed (" + zlibReason(detail: detail) + ")",
    23 => if (detail == 2) {
      produce "upstream used an unsupported Transfer-Encoding (only chunked is supported)"
    } else {
      produce "upstream used an unsupported Content-Encoding (gzip, x-gzip, deflate and identity are supported)"
    },
    24 => match detail {
      2 => "invalid CONNECT proxy URL",
      3 => "invalid redirect target URL",
      _ => "invalid request URL",
    },
    25 => if (detail == 1) {
      produce "request header lines must be `name: value` with a whitespace-free name"
    } else {
      produce "request head exceeded its native buffer"
    },
    _ => "native transfer failed with unknown code " + inspect(code),
  }
}
