// Checked evidence for http_client.laws.uno.

import { type List } from "uno:core"
import "file:./http_client.laws.uno" as laws
import "uno:list" as list
import "uno:http/client_protocol" as protocol
import "uno:http/client_protocol.laws" as lemmas
import "uno:http/client_protocol.proofs" as lemmaProofs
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
  SeenValidContentLength,
  SeenTransferEncoding,
  InvalidContentLength,
  ConflictingContentLength,
  UnsupportedTransferCoding,
  RepeatedTransferCoding,
  ConflictingFraming,
  NoDeclaredFraming,
  DeclaredLength,
  DeclaredChunked,
  MustClose,
  HeadersOk,
  HeadersRejected,
  NoBody,
  FixedLength,
  Chunked,
  CloseDelimited,
  UploadComplete,
  UploadIncomplete,
  TransportClean,
  TransportDirty,
  BeforeResponse,
  DuringResponse,
  BudgetRemaining,
  BudgetExhausted,
  HopsRemaining,
  HopsExhausted,
  AwaitingHead,
  ReadingFixedBody,
  ReadingChunkHeader,
  ReadingToClose,
  ExchangeDone,
  ZeroChunkHeader,
  TrailersComplete,
} from "uno:http/client_protocol"

// ── RFC 9112 sections 5 and 6: header fields that must be refused ─────────────

proof laws.firstRejectionDecides(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  after: List<HeaderEvent>,
  reason: RejectReason,
) {
  by lemmas.rejectionDecides(method: method, version: version, status: status, headers: after, reason: reason)
}

proof laws.contentLengthThenTransferEncodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  kind: LengthKind,
  coding: TransferCoding,
  middle: List<HeaderEvent>,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: reason,
      header: SeenTransferEncoding(coding: coding),
      after: after,
    ),
    HeadersOk(framing, reuse) => match framing {
      NoDeclaredFraming => by lemmas.lengthThenCodingRefused(
      method: method,
      version: version,
      status: status,
      middle: middle,
      kind: kind,
      reuse: reuse,
      coding: coding,
      after: after,
    ),
      DeclaredLength(declared) => match declared {
        LengthZero => match kind {
          LengthZero => by lemmas.lengthThenCodingRefused(
      method: method,
      version: version,
      status: status,
      middle: middle,
      kind: LengthZero,
      reuse: reuse,
      coding: coding,
      after: after,
    ),
          LengthPositive => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: ConflictingContentLength,
      header: SeenTransferEncoding(coding: coding),
      after: after,
    ),
        },
        LengthPositive => match kind {
          LengthZero => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: ConflictingContentLength,
      header: SeenTransferEncoding(coding: coding),
      after: after,
    ),
          LengthPositive => by lemmas.lengthThenCodingRefused(
      method: method,
      version: version,
      status: status,
      middle: middle,
      kind: LengthPositive,
      reuse: reuse,
      coding: coding,
      after: after,
    ),
        },
      },
      DeclaredChunked => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: ConflictingFraming,
      header: SeenTransferEncoding(coding: coding),
      after: after,
    ),
    },
  }
}

proof laws.transferEncodingThenContentLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  coding: TransferCoding,
  kind: LengthKind,
  middle: List<HeaderEvent>,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: reason,
      header: SeenValidContentLength(kind: kind),
      after: after,
    ),
    HeadersOk(framing, reuse) => match coding {
      CodingOther => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: UnsupportedTransferCoding,
      header: SeenValidContentLength(kind: kind),
      after: after,
    ),
      CodingChunked => match framing {
        NoDeclaredFraming => by lemmas.codingThenLengthRefused(
          method: method,
          version: version,
          status: status,
          middle: middle,
          reuse: reuse,
          kind: kind,
          after: after,
        ),
        DeclaredLength(_) => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: ConflictingFraming,
      header: SeenValidContentLength(kind: kind),
      after: after,
    ),
        DeclaredChunked => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: RepeatedTransferCoding,
      header: SeenValidContentLength(kind: kind),
      after: after,
    ),
      },
    },
  }
}

proof laws.repeatedTransferEncodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  first: TransferCoding,
  second: TransferCoding,
  middle: List<HeaderEvent>,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: reason,
      header: SeenTransferEncoding(coding: second),
      after: after,
    ),
    HeadersOk(framing, reuse) => match first {
      CodingOther => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: UnsupportedTransferCoding,
      header: SeenTransferEncoding(coding: second),
      after: after,
    ),
      CodingChunked => match framing {
        NoDeclaredFraming => by lemmas.codingThenCodingRefused(
          method: method,
          version: version,
          status: status,
          middle: middle,
          reuse: reuse,
          coding: second,
          after: after,
        ),
        DeclaredLength(_) => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: ConflictingFraming,
      header: SeenTransferEncoding(coding: second),
      after: after,
    ),
        DeclaredChunked => by lemmas.rejectionRefusesLater(
      method: method,
      version: version,
      status: status,
      middle: middle,
      reason: RepeatedTransferCoding,
      header: SeenTransferEncoding(coding: second),
      after: after,
    ),
      },
    },
  }
}

proof laws.unsupportedTransferEncodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefuses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => by lemmas.rejectionRefuses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: UnsupportedTransferCoding,
    ),
  }
}

proof laws.conflictingContentLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefuses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => by lemmas.rejectionRefuses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: ConflictingContentLength,
    ),
  }
}

proof laws.invalidContentLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefuses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => by lemmas.rejectionRefuses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: InvalidContentLength,
    ),
  }
}

proof laws.http10TransferEncodingRefused(
  method: HttpMethod,
  status: StatusClass,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionRefuses(
      method: method,
      version: Http10,
      status: status,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => match coding {
      CodingOther => by lemmas.rejectionRefuses(
      method: method,
      version: Http10,
      status: status,
      headers: after,
      reason: UnsupportedTransferCoding,
    ),
      CodingChunked => match framing {
        NoDeclaredFraming => by lemmas.http10CodingRefused(method: method, status: status, headers: after, reuse: reuse),
        DeclaredLength(_) => by lemmas.rejectionRefuses(
      method: method,
      version: Http10,
      status: status,
      headers: after,
      reason: ConflictingFraming,
    ),
        DeclaredChunked => by lemmas.rejectionRefuses(
      method: method,
      version: Http10,
      status: status,
      headers: after,
      reason: RepeatedTransferCoding,
    ),
      },
    },
  }
}

proof laws.switchingProtocolsRefused(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => by definition,
        DeclaredChunked => by definition,
      },
      Http11 => by definition,
    },
  }
}

proof laws.http10TransferEncodingReason(
  method: HttpMethod,
  status: StatusClass,
  reuse: PoolReuse,
) {
  by definition
}

proof laws.switchingProtocolsReason(
  method: HttpMethod,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  by definition
}

// ── RFC 9112 section 6.3: responses without a body ────────────────────────────

proof laws.headResponseHasNoBody(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by lemmas.headHasNoBody11(status: status, framing: NoDeclaredFraming, reuse: MustClose),
        DeclaredLength(kind) => by lemmas.headHasNoBody11(status: status, framing: DeclaredLength(kind: kind), reuse: MustClose),
        DeclaredChunked => by definition,
      },
      Http11 => by lemmas.headHasNoBody11(status: status, framing: framing, reuse: reuse),
    },
  }
}

proof laws.noContentHasNoBody(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
) {
  match method {
    MethodGet => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodHead => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodPost => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodPut => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodPatch => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodDelete => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodOptions => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
    MethodConnect => match state {
      HeadersRejected(_) => by definition,
      HeadersOk(framing, reuse) => match version {
        Http10 => match framing {
          NoDeclaredFraming => by definition,
          DeclaredLength(kind) => by definition,
          DeclaredChunked => by definition,
        },
        Http11 => by definition,
      },
    },
  }
}

proof laws.notModifiedHasNoBody(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => by definition,
        DeclaredChunked => by definition,
      },
      Http11 => by definition,
    },
  }
}

proof laws.openedTunnelHasNoBody(
  version: HttpVersion,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => by definition,
        DeclaredChunked => by definition,
      },
      Http11 => by definition,
    },
  }
}

proof laws.successOpensTunnel(
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentOpensTunnel(
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  by definition
}

proof laws.openedTunnelNeverReused(
  version: HttpVersion,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => by definition,
        DeclaredChunked => by definition,
      },
      Http11 => by definition,
    },
  }
}

proof laws.openedNoContentTunnelNeverReused(
  version: HttpVersion,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => by definition,
        DeclaredChunked => by definition,
      },
      Http11 => by definition,
    },
  }
}

proof laws.headResponseKeepsConnection(
  kind: LengthKind,
) {
  by definition
}

proof laws.notModifiedKeepsConnection(
  kind: LengthKind,
) {
  by definition
}

proof laws.noContentKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentAfterHeadKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentAfterPostKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentAfterPutKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentAfterPatchKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentAfterDeleteKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.noContentAfterOptionsKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.interimKeepsConnection(
  method: HttpMethod,
) {
  by definition
}

proof laws.otherInterimKeepsConnection(
  method: HttpMethod,
) {
  by definition
}

proof laws.emptyInterimKeepsConnection(
  method: HttpMethod,
) {
  by definition
}

// ── RFC 9112 section 6.3: responses with a body ───────────────────────────────

proof laws.contentLengthDelimitsBody(
  kind: LengthKind,
) {
  by definition
}

proof laws.chunkedCodingDelimitsBody(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.undeclaredBodyEndsWithConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.errorLengthDelimitsBody(
  kind: LengthKind,
  reuse: PoolReuse,
) {
  by definition
}

proof laws.errorChunkedDelimitsBody(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.errorUndeclaredBodyEndsWithConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.refusedTunnelHasBody(
  kind: LengthKind,
  reuse: PoolReuse,
) {
  by definition
}

proof laws.http10LengthDelimitsBody(
  kind: LengthKind,
  reuse: PoolReuse,
) {
  by definition
}

proof laws.repeatedLengthDelimitsBody(
  kind: LengthKind,
) {
  match kind {
    LengthZero => by definition,
    LengthPositive => by definition,
  }
}

proof laws.ordinaryHeaderChangesNothing(
  headers: List<HeaderEvent>,
  state: HeaderFold,
) {
  match state {
    HeadersOk(framing, reuse) => by definition,
    HeadersRejected(reason) => by definition,
  }
}

proof laws.keepAliveChangesNothing(
  headers: List<HeaderEvent>,
  state: HeaderFold,
) {
  match state {
    HeadersOk(framing, reuse) => by definition,
    HeadersRejected(reason) => by definition,
  }
}

proof laws.postResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by lemmas.postResolvesLikeGet11(status: status, framing: NoDeclaredFraming, reuse: MustClose),
        DeclaredLength(kind) => by lemmas.postResolvesLikeGet11(status: status, framing: DeclaredLength(kind: kind), reuse: MustClose),
        DeclaredChunked => by definition,
      },
      Http11 => by lemmas.postResolvesLikeGet11(status: status, framing: framing, reuse: reuse),
    },
  }
}

proof laws.putResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by lemmas.putResolvesLikeGet11(status: status, framing: NoDeclaredFraming, reuse: MustClose),
        DeclaredLength(kind) => by lemmas.putResolvesLikeGet11(status: status, framing: DeclaredLength(kind: kind), reuse: MustClose),
        DeclaredChunked => by definition,
      },
      Http11 => by lemmas.putResolvesLikeGet11(status: status, framing: framing, reuse: reuse),
    },
  }
}

proof laws.patchResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by lemmas.patchResolvesLikeGet11(status: status, framing: NoDeclaredFraming, reuse: MustClose),
        DeclaredLength(kind) => by lemmas.patchResolvesLikeGet11(status: status, framing: DeclaredLength(kind: kind), reuse: MustClose),
        DeclaredChunked => by definition,
      },
      Http11 => by lemmas.patchResolvesLikeGet11(status: status, framing: framing, reuse: reuse),
    },
  }
}

proof laws.deleteResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by lemmas.deleteResolvesLikeGet11(status: status, framing: NoDeclaredFraming, reuse: MustClose),
        DeclaredLength(kind) => by lemmas.deleteResolvesLikeGet11(status: status, framing: DeclaredLength(kind: kind), reuse: MustClose),
        DeclaredChunked => by definition,
      },
      Http11 => by lemmas.deleteResolvesLikeGet11(status: status, framing: framing, reuse: reuse),
    },
  }
}

proof laws.optionsResolvesLikeGet(
  version: HttpVersion,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by lemmas.optionsResolvesLikeGet11(status: status, framing: NoDeclaredFraming, reuse: MustClose),
        DeclaredLength(kind) => by lemmas.optionsResolvesLikeGet11(status: status, framing: DeclaredLength(kind: kind), reuse: MustClose),
        DeclaredChunked => by definition,
      },
      Http11 => by lemmas.optionsResolvesLikeGet11(status: status, framing: framing, reuse: reuse),
    },
  }
}

// ── RFC 9112 section 9: when a connection must close ──────────────────────────

proof laws.connectionCloseIsSticky(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => by lemmas.closingHeadersClose(
      method: method,
      version: version,
      status: status,
      headers: after,
      framing: framing,
    ),
  }
}

proof laws.unknownConnectionOptionIsSticky(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: status,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => by lemmas.closingHeadersClose(
      method: method,
      version: version,
      status: status,
      headers: after,
      framing: framing,
    ),
  }
}

proof laws.http10NeverReused(
  method: HttpMethod,
  status: StatusClass,
  state: HeaderFold,
) {
  by lemmas.http10Closes(method: method, status: status, state: state)
}

proof laws.interimDeclaringCodingNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => match coding {
      CodingOther => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: UnsupportedTransferCoding,
    ),
      CodingChunked => match framing {
        NoDeclaredFraming => by lemmas.interimCodingCloses(method: method, version: version, headers: after, reuse: reuse),
        DeclaredLength(_) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: ConflictingFraming,
    ),
        DeclaredChunked => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: RepeatedTransferCoding,
    ),
      },
    },
  }
}

proof laws.otherInterimDeclaringCodingNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
) {
  calc {
    protocol.headReuse(outcome: protocol.resolveFromState(
      method: method,
      version: version,
      status: OtherInterim1xx,
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
        state: earlier,
      ),
    ))
    == protocol.headReuse(outcome: protocol.resolveFromState(
      method: method,
      version: version,
      status: Interim100,
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
        state: earlier,
      ),
    )) by congruence(using: lemmas.otherInterimMatches100(method: method, version: version, state: protocol.foldHeaders(
        headers: list.prepend(item: SeenTransferEncoding(coding: coding), onto: after),
        state: earlier,
      )))
    == MustClose by laws.interimDeclaringCodingNeverReused(method: method, version: version, earlier: earlier, coding: coding, after: after)
  }
}

proof laws.noContentDeclaringCodingNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  coding: TransferCoding,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => match coding {
      CodingOther => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: UnsupportedTransferCoding,
    ),
      CodingChunked => match framing {
        NoDeclaredFraming => by lemmas.noContentCodingCloses(method: method, version: version, headers: after, reuse: reuse),
        DeclaredLength(_) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: ConflictingFraming,
    ),
        DeclaredChunked => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: RepeatedTransferCoding,
    ),
      },
    },
  }
}

proof laws.interimDeclaringLengthNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => match framing {
      NoDeclaredFraming => by lemmas.interimLengthCloses(method: method, version: version, headers: after, reuse: reuse),
      DeclaredLength(kind) => match kind {
        LengthZero => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: ConflictingContentLength,
    ),
        LengthPositive => by lemmas.interimLengthCloses(method: method, version: version, headers: after, reuse: reuse),
      },
      DeclaredChunked => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: Interim100,
      headers: after,
      reason: ConflictingFraming,
    ),
    },
  }
}

proof laws.otherInterimDeclaringLengthNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  calc {
    protocol.headReuse(outcome: protocol.resolveFromState(
      method: method,
      version: version,
      status: OtherInterim1xx,
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenValidContentLength(kind: LengthPositive), onto: after),
        state: earlier,
      ),
    ))
    == protocol.headReuse(outcome: protocol.resolveFromState(
      method: method,
      version: version,
      status: Interim100,
      state: protocol.foldHeaders(
        headers: list.prepend(item: SeenValidContentLength(kind: LengthPositive), onto: after),
        state: earlier,
      ),
    )) by congruence(using: lemmas.otherInterimMatches100(method: method, version: version, state: protocol.foldHeaders(
        headers: list.prepend(item: SeenValidContentLength(kind: LengthPositive), onto: after),
        state: earlier,
      )))
    == MustClose by laws.interimDeclaringLengthNeverReused(method: method, version: version, earlier: earlier, after: after)
  }
}

proof laws.noContentDeclaringLengthNeverReused(
  method: HttpMethod,
  version: HttpVersion,
  earlier: HeaderFold,
  after: List<HeaderEvent>,
) {
  match earlier {
    HeadersRejected(reason) => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: reason,
    ),
    HeadersOk(framing, reuse) => match framing {
      NoDeclaredFraming => by lemmas.noContentLengthCloses(method: method, version: version, headers: after, reuse: reuse),
      DeclaredLength(kind) => match kind {
        LengthZero => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: ConflictingContentLength,
    ),
        LengthPositive => by lemmas.noContentLengthCloses(method: method, version: version, headers: after, reuse: reuse),
      },
      DeclaredChunked => by lemmas.rejectionCloses(
      method: method,
      version: version,
      status: NoContent204,
      headers: after,
      reason: ConflictingFraming,
    ),
    },
  }
}

proof laws.closeDelimitedNeverReused(
  headReuse: PoolReuse,
  uploadCompleted: UploadProgress,
  transportClean: TransportState,
) {
  by definition
}

proof laws.incompleteUploadNeverReused(
  framing: BodyFraming,
  headReuse: PoolReuse,
  transportClean: TransportState,
) {
  match framing {
    NoBody => by definition,
    FixedLength => by definition,
    Chunked => by definition,
    CloseDelimited => by definition,
  }
}

proof laws.dirtyTransportNeverReused(
  framing: BodyFraming,
  headReuse: PoolReuse,
  uploadCompleted: UploadProgress,
) {
  match framing {
    NoBody => match uploadCompleted {
      UploadComplete => by definition,
      UploadIncomplete => by definition,
    },
    FixedLength => match uploadCompleted {
      UploadComplete => by definition,
      UploadIncomplete => by definition,
    },
    Chunked => match uploadCompleted {
      UploadComplete => by definition,
      UploadIncomplete => by definition,
    },
    CloseDelimited => by definition,
  }
}

proof laws.closingHeadNeverReused(
  framing: BodyFraming,
  uploadCompleted: UploadProgress,
  transportClean: TransportState,
) {
  match framing {
    NoBody => match uploadCompleted {
      UploadComplete => match transportClean {
        TransportClean => by definition,
        TransportDirty => by definition,
      },
      UploadIncomplete => by definition,
    },
    FixedLength => match uploadCompleted {
      UploadComplete => match transportClean {
        TransportClean => by definition,
        TransportDirty => by definition,
      },
      UploadIncomplete => by definition,
    },
    Chunked => match uploadCompleted {
      UploadComplete => match transportClean {
        TransportClean => by definition,
        TransportDirty => by definition,
      },
      UploadIncomplete => by definition,
    },
    CloseDelimited => by definition,
  }
}

proof laws.emptyResponseKeepsConnection(
  headReuse: PoolReuse,
) {
  by definition
}

proof laws.fixedResponseKeepsConnection(
  headReuse: PoolReuse,
) {
  by definition
}

proof laws.chunkedResponseKeepsConnection(
  headReuse: PoolReuse,
) {
  by definition
}

// ── RFC 9110 section 9.2.2: repeating a request ───────────────────────────────

proof laws.postNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
) {
  match at {
    BeforeResponse => match budget {
      BudgetRemaining => by definition,
      BudgetExhausted => by definition,
    },
    DuringResponse => by definition,
  }
}

proof laws.putNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
) {
  match at {
    BeforeResponse => match budget {
      BudgetRemaining => by definition,
      BudgetExhausted => by definition,
    },
    DuringResponse => by definition,
  }
}

proof laws.patchNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
) {
  match at {
    BeforeResponse => match budget {
      BudgetRemaining => by definition,
      BudgetExhausted => by definition,
    },
    DuringResponse => by definition,
  }
}

proof laws.deleteNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
) {
  match at {
    BeforeResponse => match budget {
      BudgetRemaining => by definition,
      BudgetExhausted => by definition,
    },
    DuringResponse => by definition,
  }
}

proof laws.connectNeverRetried(
  at: FailurePoint,
  budget: RetryBudget,
) {
  match at {
    BeforeResponse => match budget {
      BudgetRemaining => by definition,
      BudgetExhausted => by definition,
    },
    DuringResponse => by definition,
  }
}

proof laws.answeredRequestNeverRetried(
  method: HttpMethod,
  budget: RetryBudget,
) {
  by definition
}

proof laws.exhaustedBudgetNeverRetries(
  method: HttpMethod,
  at: FailurePoint,
) {
  match at {
    BeforeResponse => by definition,
    DuringResponse => by definition,
  }
}

proof laws.getIsRetried() {
  by definition
}

proof laws.headIsRetried() {
  by definition
}

proof laws.optionsIsRetried() {
  by definition
}

// ── RFC 9110 section 15.4: redirects ──────────────────────────────────────────

proof laws.crossOriginRedirectWithholdsCredentials(
  method: HttpMethod,
  status: StatusClass,
  budget: RedirectBudget,
) {
  match budget {
    HopsExhausted => match status {
      Interim100 => by definition,
      SwitchingProtocols101 => by definition,
      OtherInterim1xx => by definition,
      Success2xx => by definition,
      NoContent204 => by definition,
      NotModified304 => by definition,
      Redirect300 => by definition,
      Redirect301 => by definition,
      Redirect302 => by definition,
      Redirect303 => by definition,
      Redirect307 => by definition,
      Redirect308 => by definition,
      OtherFinal => by definition,
    },
    HopsRemaining => match status {
      Interim100 => by definition,
      SwitchingProtocols101 => by definition,
      OtherInterim1xx => by definition,
      Success2xx => by definition,
      NoContent204 => by definition,
      NotModified304 => by definition,
      Redirect300 => by definition,
      Redirect301 => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
      Redirect302 => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
      Redirect303 => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
      Redirect307 => by definition,
      Redirect308 => by definition,
      OtherFinal => by definition,
    },
  }
}

proof laws.sameOriginKeepsCredentials() {
  by definition
}

proof laws.crossOriginStripsCredentials() {
  by definition
}

proof laws.seeOtherGet(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherHead(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherPost(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherPut(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherPatch(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherDelete(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherOptions(
  origin: OriginMatch,
) {
  by definition
}

proof laws.seeOtherConnect(
  origin: OriginMatch,
) {
  by definition
}

proof laws.temporaryRedirectRepeatsRequest(
  method: HttpMethod,
  origin: OriginMatch,
) {
  by definition
}

proof laws.permanentRedirectRepeatsRequest(
  method: HttpMethod,
  origin: OriginMatch,
) {
  by definition
}

proof laws.multipleChoicesRepeatsRequest(
  method: HttpMethod,
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRewritesPost(
  origin: OriginMatch,
) {
  by definition
}

proof laws.foundRewritesPost(
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRepeatsGet(
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRepeatsHead(
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRepeatsPut(
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRepeatsPatch(
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRepeatsDelete(
  origin: OriginMatch,
) {
  by definition
}

proof laws.movedPermanentlyRepeatsOptions(
  origin: OriginMatch,
) {
  by definition
}

proof laws.foundRepeatsPut(
  origin: OriginMatch,
) {
  by definition
}

proof laws.redirectLimitRefusesMoved(
  method: HttpMethod,
  origin: OriginMatch,
) {
  by definition
}

proof laws.redirectLimitRefusesSeeOther(
  method: HttpMethod,
  origin: OriginMatch,
) {
  by definition
}

proof laws.redirectLimitRefusesRepeat(
  method: HttpMethod,
  origin: OriginMatch,
) {
  by definition
}

proof laws.notModifiedIsNoRedirect(
  method: HttpMethod,
  origin: OriginMatch,
  budget: RedirectBudget,
) {
  by definition
}

proof laws.otherFinalIsNoRedirect(
  method: HttpMethod,
  origin: OriginMatch,
  budget: RedirectBudget,
) {
  by definition
}

// ── One exchange from request to last byte ────────────────────────────────────

proof laws.failedExchangeStaysFailed(
  events: List<ExchangeEvent>,
) {
  by lemmas.failureStands(events: events)
}

proof laws.interimsAwaitFinalResponse(
  reuse: PoolReuse,
  interims: List<PoolReuse>,
) {
  by lemmas.interimsAreSkipped(earlier: reuse, interims: interims, events: [])
}

proof laws.closingInterimIsSticky(
  interims: List<PoolReuse>,
) {
  calc {
    protocol.runExchange(
      phase: AwaitingHead(reuse: MustClose),
      events: protocol.interimsBefore(interims: interims, events: []),
    )
    == AwaitingHead(reuse: protocol.carryInterims(earlier: MustClose, interims: interims))
      by lemmas.interimsAreSkipped(earlier: MustClose, interims: interims, events: [])
    == AwaitingHead(reuse: MustClose) by congruence(using: lemmas.interimsKeepClosing(interims: interims))
  }
}

proof laws.closingExchangeNeverReused(
  phase: ExchangePhase,
  events: List<ExchangeEvent>,
) {
  by lemmas.closingExchangeCloses(phase: phase, events: events)
}

proof laws.earlyFinalResponseNeverReused(
  reuse: PoolReuse,
  framing: BodyFraming,
  headReuse: PoolReuse,
  events: List<ExchangeEvent>,
) {
  match framing {
    NoBody => by lemmas.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: events),
    FixedLength => by lemmas.closingExchangeCloses(phase: ReadingFixedBody(reuse: MustClose), events: events),
    Chunked => by lemmas.closingExchangeCloses(phase: ReadingChunkHeader(reuse: MustClose), events: events),
    CloseDelimited => by lemmas.closingExchangeCloses(phase: ReadingToClose, events: events),
  }
}

proof laws.chunkedResponseCompletes(
  reuse: PoolReuse,
  chunks: List<Int>,
) {
  by lemmas.chunksAreRead(reuse: reuse, chunks: chunks, events: [ZeroChunkHeader, TrailersComplete])
}

proof laws.fixedLengthExchangeCompletes(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.chunkedExchangeCompletes(
  reuse: PoolReuse,
  chunks: List<Int>,
) {
  by lemmas.chunksAreRead(reuse: reuse, chunks: chunks, events: [ZeroChunkHeader, TrailersComplete])
}

proof laws.emptyExchangeCompletes(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.closeDelimitedExchangeCompletes(
  reuse: PoolReuse,
  headReuse: PoolReuse,
) {
  by definition
}

proof laws.finishedUploadAwaitsHead(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.interimWhileSendingKeepsSending(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.refusedHeadFails(
  reuse: PoolReuse,
  reason: RejectReason,
  events: List<ExchangeEvent>,
) {
  by lemmas.failureStands(events: events)
}

proof laws.truncatedFixedBodyFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
) {
  by lemmas.failureStands(events: events)
}

proof laws.truncatedChunkHeaderFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
) {
  by lemmas.failureStands(events: events)
}

proof laws.truncatedChunkDataFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
) {
  by lemmas.failureStands(events: events)
}

proof laws.truncatedTrailersFails(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
) {
  by lemmas.failureStands(events: events)
}

proof laws.bytesAfterResponseNeverReused(
  reuse: PoolReuse,
  events: List<ExchangeEvent>,
) {
  by lemmas.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: events)
}

proof laws.completeExchangeKeepsConnection(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileSendingBodyNeverReused(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileAwaitingHeadNeverReused(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileReadingFixedBodyNeverReused(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileReadingChunkHeaderNeverReused(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileReadingChunkDataNeverReused(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileReadingTrailersNeverReused(
  reuse: PoolReuse,
) {
  by definition
}

proof laws.stoppedWhileReadingToCloseNeverReused() {
  by definition
}

proof laws.failedExchangeNeverReused() {
  by definition
}
