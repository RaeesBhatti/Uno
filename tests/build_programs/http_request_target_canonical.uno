import "uno:bytes"
import "uno:http" as http
import { RequestReady, Rejected, NeedMore, StreamingRequestReady } from "uno:http"
import "uno:url" as url
import { RequestTarget } from "uno:url"
import "posix:io"

// The codec answers canonical origin-form targets without the WHATWG parser.
// Every target here must produce exactly what url.parseRequestTarget produces.
// (Spaces and non-ASCII never reach target parsing: the request line and
// header octet checks reject them first.)
let targets: List<String> = [
  "/", "/health", "/a/b/c", "/a//b", "/a/", "/favicon.ico", "/.well-known/x",
  "/a/.", "/a/..", "/./a", "/../a", "/a/./b", "/a/../b", "/...", "/a/...",
  "/..a", "/a..", "/.a", "/%2e", "/%2e%2e/a", "/a%20b", "/a\\b",
  "//evil", "/\\evil", "/?", "/?q", "/a?b=c&d=e", "/a?b?c", "/a?b'c",
  "/a?b/c", "/a?b#c", "/a#b", "/a?x=%20",
  "/~user/!$&()*+,;=:@-_", "/a?!$&()*+,;=:@-_.~", "/a'b",
  "/a\"b", "/a<b>", "/a^b", "/a`b", "/a{b}", "/a|b", "/a[b]", "/A/B?C=D",
  "*", "http://example.com/x?y", "x",
]

function expected(target: String): String {
  return match url.parseRequestTarget(target: target) {
    Err(_) => "rejected",
    Ok(RequestTarget(path: path, query: query)) => "path=" + path + " query=" + query,
  }
}

function actual(target: String): String {
  let wire = "GET " + target + " HTTP/1.1\u{D}\nHost: example.com\u{D}\n\u{D}\n"
  return match http.feed(buffer: bytes.fromUtf8(of: wire)) {
    RequestReady(request, _) => "path=" + request.path + " query=" + request.query,
    Rejected(_) => "rejected",
    NeedMore => "need-more",
    StreamingRequestReady(_, _, _) => "streaming",
  }
}

function check(remaining: List<String>, failures: Int): Int {
  return match remaining {
    [] => failures,
    [target, ...rest] => {
      let want = expected(target: target)
      let got = actual(target: target)
      if (want == got) {
        produce check(remaining: rest, failures: failures)
      } else {
        io.eprint(message: "MISMATCH " + inspect(target) + " url=" + want + " http=" + got)
        produce check(remaining: rest, failures: match failures + 1 | Ok(next) => next | Err(_) => failures)
      }
    },
  }
}

export function main(): Int {
  return check(remaining: targets, failures: 0)
}
