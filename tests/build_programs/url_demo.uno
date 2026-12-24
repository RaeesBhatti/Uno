// Runtime smoke checks for uno:url (WHATWG subset).
import "uno:log"
import "uno:option"
import "uno:url"
import {
  type Url,
  IncludeFragment,
  ExcludeFragment,
  UrlHostMissing,
  UrlPortOutOfRange,
  UrlInvalidRequestTarget,
} from "uno:url"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  // Absolute URL with port, path, query, fragment
  match url.parseAbsolute(input: "https://example.com:8080/a/b?x=1#h") {
    Err(e) => try Err(TestFailure(message: "parse absolute failed: " + inspect(e))),
    Ok(u) => {
      if (!(u.scheme == "https")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!match url.pathname(url: u) {
        Ok(s) => s == "/a/b",
        Err(_) => {
          produce false
        },
      }) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(url.search(url: u) == "?x=1")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!match url.hostString(url: u) {
        Ok(s) => s == "example.com",
        Err(_) => {
          produce false
        },
      }) {
        try Err(TestFailure(message: "assertion failed"))
      }

      match u.port {
        Some(8080) => void,
        _ => try Err(TestFailure(message: "expected port 8080")),
      }
      match url.serialize(url: u, fragment: IncludeFragment) {
        Err(e) => try Err(TestFailure(message: "serialize with fragment failed: " + inspect(e))),
        Ok(s) => if (!(s == "https://example.com:8080/a/b?x=1#h")) {
          produce try Err(TestFailure(message: "assertion failed"))
        } else {
          produce void
        },
      }
      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => try Err(TestFailure(message: "serialize without fragment failed: " + inspect(e))),
        Ok(noFrag) => if (!(noFrag == "https://example.com:8080/a/b?x=1")) {
          produce try Err(TestFailure(message: "assertion failed"))
        } else {
          produce void
        },
      }

      produce void
    },
  }

  // Default port omitted on serialize (https 443)
  match url.parseAbsolute(input: "https://example.com:443/x") {
    Err(e) => try Err(TestFailure(message: "default port parse failed: " + inspect(e))),
    Ok(u) => {
      match u.port {
        None => void,
        Some(v) => try Err(TestFailure(message: "default https port must be omitted from record: " + inspect(v))),
      }
      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => try Err(TestFailure(message: "serialize https default port failed: " + inspect(e))),
        Ok(s) => if (!(s == "https://example.com/x")) {
          produce try Err(TestFailure(message: "assertion failed"))
        } else {
          produce void
        },
      }

      produce void
    },
  }

  // Default port omitted on serialize (http 80)
  match url.parseAbsolute(input: "http://example.com:80/y") {
    Err(e) => try Err(TestFailure(message: "default http port parse failed: " + inspect(e))),
    Ok(u) => {
      match u.port {
        None => void,
        Some(v) => try Err(TestFailure(message: "default http port must be omitted from record: " + inspect(v))),
      }
      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => try Err(TestFailure(message: "serialize http default port failed: " + inspect(e))),
        Ok(s) => if (!(s == "http://example.com/y")) {
          produce try Err(TestFailure(message: "assertion failed"))
        } else {
          produce void
        },
      }

      produce void
    },
  }

  // Credentials roundtrip (username:password@)
  match url.parseAbsolute(input: "https://user:pass@example.com/secret") {
    Err(e) => try Err(TestFailure(message: "credentials parse failed: " + inspect(e))),
    Ok(u) => {
      if (!(u.username == "user")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(u.password == "pass")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => try Err(TestFailure(message: "serialize credentials failed: " + inspect(e))),
        Ok(s) => if (!(s == "https://user:pass@example.com/secret")) {
          produce try Err(TestFailure(message: "assertion failed"))
        } else {
          produce void
        },
      }
      produce void
    },
  }

  // Path . / .. normalization
  match url.parseAbsolute(input: "http://ex.com/a/b/../c/./d") {
    Err(e) => try Err(TestFailure(message: "path normalize parse failed: " + inspect(e))),
    Ok(u) => if (!match url.pathname(url: u) {
      Ok(s) => s == "/a/c/d",
      Err(_) => {
        produce false
      },
    }) {
      produce try Err(TestFailure(message: "assertion failed"))
    } else {
      produce void
    },
  }

  // Percent-encoded .. segment normalizes
  match url.parseAbsolute(input: "http://ex.com/a/b/%2e%2e/c") {
    Err(e) => try Err(TestFailure(message: "%2e%2e path parse failed: " + inspect(e))),
    Ok(u) => if (!match url.pathname(url: u) {
      Ok(s) => s == "/a/c",
      Err(_) => {
        produce false
      },
    }) {
      produce try Err(TestFailure(message: "assertion failed"))
    } else {
      produce void
    },
  }

  // Relative resolve with base
  match url.parseAbsolute(input: "https://example.com/dir/page") {
    Err(e) => try Err(TestFailure(message: "base parse failed: " + inspect(e))),
    Ok(base) => match url.parse(input: "../other?q=1", base: Some(base)) {
      Err(e) => try Err(TestFailure(message: "relative parse failed: " + inspect(e))),
      Ok(u) => {
        if (!match url.pathname(url: u) {
          Ok(s) => s == "/other",
          Err(_) => {
            produce false
          },
        }) {
          try Err(TestFailure(message: "assertion failed"))
        }

        if (!(url.search(url: u) == "?q=1")) {
          try Err(TestFailure(message: "assertion failed"))
        }

        if (!match url.hostString(url: u) {
          Ok(s) => s == "example.com",
          Err(_) => {
            produce false
          },
        }) {
          try Err(TestFailure(message: "assertion failed"))
        }

        produce void
      },
    },
  }

  // IPv4 host
  match url.parseAbsolute(input: "http://127.0.0.1/hi") {
    Err(e) => try Err(TestFailure(message: "ipv4 parse failed: " + inspect(e))),
    Ok(u) => if (!match url.hostString(url: u) {
      Ok(s) => s == "127.0.0.1",
      Err(_) => {
        produce false
      },
    }) {
      produce try Err(TestFailure(message: "assertion failed"))
    } else {
      produce void
    },
  }

  // IPv6 host
  match url.parseAbsolute(input: "http://[::1]/") {
    Err(e) => try Err(TestFailure(message: "ipv6 parse failed: " + inspect(e))),
    Ok(u) => if (!match url.hostString(url: u) {
      Ok(s) => s == "[::1]",
      Err(_) => {
        produce false
      },
    }) {
      produce try Err(TestFailure(message: "assertion failed"))
    } else {
      produce void
    },
  }

  // Percent-encoded path segment preserved / encoded
  match url.parseAbsolute(input: "http://ex.com/a%20b") {
    Err(e) => try Err(TestFailure(message: "percent path parse failed: " + inspect(e))),
    Ok(u) => if (!match url.pathname(url: u) {
      Ok(s) => s == "/a%20b",
      Err(_) => {
        produce false
      },
    }) {
      produce try Err(TestFailure(message: "assertion failed"))
    } else {
      produce void
    },
  }

  // Failure: empty host for https
  match url.parseAbsolute(input: "https://#frag") {
    Ok(v) => try Err(TestFailure(message: "expected host-missing failure: " + inspect(v))),
    Err(_) => {
      produce void
    },
  }

  // Failure: bad port
  match url.parseAbsolute(input: "http://ex.com:99999/") {
    Ok(v) => try Err(TestFailure(message: "expected port-out-of-range: " + inspect(v))),
    Err(_) => {
      produce void
    },
  }

  // Request-target origin-form
  match url.parseRequestTarget(target: "/health?x=1") {
    Err(e) => try Err(TestFailure(message: "origin-form failed: " + inspect(e))),
    Ok(t) => {
      if (!(t.path == "/health")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(t.query == "x=1")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      produce void
    },
  }

  // Origin-form path-only (no query)
  match url.parseRequestTarget(target: "/health") {
    Err(e) => try Err(TestFailure(message: "origin-form path-only failed: " + inspect(e))),
    Ok(t) => {
      if (!(t.path == "/health")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(t.query == "")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      produce void
    },
  }

  // Origin-form rejects network-path //… (request-smuggling / open-redirect risk)
  match url.parseRequestTarget(target: "//evil.com/") {
    Ok(v) => try Err(TestFailure(message: "expected // origin-form rejection: " + inspect(v))),
    Err(e) => match e {
      UrlInvalidRequestTarget => void,
      _ => try Err(TestFailure(message: "expected UrlInvalidRequestTarget for //evil.com/")),
    },
  }

  // Origin-form rejects /\… (backslash network-path lookalike)
  match url.parseRequestTarget(target: "/\\evil") {
    Ok(v) => try Err(TestFailure(message: "expected /\\ origin-form rejection: " + inspect(v))),
    Err(e) => match e {
      UrlInvalidRequestTarget => void,
      _ => try Err(TestFailure(message: "expected UrlInvalidRequestTarget for /\\evil")),
    },
  }

  // Empty target is not origin-form (no leading /) and is not a valid absolute URL
  match url.parseRequestTarget(target: "") {
    Ok(v) => try Err(TestFailure(message: "expected empty request-target rejection: " + inspect(v))),
    Err(_) => {
      produce void
    },
  }

  // Origin-form with query still rejects //
  match url.parseRequestTarget(target: "//evil.com/?q=1") {
    Ok(v) => try Err(TestFailure(message: "expected //…?query origin-form rejection: " + inspect(v))),
    Err(e) => match e {
      UrlInvalidRequestTarget => void,
      _ => try Err(TestFailure(message: "expected UrlInvalidRequestTarget for //evil.com/?q=1")),
    },
  }

  // Origin-form with .. normalization via synthetic parse
  match url.parseRequestTarget(target: "/a/b/../c") {
    Err(e) => try Err(TestFailure(message: "origin-form normalize failed: " + inspect(e))),
    Ok(t) => {
      if (!(t.path == "/a/c")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(t.query == "")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      produce void
    },
  }

  // Asterisk-form
  match url.parseRequestTarget(target: "*") {
    Err(e) => try Err(TestFailure(message: "asterisk-form failed: " + inspect(e))),
    Ok(t) => {
      if (!(t.path == "*")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(t.query == "")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      produce void
    },
  }

  // Absolute-form request-target
  match url.parseRequestTarget(target: "http://example.com/hello?a=1") {
    Err(e) => try Err(TestFailure(message: "absolute-form failed: " + inspect(e))),
    Ok(t) => {
      if (!(t.path == "/hello")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      if (!(t.query == "a=1")) {
        try Err(TestFailure(message: "assertion failed"))
      }

      produce void
    },
  }

  // Host-missing error variant
  match url.parseAbsolute(input: "https://#frag") {
    Ok(v) => try Err(TestFailure(message: "expected host-missing failure (variant): " + inspect(v))),
    Err(e) => match e {
      UrlHostMissing => void,
      _ => try Err(TestFailure(message: "expected UrlHostMissing")),
    },
  }

  // Port-out-of-range error variant
  match url.parseAbsolute(input: "http://ex.com:99999/") {
    Ok(v) => try Err(TestFailure(message: "expected port-out-of-range (variant): " + inspect(v))),
    Err(e) => match e {
      UrlPortOutOfRange => void,
      _ => try Err(TestFailure(message: "expected UrlPortOutOfRange")),
    },
  }

  log.info(message: "url demo ok")

  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
