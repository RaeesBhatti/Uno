// Lemmas about uno:http/client_protocol. Each speaks of a folded header state
// or a running exchange, so that it applies wherever in a response the
// condition arises. The RFC 9110 and RFC 9112 rules that they establish are in
// proofs/http_client.laws.uno.

import { type List } from "uno:core"
import "uno:list" as list
import "uno:http/client_protocol" as protocol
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
  type ExchangePhase,
  type ExchangeEvent,
  MethodGet,
  MethodHead,
  MethodPost,
  MethodPut,
  MethodPatch,
  MethodDelete,
  MethodOptions,
  Http10,
  Http11,
  Interim100,
  OtherInterim1xx,
  NoContent204,
  OtherFinal,
  LengthPositive,
  SeenValidContentLength,
  SeenTransferEncoding,
  DeclaredLength,
  DeclaredChunked,
  MustClose,
  HeadersOk,
  HeadersRejected,
  RejectedResponse,
  AwaitingHead,
  ReadingChunkHeader,
  ExchangeFailed,
  HeadRefused,
  ExpectsNoBody,
} from "uno:http/client_protocol"

// ── A rejected header stays rejected ───────────────────────────────────────

export law rejectionStands(headers: List<HeaderEvent>, reason: RejectReason):
  protocol.foldHeaders(headers: headers, state: HeadersRejected(reason: reason))
  == HeadersRejected(reason: reason)

export law rejectionDecides(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reason: RejectReason,
):
  protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(headers: headers, state: HeadersRejected(reason: reason)),
  )
  == RejectedResponse(reason: reason)

export law rejectionRefuses(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reason: RejectReason,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(headers: headers, state: HeadersRejected(reason: reason)),
  ))
  == HeadRefused

export law rejectionCloses(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reason: RejectReason,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(headers: headers, state: HeadersRejected(reason: reason)),
  ))
  == MustClose

/// The same with more header lines after a given one.
export law rejectionRefusesLater(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  reason: RejectReason,
  header: HeaderEvent,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: header, onto: after),
      state: protocol.foldHeaders(headers: middle, state: HeadersRejected(reason: reason)),
    ),
  ))
  == HeadRefused

// ── Declared framing is never forgotten ────────────────────────────────────

export law lengthThenCodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  kind: LengthKind,
  reuse: PoolReuse,
  coding: TransferCoding,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: protocol.foldHeaders(
        headers: middle,
        state: HeadersOk(framing: DeclaredLength(kind: kind), reuse: reuse),
      ),
    ),
  ))
  == HeadRefused

export law codingThenLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  reuse: PoolReuse,
  kind: LengthKind,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenValidContentLength(kind: kind), onto: after),
      state: protocol.foldHeaders(
        headers: middle,
        state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
      ),
    ),
  ))
  == HeadRefused

export law codingThenCodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  reuse: PoolReuse,
  coding: TransferCoding,
  after: List<HeaderEvent>,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
      state: protocol.foldHeaders(
        headers: middle,
        state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
      ),
    ),
  ))
  == HeadRefused

export law http10CodingRefused(
  method: HttpMethod,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
):
  protocol.headFate(outcome: protocol.resolveFromState(
    method: method,
    version: Http10,
    status: status,
    state: protocol.foldHeaders(
      headers: headers,
      state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
    ),
  ))
  == HeadRefused

export law interimCodingCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: Interim100,
    state: protocol.foldHeaders(
      headers: headers,
      state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
    ),
  ))
  == MustClose

export law noContentCodingCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: NoContent204,
    state: protocol.foldHeaders(
      headers: headers,
      state: HeadersOk(framing: DeclaredChunked, reuse: reuse),
    ),
  ))
  == MustClose

export law interimLengthCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: Interim100,
    state: protocol.foldHeaders(
      headers: headers,
      state: HeadersOk(framing: DeclaredLength(kind: LengthPositive), reuse: reuse),
    ),
  ))
  == MustClose

export law noContentLengthCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: NoContent204,
    state: protocol.foldHeaders(
      headers: headers,
      state: HeadersOk(framing: DeclaredLength(kind: LengthPositive), reuse: reuse),
    ),
  ))
  == MustClose

/// Every interim response is treated alike.
export law otherInterimMatches100(method: HttpMethod, version: HttpVersion, state: HeaderFold):
  protocol.resolveFromState(
    method: method,
    version: version,
    status: OtherInterim1xx,
    state: state,
  )
  == protocol.resolveFromState(
    method: method,
    version: version,
    status: Interim100,
    state: state,
  )

// ── A connection that must close is never restored ─────────────────────────

export law closingBodyCloses(
  method: HttpMethod,
  framing: DeclaredFraming,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: Http11,
    status: OtherFinal,
    state: HeadersOk(framing: framing, reuse: MustClose),
  ))
  == MustClose

export law closingHeadCloses(
  method: HttpMethod,
  status: StatusClass,
  framing: DeclaredFraming,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: MustClose),
  ))
  == MustClose

export law closingHeadersClose(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  framing: DeclaredFraming,
):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: version,
    status: status,
    state: protocol.foldHeaders(
      headers: headers,
      state: HeadersOk(framing: framing, reuse: MustClose),
    ),
  ))
  == MustClose

export law http10Closes(method: HttpMethod, status: StatusClass, state: HeaderFold):
  protocol.headReuse(outcome: protocol.resolveFromState(
    method: method,
    version: Http10,
    status: status,
    state: state,
  ))
  == MustClose

// ── What the request method changes ─────────────────────────────────────────

export law headHasNoBody11(status: StatusClass, framing: DeclaredFraming, reuse: PoolReuse):
  protocol.bodyExpectation(outcome: protocol.resolveFromState(
    method: MethodHead,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  ))
  == ExpectsNoBody

/// Only HEAD and CONNECT change what a response means.
export law postResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodPost,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )

export law putResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodPut,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )

export law patchResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodPatch,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )

export law deleteResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodDelete,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )

export law optionsResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
):
  protocol.resolveFromState(
    method: MethodOptions,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )
  == protocol.resolveFromState(
    method: MethodGet,
    version: Http11,
    status: status,
    state: HeadersOk(framing: framing, reuse: reuse),
  )

// ── Exchanges ──────────────────────────────────────────────────────────────

export law failureStands(events: List<ExchangeEvent>):
  protocol.runExchange(phase: ExchangeFailed, events: events) == ExchangeFailed

export law closingExchangeCloses(phase: ExchangePhase, events: List<ExchangeEvent>):
  protocol.phaseReuse(phase: protocol.runExchange(
    phase: protocol.closingPhase(phase: phase),
    events: events,
  ))
  == MustClose

export law interimsKeepClosing(interims: List<PoolReuse>):
  protocol.carryInterims(earlier: MustClose, interims: interims) == MustClose

/// The order in which heads report on a connection does not matter.
export law interimCarriedLast(earlier: PoolReuse, interims: List<PoolReuse>, later: PoolReuse):
  protocol.carryReuse(
    earlier: protocol.carryInterims(earlier: earlier, interims: interims),
    later: later,
  )
  == protocol.carryInterims(
    earlier: protocol.carryReuse(earlier: earlier, later: later),
    interims: interims,
  )

export law interimCarriedLastWhileAwaiting(
  earlier: PoolReuse,
  interims: List<PoolReuse>,
  later: PoolReuse,
):
  AwaitingHead(reuse: protocol.carryReuse(
    earlier: protocol.carryInterims(earlier: earlier, interims: interims),
    later: later,
  ))
  == AwaitingHead(reuse: protocol.carryInterims(
    earlier: protocol.carryReuse(earlier: earlier, later: later),
    interims: interims,
  ))

export law interimsAreSkipped(
  earlier: PoolReuse,
  interims: List<PoolReuse>,
  events: List<ExchangeEvent>,
):
  protocol.runExchange(
    phase: AwaitingHead(reuse: earlier),
    events: protocol.interimsBefore(interims: interims, events: events),
  )
  == protocol.runExchange(
    phase: AwaitingHead(reuse: protocol.carryInterims(earlier: earlier, interims: interims)),
    events: events,
  )

export law chunksAreRead(reuse: PoolReuse, chunks: List<Int>, events: List<ExchangeEvent>):
  protocol.runExchange(
    phase: ReadingChunkHeader(reuse: reuse),
    events: protocol.chunksBefore(chunks: chunks, events: events),
  )
  == protocol.runExchange(phase: ReadingChunkHeader(reuse: reuse), events: events)
