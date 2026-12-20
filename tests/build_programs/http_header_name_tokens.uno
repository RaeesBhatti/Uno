import "uno:bytes"
import "uno:http" as http
import { RequestReady, Rejected, NeedMore, StreamingRequestReady } from "uno:http"
import "posix:io"

// Field names are RFC 9110 tokens. Anything else, notably CR/LF (response
// splitting), NUL and other CTLs, must be rejected both when an application
// constructs a header and when a request is parsed.
let rejectedNames: List<String> = [
  "X-A\u{D}\nSet-Cookie", "X-A\u{D}B", "X-A\nB", "X-A\u{0}B", "X-\u{1}", "X-\u{1F}",
  "X-\u{7F}", "Caf\u{E9}", "X A", "X\u{9}A", "X:A", "X(A)", "X<A>", "X@A", "X,A",
  "X;A", "X\\A", "X\"A", "X/A", "X[A]", "X?A", "X=A", "X{A}", "",
]

function rejectsConstructed(names: List<String>, failures: Int): Int {
  return match names {
    [] => failures,
    [name, ...rest] => match http.header(name: name, value: "evil=1") {
      Err(_) => rejectsConstructed(names: rest, failures: failures),
      Ok(_) => {
        io.eprint(message: "ACCEPTED constructed header name " + inspect(name))
        produce rejectsConstructed(names: rest, failures: match failures + 1 | Ok(next) => next | Err(_) => failures)
      },
    },
  }
}

function parsed(head: String): String {
  return match http.feed(buffer: bytes.fromUtf8(of: "GET / HTTP/1.1\u{D}\nHost: example.com\u{D}\n" + head + "\u{D}\n\u{D}\n")) {
    RequestReady(request, _) => match http.getHeader(headers: request.headers, name: "x-ok!#$%&'*+.^_`|~") {
      Some(value) => "ready " + value,
      None => "ready",
    },
    Rejected(_) => "rejected",
    NeedMore => "need-more",
    StreamingRequestReady(_, _, _) => "streaming",
  }
}

export function main(): Int {
  let constructed = rejectsConstructed(names: rejectedNames, failures: 0)
  let accepted = match http.header(name: "X-Ok!#$%&'*+.^_`|~09az", value: "1") {
    Ok(_) => 0,
    Err(error) => {
      io.eprint(message: "REJECTED tchar header name: " + inspect(error))
      produce 2
    },
  }
  let bareCr = if (parsed(head: "X-\u{D}A: 1") == "rejected") { produce 0 } else { produce 1 }
  let tab = if (parsed(head: "X\u{9}A: 1") == "rejected") { produce 0 } else { produce 1 }
  let token = if (parsed(head: "X-Ok!#$%&'*+.^_`|~: yes") == "ready yes") { produce 0 } else { produce 1 }
  return firstFailure(codes: [
    if (constructed == 0) { produce 0 } else { produce 1 },
    accepted,
    if (bareCr == 0) { produce 0 } else { produce 3 },
    if (tab == 0) { produce 0 } else { produce 4 },
    if (token == 0) { produce 0 } else { produce 5 },
  ])
}

function firstFailure(codes: List<Int>): Int {
  return match codes {
    [] => 0,
    [code, ...rest] => if (code != 0) { produce code } else { produce firstFailure(codes: rest) },
  }
}
