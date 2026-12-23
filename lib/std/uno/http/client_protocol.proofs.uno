// Checked evidence for client_protocol.laws.uno.

import { type List } from "uno:core"
import "file:./client_protocol.laws.uno" as laws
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
  InvalidContentLength,
  ConflictingContentLength,
  UnsupportedTransferCoding,
  RepeatedTransferCoding,
  ConflictingFraming,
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
  PositiveChunkHeader,
  ChunkDataComplete,
  ZeroChunkHeader,
  TrailersComplete,
  UnexpectedBytes,
  TransportClosed,
  TransportFailed,
} from "uno:http/client_protocol"

proof laws.rejectionStands(
  headers: List<HeaderEvent>,
  reason: RejectReason,
) {
  match headers {
    [] => by definition,
    [_, ...rest] => by laws.rejectionStands(headers: rest, reason: reason),
  }
}

proof laws.rejectionDecides(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reason: RejectReason,
) {
  match headers {
    [] => by definition,
    [_, ...rest] => by laws.rejectionDecides(method: method, version: version, status: status, headers: rest, reason: reason),
  }
}

proof laws.rejectionRefuses(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reason: RejectReason,
) {
  match headers {
    [] => by definition,
    [_, ...rest] => by laws.rejectionRefuses(method: method, version: version, status: status, headers: rest, reason: reason),
  }
}

proof laws.rejectionCloses(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reason: RejectReason,
) {
  match headers {
    [] => by definition,
    [_, ...rest] => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: reason),
  }
}

proof laws.rejectionRefusesLater(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  reason: RejectReason,
  header: HeaderEvent,
  after: List<HeaderEvent>,
) {
  match middle {
    [] => by laws.rejectionRefuses(method: method, version: version, status: status, headers: after, reason: reason),
    [_, ...rest] => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: reason, header: header, after: after),
  }
}

proof laws.lengthThenCodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  kind: LengthKind,
  reuse: PoolReuse,
  coding: TransferCoding,
  after: List<HeaderEvent>,
) {
  match middle {
    [] => match coding {
      CodingChunked => by laws.rejectionRefuses(method: method, version: version, status: status, headers: after, reason: ConflictingFraming),
      CodingOther => by laws.rejectionRefuses(method: method, version: version, status: status, headers: after, reason: UnsupportedTransferCoding),
    },
    [header, ...rest] => match header {
      SeenValidContentLength(repeated) => match kind {
        LengthZero => match repeated {
          LengthZero => by laws.lengthThenCodingRefused(method: method, version: version, status: status, middle: rest, kind: LengthZero, reuse: reuse, coding: coding, after: after),
          LengthPositive => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingContentLength, header: SeenTransferEncoding(coding: coding), after: after),
        },
        LengthPositive => match repeated {
          LengthZero => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingContentLength, header: SeenTransferEncoding(coding: coding), after: after),
          LengthPositive => by laws.lengthThenCodingRefused(method: method, version: version, status: status, middle: rest, kind: LengthPositive, reuse: reuse, coding: coding, after: after),
        },
      },
      SeenConflictingContentLength => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingContentLength, header: SeenTransferEncoding(coding: coding), after: after),
      SeenInvalidContentLength => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: InvalidContentLength, header: SeenTransferEncoding(coding: coding), after: after),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingFraming, header: SeenTransferEncoding(coding: coding), after: after),
        CodingOther => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: UnsupportedTransferCoding, header: SeenTransferEncoding(coding: coding), after: after),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.lengthThenCodingRefused(method: method, version: version, status: status, middle: rest, kind: kind, reuse: reuse, coding: coding, after: after),
        ConnClose => by laws.lengthThenCodingRefused(method: method, version: version, status: status, middle: rest, kind: kind, reuse: MustClose, coding: coding, after: after),
        ConnOther => by laws.lengthThenCodingRefused(method: method, version: version, status: status, middle: rest, kind: kind, reuse: MustClose, coding: coding, after: after),
      },
      SeenOtherHeader => by laws.lengthThenCodingRefused(method: method, version: version, status: status, middle: rest, kind: kind, reuse: reuse, coding: coding, after: after),
    },
  }
}

proof laws.codingThenLengthRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  reuse: PoolReuse,
  kind: LengthKind,
  after: List<HeaderEvent>,
) {
  match middle {
    [] => by laws.rejectionRefuses(method: method, version: version, status: status, headers: after, reason: ConflictingFraming),
    [header, ...rest] => match header {
      SeenValidContentLength(_) => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingFraming, header: SeenValidContentLength(kind: kind), after: after),
      SeenConflictingContentLength => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingContentLength, header: SeenValidContentLength(kind: kind), after: after),
      SeenInvalidContentLength => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: InvalidContentLength, header: SeenValidContentLength(kind: kind), after: after),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: RepeatedTransferCoding, header: SeenValidContentLength(kind: kind), after: after),
        CodingOther => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: UnsupportedTransferCoding, header: SeenValidContentLength(kind: kind), after: after),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.codingThenLengthRefused(method: method, version: version, status: status, middle: rest, reuse: reuse, kind: kind, after: after),
        ConnClose => by laws.codingThenLengthRefused(method: method, version: version, status: status, middle: rest, reuse: MustClose, kind: kind, after: after),
        ConnOther => by laws.codingThenLengthRefused(method: method, version: version, status: status, middle: rest, reuse: MustClose, kind: kind, after: after),
      },
      SeenOtherHeader => by laws.codingThenLengthRefused(method: method, version: version, status: status, middle: rest, reuse: reuse, kind: kind, after: after),
    },
  }
}

proof laws.codingThenCodingRefused(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  middle: List<HeaderEvent>,
  reuse: PoolReuse,
  coding: TransferCoding,
  after: List<HeaderEvent>,
) {
  match middle {
    [] => match coding {
      CodingChunked => by laws.rejectionRefuses(method: method, version: version, status: status, headers: after, reason: RepeatedTransferCoding),
      CodingOther => by laws.rejectionRefuses(method: method, version: version, status: status, headers: after, reason: UnsupportedTransferCoding),
    },
    [header, ...rest] => match header {
      SeenValidContentLength(_) => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingFraming, header: SeenTransferEncoding(coding: coding), after: after),
      SeenConflictingContentLength => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: ConflictingContentLength, header: SeenTransferEncoding(coding: coding), after: after),
      SeenInvalidContentLength => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: InvalidContentLength, header: SeenTransferEncoding(coding: coding), after: after),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: RepeatedTransferCoding, header: SeenTransferEncoding(coding: coding), after: after),
        CodingOther => by laws.rejectionRefusesLater(method: method, version: version, status: status, middle: rest, reason: UnsupportedTransferCoding, header: SeenTransferEncoding(coding: coding), after: after),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.codingThenCodingRefused(method: method, version: version, status: status, middle: rest, reuse: reuse, coding: coding, after: after),
        ConnClose => by laws.codingThenCodingRefused(method: method, version: version, status: status, middle: rest, reuse: MustClose, coding: coding, after: after),
        ConnOther => by laws.codingThenCodingRefused(method: method, version: version, status: status, middle: rest, reuse: MustClose, coding: coding, after: after),
      },
      SeenOtherHeader => by laws.codingThenCodingRefused(method: method, version: version, status: status, middle: rest, reuse: reuse, coding: coding, after: after),
    },
  }
}

proof laws.http10CodingRefused(
  method: HttpMethod,
  status: StatusClass,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
) {
  match headers {
    [] => by definition,
    [header, ...rest] => match header {
      SeenValidContentLength(_) => by laws.rejectionRefuses(method: method, version: Http10, status: status, headers: rest, reason: ConflictingFraming),
      SeenConflictingContentLength => by laws.rejectionRefuses(method: method, version: Http10, status: status, headers: rest, reason: ConflictingContentLength),
      SeenInvalidContentLength => by laws.rejectionRefuses(method: method, version: Http10, status: status, headers: rest, reason: InvalidContentLength),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionRefuses(method: method, version: Http10, status: status, headers: rest, reason: RepeatedTransferCoding),
        CodingOther => by laws.rejectionRefuses(method: method, version: Http10, status: status, headers: rest, reason: UnsupportedTransferCoding),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.http10CodingRefused(method: method, status: status, headers: rest, reuse: reuse),
        ConnClose => by laws.http10CodingRefused(method: method, status: status, headers: rest, reuse: MustClose),
        ConnOther => by laws.http10CodingRefused(method: method, status: status, headers: rest, reuse: MustClose),
      },
      SeenOtherHeader => by laws.http10CodingRefused(method: method, status: status, headers: rest, reuse: reuse),
    },
  }
}

proof laws.interimCodingCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
) {
  match headers {
    [] => match version {
      Http10 => by definition,
      Http11 => by definition,
    },
    [header, ...rest] => match header {
      SeenValidContentLength(_) => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: ConflictingFraming),
      SeenConflictingContentLength => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: ConflictingContentLength),
      SeenInvalidContentLength => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: InvalidContentLength),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: RepeatedTransferCoding),
        CodingOther => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: UnsupportedTransferCoding),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.interimCodingCloses(method: method, version: version, headers: rest, reuse: reuse),
        ConnClose => by laws.interimCodingCloses(method: method, version: version, headers: rest, reuse: MustClose),
        ConnOther => by laws.interimCodingCloses(method: method, version: version, headers: rest, reuse: MustClose),
      },
      SeenOtherHeader => by laws.interimCodingCloses(method: method, version: version, headers: rest, reuse: reuse),
    },
  }
}

proof laws.noContentCodingCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
) {
  match headers {
    [] => match version {
      Http10 => by definition,
      Http11 => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
    },
    [header, ...rest] => match header {
      SeenValidContentLength(_) => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: ConflictingFraming),
      SeenConflictingContentLength => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: ConflictingContentLength),
      SeenInvalidContentLength => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: InvalidContentLength),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: RepeatedTransferCoding),
        CodingOther => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: UnsupportedTransferCoding),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.noContentCodingCloses(method: method, version: version, headers: rest, reuse: reuse),
        ConnClose => by laws.noContentCodingCloses(method: method, version: version, headers: rest, reuse: MustClose),
        ConnOther => by laws.noContentCodingCloses(method: method, version: version, headers: rest, reuse: MustClose),
      },
      SeenOtherHeader => by laws.noContentCodingCloses(method: method, version: version, headers: rest, reuse: reuse),
    },
  }
}

proof laws.interimLengthCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
) {
  match headers {
    [] => match version {
      Http10 => by definition,
      Http11 => by definition,
    },
    [header, ...rest] => match header {
      SeenValidContentLength(repeated) => match repeated {
        LengthZero => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: ConflictingContentLength),
        LengthPositive => by laws.interimLengthCloses(method: method, version: version, headers: rest, reuse: reuse),
      },
      SeenConflictingContentLength => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: ConflictingContentLength),
      SeenInvalidContentLength => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: InvalidContentLength),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: ConflictingFraming),
        CodingOther => by laws.rejectionCloses(method: method, version: version, status: Interim100, headers: rest, reason: UnsupportedTransferCoding),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.interimLengthCloses(method: method, version: version, headers: rest, reuse: reuse),
        ConnClose => by laws.interimLengthCloses(method: method, version: version, headers: rest, reuse: MustClose),
        ConnOther => by laws.interimLengthCloses(method: method, version: version, headers: rest, reuse: MustClose),
      },
      SeenOtherHeader => by laws.interimLengthCloses(method: method, version: version, headers: rest, reuse: reuse),
    },
  }
}

proof laws.noContentLengthCloses(
  method: HttpMethod,
  version: HttpVersion,
  headers: List<HeaderEvent>,
  reuse: PoolReuse,
) {
  match headers {
    [] => match version {
      Http10 => match method {
  MethodGet => by definition,
  MethodHead => by definition,
  MethodPost => by definition,
  MethodPut => by definition,
  MethodPatch => by definition,
  MethodDelete => by definition,
  MethodOptions => by definition,
  MethodConnect => by definition,
},
      Http11 => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
    },
    [header, ...rest] => match header {
      SeenValidContentLength(repeated) => match repeated {
        LengthZero => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: ConflictingContentLength),
        LengthPositive => by laws.noContentLengthCloses(method: method, version: version, headers: rest, reuse: reuse),
      },
      SeenConflictingContentLength => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: ConflictingContentLength),
      SeenInvalidContentLength => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: InvalidContentLength),
      SeenTransferEncoding(declared) => match declared {
        CodingChunked => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: ConflictingFraming),
        CodingOther => by laws.rejectionCloses(method: method, version: version, status: NoContent204, headers: rest, reason: UnsupportedTransferCoding),
      },
      SeenConnection(token) => match token {
        ConnKeepAlive => by laws.noContentLengthCloses(method: method, version: version, headers: rest, reuse: reuse),
        ConnClose => by laws.noContentLengthCloses(method: method, version: version, headers: rest, reuse: MustClose),
        ConnOther => by laws.noContentLengthCloses(method: method, version: version, headers: rest, reuse: MustClose),
      },
      SeenOtherHeader => by laws.noContentLengthCloses(method: method, version: version, headers: rest, reuse: reuse),
    },
  }
}

proof laws.otherInterimMatches100(
  method: HttpMethod,
  version: HttpVersion,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match version {
      Http10 => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(_) => by definition,
        DeclaredChunked => by definition,
      },
      Http11 => by definition,
    },
  }
}

proof laws.closingBodyCloses(
  method: HttpMethod,
  framing: DeclaredFraming,
) {
  match framing {
    NoDeclaredFraming => match method {
      MethodGet => by definition,
      MethodHead => by definition,
      MethodPost => by definition,
      MethodPut => by definition,
      MethodPatch => by definition,
      MethodDelete => by definition,
      MethodOptions => by definition,
      MethodConnect => by definition,
    },
    DeclaredLength(kind) => match method {
      MethodGet => by definition,
      MethodHead => by definition,
      MethodPost => by definition,
      MethodPut => by definition,
      MethodPatch => by definition,
      MethodDelete => by definition,
      MethodOptions => by definition,
      MethodConnect => by definition,
    },
    DeclaredChunked => match method {
      MethodGet => by definition,
      MethodHead => by definition,
      MethodPost => by definition,
      MethodPut => by definition,
      MethodPatch => by definition,
      MethodDelete => by definition,
      MethodOptions => by definition,
      MethodConnect => by definition,
    },
  }
}

proof laws.closingHeadCloses(
  method: HttpMethod,
  status: StatusClass,
  framing: DeclaredFraming,
) {
  match status {
    Interim100 => match framing {
      NoDeclaredFraming => by definition,
      DeclaredLength(kind) => match kind {
        LengthZero => by definition,
        LengthPositive => by definition,
      },
      DeclaredChunked => by definition,
    },
    SwitchingProtocols101 => by definition,
    OtherInterim1xx => match framing {
      NoDeclaredFraming => by definition,
      DeclaredLength(kind) => match kind {
        LengthZero => by definition,
        LengthPositive => by definition,
      },
      DeclaredChunked => by definition,
    },
    Success2xx => match framing {
      NoDeclaredFraming => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
      DeclaredLength(kind) => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
      DeclaredChunked => match method {
        MethodGet => by definition,
        MethodHead => by definition,
        MethodPost => by definition,
        MethodPut => by definition,
        MethodPatch => by definition,
        MethodDelete => by definition,
        MethodOptions => by definition,
        MethodConnect => by definition,
      },
    },
    NoContent204 => match method {
      MethodGet => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodHead => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodPost => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodPut => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodPatch => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodDelete => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodOptions => match framing {
        NoDeclaredFraming => by definition,
        DeclaredLength(kind) => match kind {
          LengthZero => by definition,
          LengthPositive => by definition,
        },
        DeclaredChunked => by definition,
      },
      MethodConnect => by definition,
    },
    NotModified304 => by definition,
    Redirect300 => by laws.closingBodyCloses(method: method, framing: framing),
    Redirect301 => by laws.closingBodyCloses(method: method, framing: framing),
    Redirect302 => by laws.closingBodyCloses(method: method, framing: framing),
    Redirect303 => by laws.closingBodyCloses(method: method, framing: framing),
    Redirect307 => by laws.closingBodyCloses(method: method, framing: framing),
    Redirect308 => by laws.closingBodyCloses(method: method, framing: framing),
    OtherFinal => by laws.closingBodyCloses(method: method, framing: framing),
  }
}

proof laws.closingHeadersClose(
  method: HttpMethod,
  version: HttpVersion,
  status: StatusClass,
  headers: List<HeaderEvent>,
  framing: DeclaredFraming,
) {
  match headers {
    [] => match version {
    Http10 => match framing {
      NoDeclaredFraming => by laws.closingHeadCloses(method: method, status: status, framing: NoDeclaredFraming),
      DeclaredLength(kind) => by laws.closingHeadCloses(method: method, status: status, framing: DeclaredLength(kind: kind)),
      DeclaredChunked => by definition,
    },
    Http11 => by laws.closingHeadCloses(method: method, status: status, framing: framing),
  },
    [header, ...rest] => match header {
      SeenValidContentLength(declared) => match framing {
        NoDeclaredFraming => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: DeclaredLength(kind: declared)),
        DeclaredLength(earlier) => match earlier {
          LengthZero => match declared {
            LengthZero => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: DeclaredLength(kind: LengthZero)),
            LengthPositive => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: ConflictingContentLength),
          },
          LengthPositive => match declared {
            LengthZero => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: ConflictingContentLength),
            LengthPositive => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: DeclaredLength(kind: LengthPositive)),
          },
        },
        DeclaredChunked => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: ConflictingFraming),
      },
      SeenConflictingContentLength => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: ConflictingContentLength),
      SeenInvalidContentLength => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: InvalidContentLength),
      SeenTransferEncoding(coding) => match coding {
        CodingChunked => match framing {
          NoDeclaredFraming => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: DeclaredChunked),
          DeclaredLength(_) => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: ConflictingFraming),
          DeclaredChunked => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: RepeatedTransferCoding),
        },
        CodingOther => by laws.rejectionCloses(method: method, version: version, status: status, headers: rest, reason: UnsupportedTransferCoding),
      },
      SeenConnection(token) => match token {
 ConnKeepAlive => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: framing),
 ConnClose => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: framing),
 ConnOther => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: framing),
 },
      SeenOtherHeader => by laws.closingHeadersClose(method: method, version: version, status: status, headers: rest, framing: framing),
    },
  }
}

proof laws.http10Closes(
  method: HttpMethod,
  status: StatusClass,
  state: HeaderFold,
) {
  match state {
    HeadersRejected(_) => by definition,
    HeadersOk(framing, reuse) => match framing {
      NoDeclaredFraming => by laws.closingHeadCloses(method: method, status: status, framing: NoDeclaredFraming),
      DeclaredLength(kind) => by laws.closingHeadCloses(method: method, status: status, framing: DeclaredLength(kind: kind)),
      DeclaredChunked => by definition,
    },
  }
}

proof laws.headHasNoBody11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  match status {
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
  }
}

proof laws.postResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  match status {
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
  }
}

proof laws.putResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  match status {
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
  }
}

proof laws.patchResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  match status {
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
  }
}

proof laws.deleteResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  match status {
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
  }
}

proof laws.optionsResolvesLikeGet11(
  status: StatusClass,
  framing: DeclaredFraming,
  reuse: PoolReuse,
) {
  match status {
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
  }
}

proof laws.failureStands(
  events: List<ExchangeEvent>,
) {
  match events {
    [] => by definition,
    [_, ...rest] => by laws.failureStands(events: rest),
  }
}

proof laws.closingExchangeCloses(
  phase: ExchangePhase,
  events: List<ExchangeEvent>,
) {
  match events {
    [] => match phase {
      SendingBody(_) => by definition,
      AwaitingHead(_) => by definition,
      ReadingFixedBody(_) => by definition,
      ReadingChunkHeader(_) => by definition,
      ReadingChunkData(_) => by definition,
      ReadingTrailers(_) => by definition,
      ReadingToClose => by definition,
      ExchangeDone(_) => by definition,
      ExchangeFailed => by definition,
    },
    [event, ...rest] => match phase {
      SendingBody(reuse) => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: AwaitingHead(reuse: MustClose), events: rest),
        HeadReceived(outcome) => match outcome {
          InterimResponse(_) => by laws.closingExchangeCloses(phase: SendingBody(reuse: MustClose), events: rest),
          FinalResponse(framing, _) => match framing {
            NoBody => by laws.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: rest),
            FixedLength => by laws.closingExchangeCloses(phase: ReadingFixedBody(reuse: MustClose), events: rest),
            Chunked => by laws.closingExchangeCloses(phase: ReadingChunkHeader(reuse: MustClose), events: rest),
            CloseDelimited => by laws.closingExchangeCloses(phase: ReadingToClose, events: rest),
          },
          RejectedResponse(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        },
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      AwaitingHead(reuse) => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        HeadReceived(outcome) => match outcome {
          InterimResponse(_) => by laws.closingExchangeCloses(phase: AwaitingHead(reuse: MustClose), events: rest),
          FinalResponse(framing, _) => match framing {
            NoBody => by laws.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: rest),
            FixedLength => by laws.closingExchangeCloses(phase: ReadingFixedBody(reuse: MustClose), events: rest),
            Chunked => by laws.closingExchangeCloses(phase: ReadingChunkHeader(reuse: MustClose), events: rest),
            CloseDelimited => by laws.closingExchangeCloses(phase: ReadingToClose, events: rest),
          },
          RejectedResponse(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        },
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      ReadingFixedBody(reuse) => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        HeadReceived(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      ReadingChunkHeader(reuse) => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        HeadReceived(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ReadingChunkData(reuse: MustClose), events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ReadingTrailers(reuse: MustClose), events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      ReadingChunkData(reuse) => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        HeadReceived(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ReadingChunkHeader(reuse: MustClose), events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      ReadingTrailers(reuse) => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        HeadReceived(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      ReadingToClose => match event {
        UploadFinished => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        HeadReceived(_) => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        FixedBodyComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        PositiveChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ChunkDataComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        ZeroChunkHeader => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TrailersComplete => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        UnexpectedBytes => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
        TransportClosed => by laws.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: rest),
        TransportFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
      },
      ExchangeDone(_) => by laws.closingExchangeCloses(phase: ExchangeDone(reuse: MustClose), events: rest),
      ExchangeFailed => by laws.closingExchangeCloses(phase: ExchangeFailed, events: rest),
    },
  }
}

proof laws.interimsKeepClosing(
  interims: List<PoolReuse>,
) {
  match interims {
    [] => by definition,
    [_, ...rest] => by laws.interimsKeepClosing(interims: rest),
  }
}

proof laws.interimCarriedLast(
  earlier: PoolReuse,
  interims: List<PoolReuse>,
  later: PoolReuse,
) {
  match interims {
    [] => by definition,
    [next, ...rest] => match earlier {
      MustClose => by laws.interimCarriedLast(earlier: MustClose, interims: rest, later: later),
      Reusable => match next {
        MustClose => match later {
          MustClose => by laws.interimCarriedLast(earlier: MustClose, interims: rest, later: MustClose),
          Reusable => by laws.interimCarriedLast(earlier: MustClose, interims: rest, later: Reusable),
        },
        Reusable => match later {
          MustClose => by laws.interimCarriedLast(earlier: Reusable, interims: rest, later: MustClose),
          Reusable => by laws.interimCarriedLast(earlier: Reusable, interims: rest, later: Reusable),
        },
      },
    },
  }
}

proof laws.interimCarriedLastWhileAwaiting(
  earlier: PoolReuse,
  interims: List<PoolReuse>,
  later: PoolReuse,
) {
  by congruence(using: laws.interimCarriedLast(earlier: earlier, interims: interims, later: later))
}

proof laws.interimsAreSkipped(
  earlier: PoolReuse,
  interims: List<PoolReuse>,
  events: List<ExchangeEvent>,
) {
  match interims {
    [] => by definition,
    [reuse, ...rest] => calc {
      protocol.runExchange(
        phase: AwaitingHead(reuse: earlier),
        events: protocol.interimsBefore(interims: interims, events: events),
      )
      == protocol.runExchange(
        phase: AwaitingHead(reuse: protocol.carryReuse(
          earlier: protocol.carryInterims(earlier: earlier, interims: rest),
          later: reuse,
        )),
        events: events,
      ) by laws.interimsAreSkipped(
        earlier: earlier,
        interims: rest,
        events: list.prepend(
          item: HeadReceived(outcome: InterimResponse(reuse: reuse)),
          onto: events,
        ),
      )
      == protocol.runExchange(
        phase: AwaitingHead(reuse: protocol.carryInterims(earlier: earlier, interims: interims)),
        events: events,
      ) by congruence(using: laws.interimCarriedLastWhileAwaiting(
        earlier: earlier,
        interims: rest,
        later: reuse,
      ))
    },
  }
}

proof laws.chunksAreRead(
  reuse: PoolReuse,
  chunks: List<Int>,
  events: List<ExchangeEvent>,
) {
  match chunks {
    [] => by definition,
    [_, ...rest] => by laws.chunksAreRead(
      reuse: reuse,
      chunks: rest,
      events: list.prepend(
        item: PositiveChunkHeader,
        onto: list.prepend(item: ChunkDataComplete, onto: events),
      ),
    ),
  }
}
