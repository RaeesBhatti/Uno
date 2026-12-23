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
  type DeclaredFraming,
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
  Redirect300,
  Redirect301,
  Redirect302,
  Redirect303,
  Redirect307,
  Redirect308,
  OtherFinal,
  LengthZero,
  LengthPositive,
  CodingChunked,
  CodingOther,
  ConnKeepAlive,
  ConnClose,
  ConnOther,
  SeenValidContentLength,
  SeenConflictingContentLength,
  SeenInvalidContentLength,
  SeenTransferEncoding,
  SeenConnection,
  SeenOtherHeader,
  CodingBeforeHttp11,
  UnrequestedProtocolSwitch,
  NoDeclaredFraming,
  DeclaredLength,
  DeclaredChunked,
  Reusable,
  MustClose,
  HeadersOk,
  HeadersRejected,
  NoBody,
  FixedLength,
  Chunked,
  CloseDelimited,
  InterimResponse,
  FinalResponse,
  RejectedResponse,
  UploadComplete,
  UploadIncomplete,
  TransportClean,
  TransportDirty,
  BeforeResponse,
  DuringResponse,
  BudgetRemaining,
  BudgetExhausted,
  RetryOnNew,
  NoRetry,
  SameOrigin,
  CrossOrigin,
  HopsRemaining,
  HopsExhausted,
  KeepBody,
  DropBody,
  KeepCredentials,
  StripCredentials,
  FollowRedirect,
  DoNotRedirect,
  RedirectRejected,
  SendingBody,
  AwaitingHead,
  ReadingFixedBody,
  ReadingChunkHeader,
  ReadingChunkData,
  ReadingTrailers,
  ReadingToClose,
  ExchangeDone,
  ExchangeFailed,
  UploadFinished,
  HeadReceived,
  FixedBodyComplete,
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

/// The reasons for these two refusals name them.
export law http10TransferEncodingReason(
  method: HttpMethod,
  status: StatusClass,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: method,
    version: Http10,
    status: status,
    state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
  )
  == RejectedResponse(reason: CodingBeforeHttp11)

export law switchingProtocolsReason(
  method: HttpMethod,
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: method,
    version: Http11,
    status: SwitchingProtocols101,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == RejectedResponse(reason: UnrequestedProtocolSwitch)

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

/// Any accepted 2xx answer to CONNECT, 204 included, opens a tunnel (RFC 9110
/// section 9.3.6): no body, and a connection that is never pooled.
export law successOpensTunnel(
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodConnect,
    version: Http11,
    status: Success2xx,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: MustClose)

export law noContentOpensTunnel(
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodConnect,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: MustClose)

export law openedTunnelNeverReused(
  version: HttpVersion,
  state: HeaderFold,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: MethodConnect,
    version: version,
    status: Success2xx,
    state: state,
  ))
  == MustClose

export law openedNoContentTunnelNeverReused(
  version: HttpVersion,
  state: HeaderFold,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: MethodConnect,
    version: version,
    status: NoContent204,
    state: state,
  ))
  == MustClose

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
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

export law noContentAfterHeadKeepsConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodHead,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

export law noContentAfterPostKeepsConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodPost,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

export law noContentAfterPutKeepsConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodPut,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

export law noContentAfterPatchKeepsConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodPatch,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

export law noContentAfterDeleteKeepsConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodDelete,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

export law noContentAfterOptionsKeepsConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodOptions,
    version: Http11,
    status: NoContent204,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: NoBody, reuse: reuse)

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

export law otherInterimKeepsConnection(
  method: HttpMethod,
):
  protocol.resolveResponseHead(
    method: method,
    version: Http11,
    status: OtherInterim1xx,
    headers: [],
  )
  == InterimResponse(reuse: Reusable)

/// A zero length declares no stray bytes.
export law emptyInterimKeepsConnection(
  method: HttpMethod,
):
  protocol.resolveResponseHead(
    method: method,
    version: Http11,
    status: Interim100,
    headers: [SeenValidContentLength(kind: LengthZero)],
  )
  == InterimResponse(reuse: Reusable)

// ── RFC 9112 section 6.3: responses with a body ───────────────────────────────

/// A length delimits the body, and the connection is kept.
export law contentLengthDelimitsBody(
  kind: LengthKind,
):
  protocol.resolveResponseHead(
    method: MethodGet,
    version: Http11,
    status: Success2xx,
    headers: [SeenConnection(token: ConnKeepAlive), SeenValidContentLength(kind: kind)],
  )
  == FinalResponse(framing: FixedLength, reuse: Reusable)

/// So does the chunked coding.
export law chunkedCodingDelimitsBody(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: Success2xx,
    state: protocol.foldHeaders(
      headers: [SeenConnection(token: ConnKeepAlive), SeenTransferEncoding(coding: CodingChunked)],
      state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
    ),
  )
  == FinalResponse(framing: Chunked, reuse: reuse)

/// Without either, the body ends with the connection.
export law undeclaredBodyEndsWithConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: Success2xx,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: CloseDelimited, reuse: MustClose)

/// Error responses are framed alike.
export law errorLengthDelimitsBody(
  kind: LengthKind,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: OtherFinal,
    state: HeadersOk(framing: DeclaredLength(kind: kind), reuse: reuse),
  )
  == FinalResponse(framing: FixedLength, reuse: reuse)

export law errorChunkedDelimitsBody(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: OtherFinal,
    state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
  )
  == FinalResponse(framing: Chunked, reuse: reuse)

export law errorUndeclaredBodyEndsWithConnection(
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: OtherFinal,
    state: HeadersOk(framing: NoDeclaredFraming, reuse: reuse),
  )
  == FinalResponse(framing: CloseDelimited, reuse: MustClose)

/// A refused CONNECT has an ordinary body.
export law refusedTunnelHasBody(
  kind: LengthKind,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodConnect,
    version: Http11,
    status: OtherFinal,
    state: HeadersOk(framing: DeclaredLength(kind: kind), reuse: reuse),
  )
  == FinalResponse(framing: FixedLength, reuse: reuse)

/// HTTP/1.0 knows lengths but keeps no connection.
export law http10LengthDelimitsBody(
  kind: LengthKind,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodGet,
    version: Http10,
    status: Success2xx,
    state: HeadersOk(framing: DeclaredLength(kind: kind), reuse: reuse),
  )
  == FinalResponse(framing: FixedLength, reuse: MustClose)

/// The same length twice is one length (section 6.3).
export law repeatedLengthDelimitsBody(
  kind: LengthKind,
):
  protocol.resolveResponseHead(
    method: MethodGet,
    version: Http11,
    status: Success2xx,
    headers: [SeenValidContentLength(kind: kind), SeenValidContentLength(kind: kind)],
  )
  == FinalResponse(framing: FixedLength, reuse: Reusable)

/// Other header lines, wherever they stand, change none of this.
export law ordinaryHeaderChangesNothing(
  headers: List<HeaderEvent>,
  state: HeaderFold,
):
  protocol.foldHeaders(
    headers: list.prepend(item: SeenOtherHeader, onto: headers),
    state: state,
  )
  == protocol.foldHeaders(headers: headers, state: state)

export law keepAliveChangesNothing(
  headers: List<HeaderEvent>,
  state: HeaderFold,
):
  protocol.foldHeaders(
    headers: list.prepend(item: SeenConnection(token: ConnKeepAlive), onto: headers),
    state: state,
  )
  == protocol.foldHeaders(headers: headers, state: state)

/// Every method but HEAD and CONNECT reads its response as GET does.
export law postResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.resolveFromState(
    method: MethodPost,
    version: version,
    status: status,
    state: state,
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: version,
    status: status,
    state: state,
  )

export law putResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.resolveFromState(
    method: MethodPut,
    version: version,
    status: status,
    state: state,
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: version,
    status: status,
    state: state,
  )

export law patchResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.resolveFromState(
    method: MethodPatch,
    version: version,
    status: status,
    state: state,
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: version,
    status: status,
    state: state,
  )

export law deleteResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.resolveFromState(
    method: MethodDelete,
    version: version,
    status: status,
    state: state,
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: version,
    status: status,
    state: state,
  )

export law optionsResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
):
  protocol.resolveFromState(
    method: MethodOptions,
    version: version,
    status: status,
    state: state,
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: version,
    status: status,
    state: state,
  )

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

/// Otherwise the connection stays as good as the response heads left it.
export law emptyResponseKeepsConnection(
  headReuse: PoolReuse,
):
  protocol.finalPoolReuse(
    framing: NoBody,
    headReuse: headReuse,
    uploadCompleted: UploadComplete,
    transportClean: TransportClean,
  )
  == headReuse

export law fixedResponseKeepsConnection(
  headReuse: PoolReuse,
):
  protocol.finalPoolReuse(
    framing: FixedLength,
    headReuse: headReuse,
    uploadCompleted: UploadComplete,
    transportClean: TransportClean,
  )
  == headReuse

export law chunkedResponseKeepsConnection(
  headReuse: PoolReuse,
):
  protocol.finalPoolReuse(
    framing: Chunked,
    headReuse: headReuse,
    uploadCompleted: UploadComplete,
    transportClean: TransportClean,
  )
  == headReuse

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

/// A safe request that got no answer is sent again on a new connection.
export law getIsRetried():
  protocol.decideRetry(method: MethodGet, at: BeforeResponse, budget: BudgetRemaining) == RetryOnNew

export law headIsRetried():
  protocol.decideRetry(method: MethodHead, at: BeforeResponse, budget: BudgetRemaining) == RetryOnNew

export law optionsIsRetried():
  protocol.decideRetry(method: MethodOptions, at: BeforeResponse, budget: BudgetRemaining) == RetryOnNew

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

/// Only the same origin receives them.
export law sameOriginKeepsCredentials():
  protocol.credentialPolicy(origin: SameOrigin)
  == KeepCredentials

export law crossOriginStripsCredentials():
  protocol.credentialPolicy(origin: CrossOrigin)
  == StripCredentials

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

/// A 300 that names a target is followed the same way (section 15.4.1): nothing
/// allows its method to change.
export law multipleChoicesRepeatsRequest(
  method: HttpMethod,
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: method,
    status: Redirect300,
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

/// They repeat every other request unchanged.
export law movedPermanentlyRepeatsGet(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodGet,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodGet,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law movedPermanentlyRepeatsHead(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodHead,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodHead,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law movedPermanentlyRepeatsPut(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPut,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodPut,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law movedPermanentlyRepeatsPatch(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPatch,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodPatch,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law movedPermanentlyRepeatsDelete(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodDelete,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodDelete,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law movedPermanentlyRepeatsOptions(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodOptions,
    status: Redirect301,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodOptions,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

export law foundRepeatsPut(
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: MethodPut,
    status: Redirect302,
    origin: origin,
    budget: HopsRemaining,
  )
  == FollowRedirect(
    method: MethodPut,
    body: KeepBody,
    credentials: protocol.credentialPolicy(origin: origin),
  )

/// A redirect beyond the caller's limit is refused.
export law redirectLimitRefusesMoved(
  method: HttpMethod,
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: method,
    status: Redirect302,
    origin: origin,
    budget: HopsExhausted,
  )
  == RedirectRejected

export law redirectLimitRefusesSeeOther(
  method: HttpMethod,
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: method,
    status: Redirect303,
    origin: origin,
    budget: HopsExhausted,
  )
  == RedirectRejected

export law redirectLimitRefusesRepeat(
  method: HttpMethod,
  origin: OriginMatch,
):
  protocol.decideRedirect(
    method: method,
    status: Redirect307,
    origin: origin,
    budget: HopsExhausted,
  )
  == RedirectRejected

/// Other responses are not redirects.
export law notModifiedIsNoRedirect(
  method: HttpMethod,
  origin: OriginMatch,
  budget: RedirectBudget,
):
  protocol.decideRedirect(
    method: method,
    status: NotModified304,
    origin: origin,
    budget: budget,
  )
  == DoNotRedirect

export law otherFinalIsNoRedirect(
  method: HttpMethod,
  origin: OriginMatch,
  budget: RedirectBudget,
):
  protocol.decideRedirect(
    method: method,
    status: OtherFinal,
    origin: origin,
    budget: budget,
  )
  == DoNotRedirect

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

/// A whole exchange with a fixed length, from the wait for its head.
export law fixedLengthExchangeCompletes(
  reuse: PoolReuse,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: Reusable),
    events: [HeadReceived(outcome: FinalResponse(framing: FixedLength, reuse: reuse)), FixedBodyComplete],
  )
  == ExchangeDone(reuse: reuse)

/// The same with any number of chunks.
export law chunkedExchangeCompletes(
  reuse: PoolReuse,
  chunks: List<Int>,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: Reusable),
    events: list.prepend(
      item: HeadReceived(outcome: FinalResponse(framing: Chunked, reuse: reuse)),
      onto: protocol.chunksBefore(chunks: chunks, events: [ZeroChunkHeader, TrailersComplete]),
    ),
  )
  == ExchangeDone(reuse: reuse)

export law emptyExchangeCompletes(
  reuse: PoolReuse,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: Reusable),
    events: [HeadReceived(outcome: FinalResponse(framing: NoBody, reuse: reuse))],
  )
  == ExchangeDone(reuse: reuse)

export law closeDelimitedExchangeCompletes(
  reuse: PoolReuse,
  headReuse: PoolReuse,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: reuse),
    events: [HeadReceived(outcome: FinalResponse(framing: CloseDelimited, reuse: headReuse)), TransportClosed],
  )
  == ExchangeDone(reuse: MustClose)

/// The end of the upload changes nothing about the connection.
export law finishedUploadAwaitsHead(
  reuse: PoolReuse,
):
  protocol.runExchange(
    phase: SendingBody(reuse: reuse),
    events: [UploadFinished],
  )
  == AwaitingHead(reuse: reuse)

export law interimWhileSendingKeepsSending(
  reuse: PoolReuse,
):
  protocol.runExchange(
    phase: SendingBody(reuse: Reusable),
    events: [HeadReceived(outcome: InterimResponse(reuse: reuse))],
  )
  == SendingBody(reuse: reuse)

/// A refused head fails the exchange.
export law refusedHeadFails(
  reuse: PoolReuse,
  reason: RejectReason,
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: reuse),
    events: list.prepend(
      item: HeadReceived(outcome: RejectedResponse(reason: reason)),
      onto: events,
    ),
  )
  == ExchangeFailed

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

/// Only an exchange that was read to its end leaves a connection to reuse
/// (RFC 9112 section 9.3).
export law completeExchangeKeepsConnection(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: ExchangeDone(reuse: reuse))
  == reuse

export law stoppedWhileSendingBodyNeverReused(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: SendingBody(reuse: reuse))
  == MustClose

export law stoppedWhileAwaitingHeadNeverReused(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: AwaitingHead(reuse: reuse))
  == MustClose

export law stoppedWhileReadingFixedBodyNeverReused(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: ReadingFixedBody(reuse: reuse))
  == MustClose

export law stoppedWhileReadingChunkHeaderNeverReused(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: ReadingChunkHeader(reuse: reuse))
  == MustClose

export law stoppedWhileReadingChunkDataNeverReused(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: ReadingChunkData(reuse: reuse))
  == MustClose

export law stoppedWhileReadingTrailersNeverReused(
  reuse: PoolReuse,
):
  protocol.phaseReuse(phase: ReadingTrailers(reuse: reuse))
  == MustClose

export law stoppedWhileReadingToCloseNeverReused():
  protocol.phaseReuse(phase: ReadingToClose)
  == MustClose

export law failedExchangeNeverReused():
  protocol.phaseReuse(phase: ExchangeFailed)
  == MustClose
