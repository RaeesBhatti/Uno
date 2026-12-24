// Runtime smoke checks for pkg:web/url_pattern (URL Pattern Phase 1).
import "uno:dict"
import "uno:option"
import "pkg:web/url_pattern" as pattern
import { Matched, MatchFailed, NoMatch, UrlPatternInit } from "pkg:web/url_pattern"
import "pkg:web/url_pattern/parts" as parts
import { CaseSensitive, EncodeIdentity } from "pkg:web/url_pattern/parts"

export function main(): Int {
  // Pathname-only style via full constructor string
  match pattern.create(
    input: "https://example.com/:category/*",
    baseURL: None,
    options: CaseSensitive,
  ) {
    Err(e) => panic("create pattern failed: " + inspect(e)),
    Ok(pat) => {
      match pattern.exec(pattern: pat, input: "https://example.com/products/shoes", baseURL: None) {
        None => panic("expected match for /products/shoes"),
        Some(r) => {
          if (!(r.pathname.input == "/products/shoes")) {
            panic("assertion failed")
          }

          match dict.get(dict: r.pathname.groups, key: "category") {
            None => panic("missing category group"),
            Some(v) => if (!(v == "products")) {
              produce panic("assertion failed")
            } else {
              produce void
            },
          }
          produce void
        },
      }

      match pattern.exec(pattern: pat, input: "https://example.com/", baseURL: None) {
        None => void,
        Some(v) => panic("bare / must not match :category/*: " + inspect(v)),
      }

      match pattern.exec(pattern: pat, input: "http://example.com/products/x", baseURL: None) {
        None => void,
        Some(v) => panic("http must not match https pattern: " + inspect(v)),
      }

      produce void
    },
  }

  // Explicit init
  match pattern.createFromInit(
    init: UrlPatternInit(
      protocol: Some("https"),
      username: Some("*"),
      password: Some("*"),
      hostname: Some("example.com"),
      port: Some(""),
      pathname: Some("/:id"),
      search: Some("*"),
      hash: Some("*"),
      baseURL: None,
    ),
    options: CaseSensitive,
  ) {
    Err(e) => panic("createFromInit failed: " + inspect(e)),
    Ok(pat) => match pattern.exec(pattern: pat, input: "https://example.com/42", baseURL: None) {
      None => panic("expected /:id match"),
      Some(r) => match dict.get(dict: r.pathname.groups, key: "id") {
        None => panic("missing id"),
        Some(v) => {
          if (!(v == "42")) {
            panic("assertion failed")
          }

          produce void
        },
      },
    },
  }

  // Fixed path
  match pattern.create(input: "https://example.com/about", baseURL: None, options: CaseSensitive) {
    Err(e) => panic("fixed create failed: " + inspect(e)),
    Ok(pat) => {
      match pattern.matchUrlString(pattern: pat, input: "https://example.com/about", baseURL: None) {
        NoMatch => panic("about should match"),
        MatchFailed(c) => panic("about match failed: " + inspect(c)),
        Matched(_) => {
          produce void
        },
      }
      match pattern.matchUrlString(
        pattern: pat,
        input: "https://example.com/about/extra",
        baseURL: None,
      ) {
        NoMatch => void,
        MatchFailed(c) => panic("extra match failed: " + inspect(c)),
        Matched(v) => panic("extra path must not match fixed about: " + inspect(v)),
      }

      produce void
    },
  }

  // Part-level parse of :name
  match parts.parsePatternString(
    input: "/:foo/bar",
    options: parts.pathnameOptions(ignoreCase: CaseSensitive),
    encodeKind: EncodeIdentity,
  ) {
    Err(e) => panic("parsePatternString failed: " + inspect(e)),
    Ok(plist) => match parts.matchParts(
      parts: plist,
      input: "/hi/bar",
      options: parts.pathnameOptions(ignoreCase: CaseSensitive),
    ) {
      None => panic("part match failed"),
      Some(g) => match dict.get(dict: g, key: "foo") {
        None => panic("no foo"),
        Some(v) => {
          if (!(v == "hi")) {
            panic("assertion failed")
          }

          produce void
        },
      },
    },
  }

  return 0
}
