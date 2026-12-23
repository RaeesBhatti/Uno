// uno:http/client_protocol — the decisions an HTTP/1.1 client makes about a
// response, as pure functions over small enumerations.
//
// A transport turns wire bytes into the events below and acts on the answers:
// how a body is delimited, whether a connection may carry another request,
// whether a request may be sent again, and where a redirect may lead. Nothing
// here reads bytes, so a caller still owns parsing and its limits.
//
// Every function stays inside the fragment that `uno prove` accepts (one
// exhaustive match per function, structural recursion, no `if`, arithmetic or
// `==`). The laws are in client_protocol.laws.uno.

import { type List } from "uno:core"
import "uno:list" as list

export type HttpMethod =
  | MethodGet
  | MethodHead
  | MethodPost
  | MethodPut
  | MethodPatch
  | MethodDelete
  | MethodOptions
  | MethodConnect

export type HttpVersion =
  | Http10
  | Http11

/// The status codes that change how a client frames, reuses or redirects.
export type StatusClass =
  | Interim100
  | SwitchingProtocols101
  | OtherInterim1xx
  | Success2xx
  | NoContent204
  | NotModified304
  | Redirect300
  | Redirect301
  | Redirect302
  | Redirect303
  | Redirect307
  | Redirect308
  | OtherFinal

export type LengthKind =
  | LengthZero
  | LengthPositive

export type TransferCoding =
  | CodingChunked
  | CodingOther

export type ConnectionToken =
  | ConnKeepAlive
  | ConnClose
  | ConnOther

/// One response header line. A Content-Length that repeats the first value
/// exactly is `SeenValidContentLength` again; any other repeat is
/// `SeenConflictingContentLength`.
///
/// RFC 9110 section 9.3.6 has a client ignore Content-Length and
/// Transfer-Encoding in a successful CONNECT response, so a caller that opens
/// tunnels reports them there as `SeenOtherHeader`.
export type HeaderEvent =
  | SeenValidContentLength(kind: LengthKind)
  | SeenConflictingContentLength
  | SeenInvalidContentLength
  | SeenTransferEncoding(coding: TransferCoding)
  | SeenConnection(token: ConnectionToken)
  | SeenOtherHeader

export type RejectReason =
  | InvalidContentLength
  | ConflictingContentLength
  | UnsupportedTransferCoding
  | RepeatedTransferCoding
  | ConflictingFraming
  | CodingBeforeHttp11
  | UnrequestedProtocolSwitch

/// Content-Length and Transfer-Encoding together are an error, so no value
/// holds both.
export type DeclaredFraming =
  | NoDeclaredFraming
  | DeclaredLength(kind: LengthKind)
  | DeclaredChunked

export type PoolReuse =
  | Reusable
  | MustClose

export type HeaderFold =
  | HeadersOk(framing: DeclaredFraming, reuse: PoolReuse)
  | HeadersRejected(reason: RejectReason)

export type BodyFraming =
  | NoBody
  | FixedLength
  | Chunked
  | CloseDelimited

export type ResponseOutcome =
  | InterimResponse(reuse: PoolReuse)
  | FinalResponse(framing: BodyFraming, reuse: PoolReuse)
  | RejectedResponse(reason: RejectReason)

export type UploadProgress =
  | UploadComplete
  | UploadIncomplete

/// Dirty when bytes past the end of the response have already arrived.
export type TransportState =
  | TransportClean
  | TransportDirty

/// Whether any response byte had arrived when an exchange failed.
export type FailurePoint =
  | BeforeResponse
  | DuringResponse

export type RetryBudget =
  | BudgetRemaining
  | BudgetExhausted

export type RetryDecision =
  | RetryOnNew
  | NoRetry

export type OriginMatch =
  | SameOrigin
  | CrossOrigin

export type RedirectBudget =
  | HopsRemaining
  | HopsExhausted

/// Dropping the body also drops the header fields that describe it, such as
/// Content-Type.
export type RedirectBodyPolicy =
  | KeepBody
  | DropBody

export type CredentialPolicy =
  | KeepCredentials
  | StripCredentials

export type RedirectDecision =
  | FollowRedirect(method: HttpMethod, body: RedirectBodyPolicy, credentials: CredentialPolicy)
  | DoNotRedirect
  | RedirectRejected

// ── Response heads ─────────────────────────────────────────────────────

/// Classify one response head: its body framing (RFC 9112 section 6.3) and
/// what it leaves of the connection.
export function resolveResponseHead(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
): ResponseOutcome {
  return resolveFromState(
    method: method,
    version: version,
    status: status,
    state: foldHeaders(
      headers: headers,
      state: HeadersOk(framing: NoDeclaredFraming, reuse: Reusable),
    ),
  )
}

/// Fold header lines in the order they arrived. The first rejection stands.
export function foldHeaders(headers: List<HeaderEvent>, state: HeaderFold): HeaderFold {
  return match headers {
    [] => state,
    [header, ...rest] => foldHeaders(
      headers: rest,
      state: foldHeader(state: state, header: header),
    ),
  }
}

function foldHeader(state: HeaderFold, header: HeaderEvent): HeaderFold {
  return match state {
    HeadersRejected(reason) => HeadersRejected(reason: reason),
    HeadersOk(framing, reuse) => foldAccepted(framing: framing, reuse: reuse, header: header),
  }
}

function foldAccepted(
  framing: DeclaredFraming,
  reuse: PoolReuse,
  header: HeaderEvent,
): HeaderFold {
  return match header {
    SeenValidContentLength(kind) => declareLength(framing: framing, kind: kind, reuse: reuse),
    SeenConflictingContentLength => HeadersRejected(reason: ConflictingContentLength),
    SeenInvalidContentLength => HeadersRejected(reason: InvalidContentLength),
    SeenTransferEncoding(coding) => declareCoding(coding: coding, framing: framing, reuse: reuse),
    SeenConnection(token) => HeadersOk(
      framing: framing,
      reuse: carryReuse(earlier: tokenReuse(token: token), later: reuse),
    ),
    SeenOtherHeader => HeadersOk(framing: framing, reuse: reuse),
  }
}

function declareLength(framing: DeclaredFraming, kind: LengthKind, reuse: PoolReuse): HeaderFold {
  return match framing {
    NoDeclaredFraming => HeadersOk(framing: DeclaredLength(kind: kind), reuse: reuse),
    DeclaredLength(earlier) => repeatLength(earlier: earlier, kind: kind, reuse: reuse),
    DeclaredChunked => HeadersRejected(reason: ConflictingFraming),
  }
}

function repeatLength(earlier: LengthKind, kind: LengthKind, reuse: PoolReuse): HeaderFold {
  return match earlier {
    LengthZero => repeatZero(kind: kind, reuse: reuse),
    LengthPositive => repeatPositive(kind: kind, reuse: reuse),
  }
}

function repeatZero(kind: LengthKind, reuse: PoolReuse): HeaderFold {
  return match kind {
    LengthZero => HeadersOk(framing: DeclaredLength(kind: LengthZero), reuse: reuse),
    LengthPositive => HeadersRejected(reason: ConflictingContentLength),
  }
}

function repeatPositive(kind: LengthKind, reuse: PoolReuse): HeaderFold {
  return match kind {
    LengthZero => HeadersRejected(reason: ConflictingContentLength),
    LengthPositive => HeadersOk(framing: DeclaredLength(kind: LengthPositive), reuse: reuse),
  }
}

function declareCoding(
  coding: TransferCoding,
  framing: DeclaredFraming,
  reuse: PoolReuse,
): HeaderFold {
  return match coding {
    CodingOther => HeadersRejected(reason: UnsupportedTransferCoding),
    CodingChunked => declareChunked(framing: framing, reuse: reuse),
  }
}

function declareChunked(framing: DeclaredFraming, reuse: PoolReuse): HeaderFold {
  return match framing {
    NoDeclaredFraming => HeadersOk(framing: DeclaredChunked, reuse: reuse),
    DeclaredLength(_) => HeadersRejected(reason: ConflictingFraming),
    DeclaredChunked => HeadersRejected(reason: RepeatedTransferCoding),
  }
}

/// An option this client does not know closes the connection too.
function tokenReuse(token: ConnectionToken): PoolReuse {
  return match token {
    ConnKeepAlive => Reusable,
    ConnClose | ConnOther => MustClose,
  }
}

/// What is left of a connection after two answers about it. Nothing restores a
/// connection that must close, including a later head of the same exchange.
export function carryReuse(earlier: PoolReuse, later: PoolReuse): PoolReuse {
  return match earlier {
    MustClose => MustClose,
    Reusable => later,
  }
}

/// `resolveResponseHead` for header lines that are already folded.
export function resolveFromState(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
): ResponseOutcome {
  return match state {
    HeadersRejected(reason) => RejectedResponse(reason: reason),
    HeadersOk(framing, reuse) => resolveVersion(
      version: version,
      method: method,
      status: status,
      framing: framing,
      reuse: reuse,
    ),
  }
}

/// HTTP/1.0 connections are never kept, whatever the server offers.
function resolveVersion(
  version: HttpVersion,
  method: HttpMethod,
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
): ResponseOutcome {
  return match version {
    Http10 => resolveHttp10(framing: framing, method: method, status: status),
    Http11 => resolveStatus(status: status, method: method, framing: framing, reuse: reuse),
  }
}

/// HTTP/1.0 has no transfer codings, so one there means faulty framing
/// (RFC 9112 section 6.1).
function resolveHttp10(
  framing: DeclaredFraming,
  method: HttpMethod,
  status: StatusClass,
): ResponseOutcome {
  return match framing {
    DeclaredChunked => RejectedResponse(reason: CodingBeforeHttp11),
    NoDeclaredFraming | DeclaredLength(_) => resolveStatus(
      status: status,
      method: method,
      framing: framing,
      reuse: MustClose,
    ),
  }
}

function resolveStatus(
  status: StatusClass,
  method: HttpMethod,
  framing: DeclaredFraming,
  reuse: PoolReuse,
): ResponseOutcome {
  return match status {
    Interim100 | OtherInterim1xx => InterimResponse(
      reuse: undeclaredBodyReuse(framing: framing, reuse: reuse),
    ),
    SwitchingProtocols101 => RejectedResponse(reason: UnrequestedProtocolSwitch),
    NoContent204 => resolveNoContent(method: method, framing: framing, reuse: reuse),
    // A 304 describes the body that a 200 would have had.
    NotModified304 => FinalResponse(framing: NoBody, reuse: reuse),
    Success2xx => resolveSuccess(method: method, framing: framing, reuse: reuse),
    Redirect300 | Redirect301 | Redirect302 | Redirect303 | Redirect307 | Redirect308 | OtherFinal =>
      resolveBody(method: method, framing: framing, reuse: reuse),
  }
}

/// 1xx and 204 responses never have a body, so one that declares a body is
/// about to send bytes that belong to no response.
function undeclaredBodyReuse(framing: DeclaredFraming, reuse: PoolReuse): PoolReuse {
  return match framing {
    NoDeclaredFraming => reuse,
    DeclaredLength(kind) => emptyBodyReuse(kind: kind, reuse: reuse),
    DeclaredChunked => MustClose,
  }
}

function emptyBodyReuse(kind: LengthKind, reuse: PoolReuse): PoolReuse {
  return match kind {
    LengthZero => reuse,
    LengthPositive => MustClose,
  }
}

/// Any 2xx answer to CONNECT, 204 included, turns the connection into a tunnel
/// (RFC 9110 section 9.3.6), which carries no further HTTP messages.
function resolveNoContent(
  method: HttpMethod,
  framing: DeclaredFraming,
  reuse: PoolReuse,
): ResponseOutcome {
  return match method {
    MethodConnect => FinalResponse(framing: NoBody, reuse: MustClose),
    MethodGet | MethodHead | MethodPost | MethodPut | MethodPatch | MethodDelete | MethodOptions =>
      FinalResponse(
        framing: NoBody,
        reuse: undeclaredBodyReuse(framing: framing, reuse: reuse),
      ),
  }
}

function resolveSuccess(
  method: HttpMethod,
  framing: DeclaredFraming,
  reuse: PoolReuse,
): ResponseOutcome {
  return match method {
    MethodConnect => FinalResponse(framing: NoBody, reuse: MustClose),
    MethodGet | MethodHead | MethodPost | MethodPut | MethodPatch | MethodDelete | MethodOptions =>
      resolveBody(method: method, framing: framing, reuse: reuse),
  }
}

function resolveBody(
  method: HttpMethod,
  framing: DeclaredFraming,
  reuse: PoolReuse,
): ResponseOutcome {
  return match method {
    // The header fields describe the body that a GET would have had.
    MethodHead => FinalResponse(framing: NoBody, reuse: reuse),
    MethodGet | MethodPost | MethodPut | MethodPatch | MethodDelete | MethodOptions | MethodConnect =>
      resolveDeclared(framing: framing, reuse: reuse),
  }
}

function resolveDeclared(framing: DeclaredFraming, reuse: PoolReuse): ResponseOutcome {
  return match framing {
    NoDeclaredFraming => FinalResponse(framing: CloseDelimited, reuse: MustClose),
    DeclaredLength(_) => FinalResponse(framing: FixedLength, reuse: reuse),
    DeclaredChunked => FinalResponse(framing: Chunked, reuse: reuse),
  }
}

// ── Finished and failed exchanges ──────────────────────────────────────

/// Whether the connection of a finished exchange may carry another request.
/// `headReuse` is what its response heads left, interim ones included.
export function finalPoolReuse(
  framing: BodyFraming,
  headReuse: PoolReuse,
  uploadCompleted: UploadProgress,
  transportClean: TransportState,
): PoolReuse {
  return match framing {
    CloseDelimited => MustClose,
    NoBody | FixedLength | Chunked => uploadedReuse(
      uploadCompleted: uploadCompleted,
      transportClean: transportClean,
      headReuse: headReuse,
    ),
  }
}

function uploadedReuse(
  uploadCompleted: UploadProgress,
  transportClean: TransportState,
  headReuse: PoolReuse,
): PoolReuse {
  return match uploadCompleted {
    UploadIncomplete => MustClose,
    UploadComplete => cleanReuse(transportClean: transportClean, headReuse: headReuse),
  }
}

function cleanReuse(transportClean: TransportState, headReuse: PoolReuse): PoolReuse {
  return match transportClean {
    TransportDirty => MustClose,
    TransportClean => headReuse,
  }
}

/// Whether a request that failed on a reused connection may be sent once more
/// on a new one. Only a failure before any response byte can be explained by
/// the server having closed an idle connection.
///
/// RFC 9110 section 9.2.2 lets a client repeat idempotent requests. PUT and
/// DELETE are idempotent, but only safe methods are repeated here: the server
/// may already have acted, and a second answer can differ from the first.
export function decideRetry(
  method: HttpMethod,
  at: FailurePoint,
  budget: RetryBudget,
): RetryDecision {
  return match at {
    DuringResponse => NoRetry,
    BeforeResponse => retryUnanswered(budget: budget, method: method),
  }
}

function retryUnanswered(budget: RetryBudget, method: HttpMethod): RetryDecision {
  return match budget {
    BudgetExhausted => NoRetry,
    BudgetRemaining => retryMethod(method: method),
  }
}

function retryMethod(method: HttpMethod): RetryDecision {
  return match method {
    MethodGet | MethodHead | MethodOptions => RetryOnNew,
    MethodPost | MethodPut | MethodPatch | MethodDelete | MethodConnect => NoRetry,
  }
}

// ── Redirects (RFC 9110 section 15.4) ──────────────────────────────────

/// What to send to the target of a redirect response that names one.
export function decideRedirect(
  method: HttpMethod,
  status: StatusClass,
  origin: OriginMatch,
  budget: RedirectBudget,
): RedirectDecision {
  return match status {
    Redirect301 | Redirect302 => withinBudget(
      budget: budget,
      decision: followRewritingPost(method: method, origin: origin),
    ),
    Redirect303 => withinBudget(
      budget: budget,
      decision: followSeeOther(method: method, origin: origin),
    ),
    Redirect300 | Redirect307 | Redirect308 => withinBudget(
      budget: budget,
      decision: FollowRedirect(
        method: method,
        body: KeepBody,
        credentials: credentialPolicy(origin: origin),
      ),
    ),
    Interim100 | SwitchingProtocols101 | OtherInterim1xx | Success2xx | NoContent204
      | NotModified304 | OtherFinal => DoNotRedirect,
  }
}

function withinBudget(budget: RedirectBudget, decision: RedirectDecision): RedirectDecision {
  return match budget {
    HopsRemaining => decision,
    HopsExhausted => RedirectRejected,
  }
}

/// Clients have always turned a redirected POST into a GET here, and RFC 9110
/// sections 15.4.2 and 15.4.3 permit it.
function followRewritingPost(method: HttpMethod, origin: OriginMatch): RedirectDecision {
  return match method {
    MethodPost => FollowRedirect(
      method: MethodGet,
      body: DropBody,
      credentials: credentialPolicy(origin: origin),
    ),
    MethodGet | MethodHead | MethodPut | MethodPatch | MethodDelete | MethodOptions | MethodConnect =>
      FollowRedirect(
        method: method,
        body: KeepBody,
        credentials: credentialPolicy(origin: origin),
      ),
  }
}

function followSeeOther(method: HttpMethod, origin: OriginMatch): RedirectDecision {
  return match method {
    MethodHead => FollowRedirect(
      method: MethodHead,
      body: DropBody,
      credentials: credentialPolicy(origin: origin),
    ),
    MethodGet | MethodPost | MethodPut | MethodPatch | MethodDelete | MethodOptions | MethodConnect =>
      FollowRedirect(
        method: MethodGet,
        body: DropBody,
        credentials: credentialPolicy(origin: origin),
      ),
  }
}

export function credentialPolicy(origin: OriginMatch): CredentialPolicy {
  return match origin {
    SameOrigin => KeepCredentials,
    CrossOrigin => StripCredentials,
  }
}

// ── One exchange as a state machine ────────────────────────────────────

/// Where one request and its response are. `reuse` is what the connection's
/// response heads have left of it so far.
export type ExchangePhase =
  | SendingBody(reuse: PoolReuse)
  | AwaitingHead(reuse: PoolReuse)
  | ReadingFixedBody(reuse: PoolReuse)
  | ReadingChunkHeader(reuse: PoolReuse)
  | ReadingChunkData(reuse: PoolReuse)
  | ReadingTrailers(reuse: PoolReuse)
  | ReadingToClose
  | ExchangeDone(reuse: PoolReuse)
  | ExchangeFailed

export type ExchangeEvent =
  | UploadFinished
  | HeadReceived(outcome: ResponseOutcome)
  | FixedBodyComplete
  | PositiveChunkHeader
  | ChunkDataComplete
  | ZeroChunkHeader
  | TrailersComplete
  /// Bytes that belong to no response of this exchange.
  | UnexpectedBytes
  | TransportClosed
  | TransportFailed

export function runExchange(phase: ExchangePhase, events: List<ExchangeEvent>): ExchangePhase {
  return match events {
    [] => phase,
    [event, ...rest] => runExchange(
      phase: stepExchange(phase: phase, event: event),
      events: rest,
    ),
  }
}

/// An event that is not allowed in a phase fails the exchange.
export function stepExchange(phase: ExchangePhase, event: ExchangeEvent): ExchangePhase {
  return match phase {
    SendingBody(reuse) => stepSending(event: event, reuse: reuse),
    AwaitingHead(reuse) => stepAwaiting(event: event, reuse: reuse),
    ReadingFixedBody(reuse) => stepFixedBody(event: event, reuse: reuse),
    ReadingChunkHeader(reuse) => stepChunkHeader(event: event, reuse: reuse),
    ReadingChunkData(reuse) => stepChunkData(event: event, reuse: reuse),
    ReadingTrailers(reuse) => stepTrailers(event: event, reuse: reuse),
    ReadingToClose => stepToClose(event: event),
    // The response is complete, but the connection is no longer quiet.
    ExchangeDone(_) => ExchangeDone(reuse: MustClose),
    ExchangeFailed => ExchangeFailed,
  }
}

function stepSending(event: ExchangeEvent, reuse: PoolReuse): ExchangePhase {
  return match event {
    UploadFinished => AwaitingHead(reuse: reuse),
    HeadReceived(outcome) => headWhileSending(outcome: outcome, reuse: reuse),
    FixedBodyComplete | PositiveChunkHeader | ChunkDataComplete | ZeroChunkHeader
      | TrailersComplete | UnexpectedBytes | TransportClosed | TransportFailed => ExchangeFailed,
  }
}

/// A final response before the upload finished ends the upload, so the rest of
/// the request body can never be sent on this connection.
function headWhileSending(outcome: ResponseOutcome, reuse: PoolReuse): ExchangePhase {
  return match outcome {
    InterimResponse(later) => SendingBody(reuse: carryReuse(earlier: reuse, later: later)),
    FinalResponse(framing, _) => beginBody(framing: framing, reuse: MustClose),
    RejectedResponse(_) => ExchangeFailed,
  }
}

function stepAwaiting(event: ExchangeEvent, reuse: PoolReuse): ExchangePhase {
  return match event {
    HeadReceived(outcome) => headWhileAwaiting(outcome: outcome, reuse: reuse),
    UploadFinished | FixedBodyComplete | PositiveChunkHeader | ChunkDataComplete | ZeroChunkHeader
      | TrailersComplete | UnexpectedBytes | TransportClosed | TransportFailed => ExchangeFailed,
  }
}

function headWhileAwaiting(outcome: ResponseOutcome, reuse: PoolReuse): ExchangePhase {
  return match outcome {
    InterimResponse(later) => AwaitingHead(reuse: carryReuse(earlier: reuse, later: later)),
    FinalResponse(framing, later) => beginBody(
      framing: framing,
      reuse: carryReuse(earlier: reuse, later: later),
    ),
    RejectedResponse(_) => ExchangeFailed,
  }
}

function beginBody(framing: BodyFraming, reuse: PoolReuse): ExchangePhase {
  return match framing {
    NoBody => ExchangeDone(reuse: reuse),
    FixedLength => ReadingFixedBody(reuse: reuse),
    Chunked => ReadingChunkHeader(reuse: reuse),
    CloseDelimited => ReadingToClose,
  }
}

function stepFixedBody(event: ExchangeEvent, reuse: PoolReuse): ExchangePhase {
  return match event {
    FixedBodyComplete => ExchangeDone(reuse: reuse),
    UploadFinished | HeadReceived(_) | PositiveChunkHeader | ChunkDataComplete | ZeroChunkHeader
      | TrailersComplete | UnexpectedBytes | TransportClosed | TransportFailed => ExchangeFailed,
  }
}

function stepChunkHeader(event: ExchangeEvent, reuse: PoolReuse): ExchangePhase {
  return match event {
    PositiveChunkHeader => ReadingChunkData(reuse: reuse),
    ZeroChunkHeader => ReadingTrailers(reuse: reuse),
    UploadFinished | HeadReceived(_) | FixedBodyComplete | ChunkDataComplete | TrailersComplete
      | UnexpectedBytes | TransportClosed | TransportFailed => ExchangeFailed,
  }
}

function stepChunkData(event: ExchangeEvent, reuse: PoolReuse): ExchangePhase {
  return match event {
    ChunkDataComplete => ReadingChunkHeader(reuse: reuse),
    UploadFinished | HeadReceived(_) | FixedBodyComplete | PositiveChunkHeader | ZeroChunkHeader
      | TrailersComplete | UnexpectedBytes | TransportClosed | TransportFailed => ExchangeFailed,
  }
}

function stepTrailers(event: ExchangeEvent, reuse: PoolReuse): ExchangePhase {
  return match event {
    TrailersComplete => ExchangeDone(reuse: reuse),
    UploadFinished | HeadReceived(_) | FixedBodyComplete | PositiveChunkHeader | ChunkDataComplete
      | ZeroChunkHeader | UnexpectedBytes | TransportClosed | TransportFailed => ExchangeFailed,
  }
}

function stepToClose(event: ExchangeEvent): ExchangePhase {
  return match event {
    TransportClosed => ExchangeDone(reuse: MustClose),
    UploadFinished | HeadReceived(_) | FixedBodyComplete | PositiveChunkHeader | ChunkDataComplete
      | ZeroChunkHeader | TrailersComplete | UnexpectedBytes | TransportFailed => ExchangeFailed,
  }
}

// ── What the laws observe ──────────────────────────────────────────────
//
// `uno prove` takes a law's functions from the program that it checks, so the
// projections and event builders that the laws speak about are declared here.

export type HeadFate =
  | HeadAccepted
  | HeadRefused

export function headFate(outcome: ResponseOutcome): HeadFate {
  return match outcome {
    InterimResponse(_) | FinalResponse(_, _) => HeadAccepted,
    RejectedResponse(_) => HeadRefused,
  }
}

/// The connection after one head. A rejected response always closes it.
export function headReuse(outcome: ResponseOutcome): PoolReuse {
  return match outcome {
    InterimResponse(reuse) => reuse,
    FinalResponse(_, reuse) => reuse,
    RejectedResponse(_) => MustClose,
  }
}

export type BodyExpectation =
  | ExpectsBody
  | ExpectsNoBody

/// Whether a client goes on to read body bytes after a head.
export function bodyExpectation(outcome: ResponseOutcome): BodyExpectation {
  return match outcome {
    InterimResponse(_) | RejectedResponse(_) => ExpectsNoBody,
    FinalResponse(framing, _) => framingExpectation(framing: framing),
  }
}

function framingExpectation(framing: BodyFraming): BodyExpectation {
  return match framing {
    NoBody => ExpectsNoBody,
    FixedLength | Chunked | CloseDelimited => ExpectsBody,
  }
}

export type CredentialExposure =
  | CredentialsSent
  | CredentialsWithheld

/// Whether following a redirect decision sends the caller's credentials on.
export function credentialExposure(decision: RedirectDecision): CredentialExposure {
  return match decision {
    FollowRedirect(_, _, credentials) => policyExposure(credentials: credentials),
    DoNotRedirect | RedirectRejected => CredentialsWithheld,
  }
}

function policyExposure(credentials: CredentialPolicy): CredentialExposure {
  return match credentials {
    KeepCredentials => CredentialsSent,
    StripCredentials => CredentialsWithheld,
  }
}

/// The connection if an exchange stopped in this phase. Only a response that
/// was read to its end leaves one to reuse (RFC 9112 section 9.3).
export function phaseReuse(phase: ExchangePhase): PoolReuse {
  return match phase {
    ExchangeDone(reuse) => reuse,
    SendingBody(_) | AwaitingHead(_) | ReadingFixedBody(_) | ReadingChunkHeader(_)
      | ReadingChunkData(_) | ReadingTrailers(_) | ReadingToClose | ExchangeFailed => MustClose,
  }
}

/// The same phase on a connection that must close.
export function closingPhase(phase: ExchangePhase): ExchangePhase {
  return match phase {
    SendingBody(_) => SendingBody(reuse: MustClose),
    AwaitingHead(_) => AwaitingHead(reuse: MustClose),
    ReadingFixedBody(_) => ReadingFixedBody(reuse: MustClose),
    ReadingChunkHeader(_) => ReadingChunkHeader(reuse: MustClose),
    ReadingChunkData(_) => ReadingChunkData(reuse: MustClose),
    ReadingTrailers(_) => ReadingTrailers(reuse: MustClose),
    ReadingToClose => ReadingToClose,
    ExchangeDone(_) => ExchangeDone(reuse: MustClose),
    ExchangeFailed => ExchangeFailed,
  }
}

/// `carryReuse` over every interim response of one exchange.
export function carryInterims(earlier: PoolReuse, interims: List<PoolReuse>): PoolReuse {
  return match interims {
    [] => earlier,
    [later, ...rest] => carryInterims(
      earlier: carryReuse(earlier: earlier, later: later),
      interims: rest,
    ),
  }
}

/// One interim response per entry, last entry first, and then `events`.
export function interimsBefore(
  interims: List<PoolReuse>,
  events: List<ExchangeEvent>,
): List<ExchangeEvent> {
  return match interims {
    [] => events,
    [reuse, ...rest] => interimsBefore(
      interims: rest,
      events: list.prepend(
        item: HeadReceived(outcome: InterimResponse(reuse: reuse)),
        onto: events,
      ),
    ),
  }
}

/// One non-empty chunk per entry, whatever its value, and then `events`.
export function chunksBefore(
  chunks: List<Int>,
  events: List<ExchangeEvent>,
): List<ExchangeEvent> {
  return match chunks {
    [] => events,
    [_, ...rest] => chunksBefore(
      chunks: rest,
      events: list.prepend(
        item: PositiveChunkHeader,
        onto: list.prepend(item: ChunkDataComplete, onto: events),
      ),
    ),
  }
}
