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

export function main(): Int {
  // Absolute URL with port, path, query, fragment
  match url.parseAbsolute(input: "https://example.com:8080/a/b?x=1#h") {
    Err(e) => panic("parse absolute failed: " + inspect(e)),
    Ok(u) => {
      if (!(u.scheme == "https")) {
        panic("assertion failed")
      }

      if (!match url.pathname(url: u) {
        Ok(s) => s == "/a/b",
        Err(e) => {
          e
          produce false
        },
      }) {
        panic("assertion failed")
      }

      if (!(url.search(url: u) == "?x=1")) {
        panic("assertion failed")
      }

      if (!match url.hostString(url: u) {
        Ok(s) => s == "example.com",
        Err(e) => {
          e
          produce false
        },
      }) {
        panic("assertion failed")
      }

      match u.port {
        Some(8080) => true,
        _ => panic("expected port 8080"),
      }
      match url.serialize(url: u, fragment: IncludeFragment) {
        Err(e) => panic("serialize with fragment failed: " + inspect(e)),
        Ok(s) => if (!(s == "https://example.com:8080/a/b?x=1#h")) {
          produce panic("assertion failed")
        } else {
          produce true
        },
      }
      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => panic("serialize without fragment failed: " + inspect(e)),
        Ok(noFrag) => if (!(noFrag == "https://example.com:8080/a/b?x=1")) {
          produce panic("assertion failed")
        } else {
          produce true
        },
      }

      produce 0
    },
  }

  // Default port omitted on serialize (https 443)
  match url.parseAbsolute(input: "https://example.com:443/x") {
    Err(e) => panic("default port parse failed: " + inspect(e)),
    Ok(u) => {
      match u.port {
        None => true,
        Some(v) => panic("default https port must be omitted from record: " + inspect(v)),
      }
      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => panic("serialize https default port failed: " + inspect(e)),
        Ok(s) => if (!(s == "https://example.com/x")) {
          produce panic("assertion failed")
        } else {
          produce true
        },
      }

      produce 0
    },
  }

  // Default port omitted on serialize (http 80)
  match url.parseAbsolute(input: "http://example.com:80/y") {
    Err(e) => panic("default http port parse failed: " + inspect(e)),
    Ok(u) => {
      match u.port {
        None => true,
        Some(v) => panic("default http port must be omitted from record: " + inspect(v)),
      }
      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => panic("serialize http default port failed: " + inspect(e)),
        Ok(s) => if (!(s == "http://example.com/y")) {
          produce panic("assertion failed")
        } else {
          produce true
        },
      }

      produce 0
    },
  }

  // Credentials roundtrip (username:password@)
  match url.parseAbsolute(input: "https://user:pass@example.com/secret") {
    Err(e) => panic("credentials parse failed: " + inspect(e)),
    Ok(u) => {
      if (!(u.username == "user")) {
        panic("assertion failed")
      }

      if (!(u.password == "pass")) {
        panic("assertion failed")
      }

      match url.serialize(url: u, fragment: ExcludeFragment) {
        Err(e) => panic("serialize credentials failed: " + inspect(e)),
        Ok(s) => if (!(s == "https://user:pass@example.com/secret")) {
          produce panic("assertion failed")
        } else {
          produce true
        },
      }
      produce 0
    },
  }

  // Path . / .. normalization
  match url.parseAbsolute(input: "http://ex.com/a/b/../c/./d") {
    Err(e) => panic("path normalize parse failed: " + inspect(e)),
    Ok(u) => if (!match url.pathname(url: u) {
      Ok(s) => s == "/a/c/d",
      Err(e) => {
        e
        produce false
      },
    }) {
      produce panic("assertion failed")
    } else {
      produce true
    },
  }

  // Percent-encoded .. segment normalizes
  match url.parseAbsolute(input: "http://ex.com/a/b/%2e%2e/c") {
    Err(e) => panic("%2e%2e path parse failed: " + inspect(e)),
    Ok(u) => if (!match url.pathname(url: u) {
      Ok(s) => s == "/a/c",
      Err(e) => {
        e
        produce false
      },
    }) {
      produce panic("assertion failed")
    } else {
      produce true
    },
  }

  // Relative resolve with base
  match url.parseAbsolute(input: "https://example.com/dir/page") {
    Err(e) => panic("base parse failed: " + inspect(e)),
    Ok(base) => match url.parse(input: "../other?q=1", base: Some(base)) {
      Err(e) => panic("relative parse failed: " + inspect(e)),
      Ok(u) => {
        if (!match url.pathname(url: u) {
          Ok(s) => s == "/other",
          Err(e) => {
            e
            produce false
          },
        }) {
          panic("assertion failed")
        }

        if (!(url.search(url: u) == "?q=1")) {
          panic("assertion failed")
        }

        if (!match url.hostString(url: u) {
          Ok(s) => s == "example.com",
          Err(e) => {
            e
            produce false
          },
        }) {
          panic("assertion failed")
        }

        produce 0
      },
    },
  }

  // IPv4 host
  match url.parseAbsolute(input: "http://127.0.0.1/hi") {
    Err(e) => panic("ipv4 parse failed: " + inspect(e)),
    Ok(u) => if (!match url.hostString(url: u) {
      Ok(s) => s == "127.0.0.1",
      Err(e) => {
        e
        produce false
      },
    }) {
      produce panic("assertion failed")
    } else {
      produce true
    },
  }

  // IPv6 host
  match url.parseAbsolute(input: "http://[::1]/") {
    Err(e) => panic("ipv6 parse failed: " + inspect(e)),
    Ok(u) => if (!match url.hostString(url: u) {
      Ok(s) => s == "[::1]",
      Err(e) => {
        e
        produce false
      },
    }) {
      produce panic("assertion failed")
    } else {
      produce true
    },
  }

  // Percent-encoded path segment preserved / encoded
  match url.parseAbsolute(input: "http://ex.com/a%20b") {
    Err(e) => panic("percent path parse failed: " + inspect(e)),
    Ok(u) => if (!match url.pathname(url: u) {
      Ok(s) => s == "/a%20b",
      Err(e) => {
        e
        produce false
      },
    }) {
      produce panic("assertion failed")
    } else {
      produce true
    },
  }

  // Failure: empty host for https
  match url.parseAbsolute(input: "https://#frag") {
    Ok(v) => panic("expected host-missing failure: " + inspect(v)),
    Err(e) => {
      e
      produce true
    },
  }

  // Failure: bad port
  match url.parseAbsolute(input: "http://ex.com:99999/") {
    Ok(v) => panic("expected port-out-of-range: " + inspect(v)),
    Err(e) => {
      e
      produce true
    },
  }

  // Request-target origin-form
  match url.parseRequestTarget(target: "/health?x=1") {
    Err(e) => panic("origin-form failed: " + inspect(e)),
    Ok(t) => {
      if (!(t.path == "/health")) {
        panic("assertion failed")
      }

      if (!(t.query == "x=1")) {
        panic("assertion failed")
      }

      produce 0
    },
  }

  // Origin-form path-only (no query)
  match url.parseRequestTarget(target: "/health") {
    Err(e) => panic("origin-form path-only failed: " + inspect(e)),
    Ok(t) => {
      if (!(t.path == "/health")) {
        panic("assertion failed")
      }

      if (!(t.query == "")) {
        panic("assertion failed")
      }

      produce 0
    },
  }

  // Origin-form rejects network-path //… (request-smuggling / open-redirect risk)
  match url.parseRequestTarget(target: "//evil.com/") {
    Ok(v) => panic("expected // origin-form rejection: " + inspect(v)),
    Err(e) => match e {
      UrlInvalidRequestTarget => true,
      _ => panic("expected UrlInvalidRequestTarget for //evil.com/"),
    },
  }

  // Origin-form rejects /\… (backslash network-path lookalike)
  match url.parseRequestTarget(target: "/\\evil") {
    Ok(v) => panic("expected /\\ origin-form rejection: " + inspect(v)),
    Err(e) => match e {
      UrlInvalidRequestTarget => true,
      _ => panic("expected UrlInvalidRequestTarget for /\\evil"),
    },
  }

  // Empty target is not origin-form (no leading /) and is not a valid absolute URL
  match url.parseRequestTarget(target: "") {
    Ok(v) => panic("expected empty request-target rejection: " + inspect(v)),
    Err(e) => {
      e
      produce true
    },
  }

  // Origin-form with query still rejects //
  match url.parseRequestTarget(target: "//evil.com/?q=1") {
    Ok(v) => panic("expected //…?query origin-form rejection: " + inspect(v)),
    Err(e) => match e {
      UrlInvalidRequestTarget => true,
      _ => panic("expected UrlInvalidRequestTarget for //evil.com/?q=1"),
    },
  }

  // Origin-form with .. normalization via synthetic parse
  match url.parseRequestTarget(target: "/a/b/../c") {
    Err(e) => panic("origin-form normalize failed: " + inspect(e)),
    Ok(t) => {
      if (!(t.path == "/a/c")) {
        panic("assertion failed")
      }

      if (!(t.query == "")) {
        panic("assertion failed")
      }

      produce 0
    },
  }

  // Asterisk-form
  match url.parseRequestTarget(target: "*") {
    Err(e) => panic("asterisk-form failed: " + inspect(e)),
    Ok(t) => {
      if (!(t.path == "*")) {
        panic("assertion failed")
      }

      if (!(t.query == "")) {
        panic("assertion failed")
      }

      produce 0
    },
  }

  // Absolute-form request-target
  match url.parseRequestTarget(target: "http://example.com/hello?a=1") {
    Err(e) => panic("absolute-form failed: " + inspect(e)),
    Ok(t) => {
      if (!(t.path == "/hello")) {
        panic("assertion failed")
      }

      if (!(t.query == "a=1")) {
        panic("assertion failed")
      }

      produce 0
    },
  }

  // Host-missing error variant
  match url.parseAbsolute(input: "https://#frag") {
    Ok(v) => panic("expected host-missing failure (variant): " + inspect(v)),
    Err(e) => match e {
      UrlHostMissing => true,
      _ => panic("expected UrlHostMissing"),
    },
  }

  // Port-out-of-range error variant
  match url.parseAbsolute(input: "http://ex.com:99999/") {
    Ok(v) => panic("expected port-out-of-range (variant): " + inspect(v)),
    Err(e) => match e {
      UrlPortOutOfRange => true,
      _ => panic("expected UrlPortOutOfRange"),
    },
  }

  log.info(message: "url demo ok")

  return 0
}
