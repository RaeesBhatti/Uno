// The RFC 9110 and RFC 9112 rules that uno:http/client_protocol keeps, and with
// it the pooled client in posix:net/http_client, which asks that module for
// every framing, reuse and retry decision.
//
// A law about one header line starts from `earlier`, the folded state of any
// lines before it, and ends with `after`, any lines behind it, so it holds
// wherever the line stands.
//
// Two things are outside these laws and are covered by
// tests/build_programs/http_client_spec_conformance.uno: reading events from
// the wire, and the redirects that the TLS worker behind `http_client.start`
// follows by its own code.

import { type List } from "uno:core"
import "uno:list" as list
import "uno:http/client_protocol" as protocol
import "uno:http/client_protocol.laws" as lemmas
import {
  type HttpMethod,
  type HttpVersion,
  type StatusClass,
  type LengthKind,
  type TransferCoding,
  type HeaderEvent,
  type RejectReason,
  type PoolReuse,
  type HeaderFold,
  type BodyFraming,
  type UploadProgress,
  type TransportState,
  type FailurePoint,
  type RetryBudget,
  type OriginMatch,
  type RedirectBudget,
  type ExchangePhase,
  type ExchangeEvent,
  MethodGet,
  MethodHead,
  MethodPost,
  MethodPut,
  MethodPatch,
  MethodDelete,
  MethodOptions,
  MethodConnect,
  Http10,
  Http11,
  Interim100,
  SwitchingProtocols101,
  OtherInterim1xx,
  Success2xx,
  NoContent204,
  NotModified304,
  Redirect301,
  Redirect302,
  Redirect303,
  Redirect307,
  Redirect308,
  LengthPositive,
  CodingOther,
  ConnClose,
  ConnOther,
  SeenValidContentLength,
  SeenConflictingContentLength,
  SeenInvalidContentLength,
  SeenTransferEncoding,
  SeenConnection,
  Reusable,
  MustClose,
  HeadersRejected,
  NoBody,
  CloseDelimited,
  InterimResponse,
  FinalResponse,
  RejectedResponse,
  UploadIncomplete,
  TransportDirty,
  DuringResponse,
  BudgetExhausted,
  NoRetry,
  CrossOrigin,
  HopsRemaining,
  KeepBody,
  DropBody,
  FollowRedirect,
  SendingBody,
  AwaitingHead,
  ReadingFixedBody,
  ReadingChunkHeader,
  ReadingChunkData,
  ReadingTrailers,
  ExchangeDone,
  ExchangeFailed,
  HeadReceived,
  ZeroChunkHeader,
  TrailersComplete,
  UnexpectedBytes,
  TransportClosed,
  HeadRefused,
  ExpectsNoBody,
  CredentialsWithheld,
} from "uno:http/client_protocol"

// ── RFC 9112 sections 5 and 6: header fields that must be refused ─────────────

/// The first rejected header line decides the response.
export law firstRejectionDecides(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  after: List<HeaderEvent>,
  reason: RejectReason,
):
  protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(headers: after, state: HeadersRejected(reason: reason)),
  )
  == RejectedResponse(reason: reason)

/// Content-Length and Transfer-Encoding in one response are refused (section
/// 6.3), whatever stands before, between and after them.
export law contentLengthThenTransferEncodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  kind: LengthKind,
  coding: TransferCoding,
  middle: List<HeaderEvent>,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenValidContentLength(kind: kind), onto: middle),
        state: earlier,
      ),
    ),
  ))
  == HeadRefused

/// The same in the other order.
export law transferEncodingThenContentLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  coding: TransferCoding,
  kind: LengthKind,
  middle: List<HeaderEvent>,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenValidContentLength(kind: kind), onto: after),
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: middle),
        state: earlier,
      ),
    ),
  ))
  == HeadRefused

/// A second Transfer-Encoding line is refused.
export law repeatedTransferEncodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  first: TransferCoding,
  second: TransferCoding,
  middle: List<HeaderEvent>,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: second), onto: after),
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenTransferEncoding(coding: first), onto: middle),
        state: earlier,
      ),
    ),
  ))
  == HeadRefused

/// A transfer coding other than chunked is refused wherever it appears.
export law unsupportedTransferEncodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: CodingOther), onto: after),
      state: earlier,
    ),
  ))
  == HeadRefused

/// So is a Content-Length that differs from an earlier one (section 6.3).
export law conflictingContentLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenConflictingContentLength, onto: after),
      state: earlier,
    ),
  ))
  == HeadRefused

/// So is a Content-Length that is not a number.
export law invalidContentLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenInvalidContentLength, onto: after),
      state: earlier,
    ),
  ))
  == HeadRefused

/// HTTP/1.0 has no transfer codings (section 6.1).
export law http10TransferEncodingRefused(
  method: HttpMethod,
  status: StatusClass,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: Http10,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: earlier,
    ),
  ))
  == HeadRefused

/// This client never asks to switch protocols, so a 101 is neither an interim
/// nor a final response (RFC 9110 section 15.2.2).
export law switchingProtocolsRefused(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: SwitchingProtocols101,
    state: state,
  ))
  == HeadRefused

// ── RFC 9112 section 6.3: responses without a body ────────────────────────────

/// No header field gives one of these responses a body to wait for.
export law headResponseHasNoBody(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.bodyExpectation(outcome: protocol.resolveFromState(
    method: MethodHead,
    version: version,
    status: status,
    state: state,
  ))
  == ExpectsNoBody

export law noContentHasNoBody(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
):
  protocol.bodyExpectation(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: NoContent204,
    state: state,
  ))
  == ExpectsNoBody

export law notModifiedHasNoBody(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
):
  protocol.bodyExpectation(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: NotModified304,
    state: state,
  ))
  == ExpectsNoBody

export law openedTunnelHasNoBody(
  version: HttpVersion,
  state: HeaderFold,
):
  protocol.bodyExpectation(outcome: protocol.resolveFromState(
    method: MethodConnect,
    version: version,
    status: Success2xx,
    state: state,
  ))
  == ExpectsNoBody

/// The connection of such a response is still usable: a HEAD response keeps it
/// whatever length it reports.
export law headResponseKeepsConnection(
  kind: LengthKind,
):
  protocol.resolveResponseHead(
    method: MethodHead,
    version: Http11,
    status: Success2xx,
    headers: [SeenValidContentLength(kind: kind)],
  )
  == FinalResponse(framing: NoBody, reuse: Reusable)

export law notModifiedKeepsConnection(
  kind: LengthKind,
):
  protocol.resolveResponseHead(
    method: MethodGet,
    version: Http11,
    status: NotModified304,
    headers: [SeenValidContentLength(kind: kind)],
  )
  == FinalResponse(framing: NoBody, reuse: Reusable)

export law noContentKeepsConnection(
  method: HttpMethod,
):
  protocol.resolveResponseHead(
    method: method,
    version: Http11,
    status: NoContent204,
    headers: [],
  )
  == FinalResponse(framing: NoBody, reuse: Reusable)

export law interimKeepsConnection(
  method: HttpMethod,
):
  protocol.resolveResponseHead(
    method: method,
    version: Http11,
    status: Interim100,
    headers: [],
  )
  == InterimResponse(reuse: Reusable)

// ── RFC 9112 section 9: when a connection must close ──────────────────────────

/// After Connection: close no later line, keep-alive included, keeps the
/// connection (section 9.6).
export law connectionCloseIsSticky(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenConnection(token: ConnClose), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

/// The same holds for a connection option this client does not know.
export law unknownConnectionOptionIsSticky(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenConnection(token: ConnOther), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

/// HTTP/1.0 connections are never reused, even with Connection: keep-alive.
export law http10NeverReused(
  method: HttpMethod,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: Http10,
    status: status,
    state: state,
  ))
  == MustClose

/// A 1xx or 204 response has no body (RFC 9112 section 6.3), so one that
/// declares a transfer coding or a positive length is about to send stray bytes.
export law interimDeclaringCodingNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: Interim100,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

export law otherInterimDeclaringCodingNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: OtherInterim1xx,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

export law noContentDeclaringCodingNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: NoContent204,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

export law interimDeclaringLengthNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: Interim100,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenValidContentLength(kind: LengthPositive), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

export law otherInterimDeclaringLengthNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: OtherInterim1xx,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenValidContentLength(kind: LengthPositive), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

export law noContentDeclaringLengthNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: NoContent204,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenValidContentLength(kind: LengthPositive), onto: after),
      state: earlier,
    ),
  ))
  == MustClose

/// A body that ends with the connection leaves none to reuse.
export law closeDelimitedNeverReused(
  headReuse: PoolReuse,
  uploadCompleted: UploadProgress,
  transportClean: TransportState,
):
  protocol.finalPoolReuse(
    framing: CloseDelimited,
    headReuse: headReuse,
    uploadCompleted: uploadCompleted,
    transportClean: transportClean,
  )
  == MustClose

/// Neither does a request body that was not sent to its end.
export law incompleteUploadNeverReused(
  framing: BodyFraming,
  headReuse: PoolReuse,
  transportClean: TransportState,
):
  protocol.finalPoolReuse(
    framing: framing,
    headReuse: headReuse,
    uploadCompleted: UploadIncomplete,
    transportClean: transportClean,
  )
  == MustClose

/// Nor bytes past the end of the response.
export law dirtyTransportNeverReused(
  framing: BodyFraming,
  headReuse: PoolReuse,
  uploadCompleted: UploadProgress,
):
  protocol.finalPoolReuse(
    framing: framing,
    headReuse: headReuse,
    uploadCompleted: uploadCompleted,
    transportClean: TransportDirty,
  )
  == MustClose

/// Nor a response head that closes it.
export law closingHeadNeverReused(
  framing: BodyFraming,
  uploadCompleted: UploadProgress,
  transportClean: TransportState,
):
  protocol.finalPoolReuse(
    framing: framing,
    headReuse: MustClose,
    uploadCompleted: uploadCompleted,
    transportClean: transportClean,
  )
  == MustClose

// ── RFC 9110 section 9.2.2: repeating a request ───────────────────────────────

/// A request that may change the server's state is never sent twice.
export law postNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
):
  protocol.decideRetry(method: MethodPost, at: at, budget: budget)
  == NoRetry

export law putNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
):
  protocol.decideRetry(method: MethodPut, at: at, budget: budget)
  == NoRetry

export law patchNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
):
  protocol.decideRetry(method: MethodPatch, at: at, budget: budget)
  == NoRetry

export law deleteNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
):
  protocol.decideRetry(method: MethodDelete, at: at, budget: budget)
  == NoRetry

export law connectNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
):
  protocol.decideRetry(method: MethodConnect, at: at, budget: budget)
  == NoRetry

/// Neither is one that the server had begun to answer.
export law answeredRequestNeverRetried(
  method: HttpMethod,
  budget: RetryBudget,
):
  protocol.decideRetry(method: method, at: DuringResponse, budget: budget)
  == NoRetry

export law exhaustedBudgetNeverRetries(
  method: HttpMethod,
  at: FailurePoint,
):
  protocol.decideRetry(method: method, at: at, budget: BudgetExhausted)
  == NoRetry

// ── RFC 9110 section 15.4: redirects ──────────────────────────────────────────

/// Credentials never follow a redirect to another origin.
export law crossOriginRedirectWithholdsCredentials(
  method: HttpMethod,
  status: StatusClass,
  budget: RedirectBudget,
):
  protocol.credentialExposure(decision: protocol.decideRedirect(
    method: method,
    status: status,
    origin: CrossOrigin,
    budget: budget,
  ))
  == CredentialsWithheld

/// 303 See Other is fetched with GET and no body (section 15.4.4).
export law seeOtherGet(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodGet,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

/// HEAD stays HEAD.
export law seeOtherHead(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodHead,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodHead,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law seeOtherPost(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPost,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law seeOtherPut(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPut,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law seeOtherPatch(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPatch,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law seeOtherDelete(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodDelete,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law seeOtherOptions(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodOptions,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law seeOtherConnect(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodConnect,
    status: Redirect303,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

/// 307 and 308 repeat the request unchanged (sections 15.4.8 and 15.4.9).
export law temporaryRedirectRepeatsRequest(
  method: HttpMethod,
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: method,
    status: Redirect307,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: method,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law permanentRedirectRepeatsRequest(
  method: HttpMethod,
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: method,
    status: Redirect308,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: method,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

/// 301 and 302 turn a POST into a GET (sections 15.4.2 and 15.4.3).
export law movedPermanentlyRewritesPost(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPost,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law foundRewritesPost(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPost,
    status: Redirect302,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: DropBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

// ── One exchange from request to last byte ────────────────────────────────────

/// Nothing revives a failed exchange.
export law failedExchangeStaysFailed(
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: ExchangeFailed,
    events: events,
  )
  == ExchangeFailed

/// Any number of interim responses leaves the client waiting for the final one,
/// on a connection that is as good as the worst of them.
export law interimsAwaitFinalResponse(
  reuse: PoolReuse,
  interims: List<PoolReuse>,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: reuse),
    events: protocol.interimsBefore(interims: interims, events: []),
  )
  == AwaitingHead(reuse: protocol.carryInterims(earlier: reuse, interims: interims))

/// An interim response that closes the connection is not forgotten.
export law closingInterimIsSticky(
  interims: List<PoolReuse>,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: MustClose),
    events: protocol.interimsBefore(interims: interims, events: []),
  )
  == AwaitingHead(reuse: MustClose)

/// Not even by the final response and its body.
export law closingExchangeNeverReused(
  phase: ExchangePhase,
  events: List<ExchangeEvent>,
):
  protocol.phaseReuse(phase: protocol.runExchange(
    phase: protocol.closingPhase(phase: phase),
    events: events,
  ))
  == MustClose

/// A final response that arrives before the request body was sent ends the use
/// of the connection (section 9.5 of RFC 9112).
export law earlyFinalResponseNeverReused(
  reuse: PoolReuse,
  framing: BodyFraming,
  headReuse: PoolReuse,
  events: List<ExchangeEvent>,
):
  protocol.phaseReuse(phase: protocol.runExchange(
    phase: SendingBody(reuse: reuse),
    events: list.prepend(
      item: HeadReceived(outcome: FinalResponse(framing: framing, reuse: headReuse)),
      onto: events,
    ),
  ))
  == MustClose

/// Any number of chunks, the last chunk and the trailers complete a chunked
/// response (RFC 9112 section 7.1) and leave the connection as its head did.
export law chunkedResponseCompletes(
  reuse: PoolReuse,
  chunks: List<Int>,
):
  protocol.runExchange(
    phase: ReadingChunkHeader(reuse: reuse),
    events: protocol.chunksBefore(chunks: chunks, events: [ZeroChunkHeader, TrailersComplete]),
  )
  == ExchangeDone(reuse: reuse)

/// A connection that closes inside a delimited body never completes the response
/// (RFC 9112 section 8).
export law truncatedFixedBodyFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: ReadingFixedBody(reuse: reuse),
    events: list.prepend(item: TransportClosed, onto: events),
  )
  == ExchangeFailed

export law truncatedChunkHeaderFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: ReadingChunkHeader(reuse: reuse),
    events: list.prepend(item: TransportClosed, onto: events),
  )
  == ExchangeFailed

export law truncatedChunkDataFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: ReadingChunkData(reuse: reuse),
    events: list.prepend(item: TransportClosed, onto: events),
  )
  == ExchangeFailed

export law truncatedTrailersFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: ReadingTrailers(reuse: reuse),
    events: list.prepend(item: TransportClosed, onto: events),
  )
  == ExchangeFailed

/// Anything that arrives after the response makes the connection unusable.
export law bytesAfterResponseNeverReused(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
):
  protocol.phaseReuse(phase: protocol.runExchange(
    phase: ExchangeDone(reuse: reuse),
    events: list.prepend(item: UnexpectedBytes, onto: events),
  ))
  == MustClose
