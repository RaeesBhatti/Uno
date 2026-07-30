//! In-process LSP handshake and feature tests (no real stdio process).

use std::io::Cursor;

use serde_json::{Value, json};

use super::protocol::{Position, read_message, write_message};
use super::server;

fn encode(msg: &Value) -> Vec<u8> {
    let body = serde_json::to_vec(msg).unwrap();
    let mut buf = Vec::new();
    write_message(&mut buf, &body).unwrap();
    buf
}

fn run_session(input_msgs: &[Value]) -> Vec<Value> {
    let mut input = Vec::new();
    for m in input_msgs {
        input.extend(encode(m));
    }
    let mut reader = Cursor::new(input);
    let mut writer = Vec::new();
    server::run(&mut reader, &mut writer).unwrap();
    decode_all(&writer)
}

fn decode_all(bytes: &[u8]) -> Vec<Value> {
    let mut cursor = Cursor::new(bytes.to_vec());
    let mut out = Vec::new();
    while let Some(body) = read_message(&mut cursor).unwrap() {
        out.push(serde_json::from_slice(&body).unwrap());
    }
    out
}

#[test]
fn initialize_handshake_and_shutdown() {
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "processId": null,
                "rootUri": null,
                "capabilities": {},
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "method": "initialized",
            "params": {}
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "shutdown",
            "params": null
        }),
        json!({
            "jsonrpc": "2.0",
            "method": "exit"
        }),
    ]);
    assert!(msgs.len() >= 2, "{msgs:?}");
    let init = &msgs[0];
    assert_eq!(init["id"], 1);
    assert_eq!(init["result"]["capabilities"]["positionEncoding"], "utf-16");
    assert_eq!(
        init["result"]["capabilities"]["textDocumentSync"]["change"],
        1
    );
    assert_eq!(init["result"]["serverInfo"]["name"], "ono-lsp");
    let shutdown = msgs.iter().find(|m| m["id"] == 2).unwrap();
    assert_eq!(shutdown["result"], Value::Null);
}

#[test]
fn request_before_initialize_is_error() {
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "textDocument/hover",
            "params": {
                "textDocument": { "uri": "file:///x.ono" },
                "position": { "line": 0, "character": 0 }
            }
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    assert_eq!(msgs.len(), 1);
    assert_eq!(msgs[0]["error"]["code"], -32002);
}

#[test]
fn did_open_publishes_diagnostics() {
    let src = "let x = ;\n";
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": "file:///tmp/bad.ono",
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "shutdown",
            "params": null
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    let diags = msgs
        .iter()
        .find(|m| m["method"] == "textDocument/publishDiagnostics")
        .expect("expected publishDiagnostics");
    let list = diags["params"]["diagnostics"].as_array().unwrap();
    assert!(!list.is_empty(), "{diags}");
    assert_eq!(diags["params"]["uri"], "file:///tmp/bad.ono");
    assert!(list.iter().any(|d| d["source"] == "ono"), "{list:?}");
}

#[test]
fn formatting_returns_text_edit() {
    let src = "let x=1\n";
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": "file:///tmp/fmt.ono",
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 3,
            "method": "textDocument/formatting",
            "params": {
                "textDocument": { "uri": "file:///tmp/fmt.ono" },
                "options": { "tabSize": 2, "insertSpaces": true }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "shutdown",
            "params": null
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    let fmt = msgs.iter().find(|m| m["id"] == 3).unwrap();
    let edits = fmt["result"].as_array().unwrap();
    assert_eq!(edits.len(), 1, "{fmt}");
    assert_eq!(edits[0]["newText"], "let x = 1\n");
}

#[test]
fn hover_and_definition_and_symbols() {
    let src = "function add(a: Int, b: Int): Int {\n  a + b\n}\nlet total = add(a: 1, b: 2)\n";
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": "file:///tmp/hov.ono",
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        // Hover on `add` in the call (line 3).
        json!({
            "jsonrpc": "2.0",
            "id": 10,
            "method": "textDocument/hover",
            "params": {
                "textDocument": { "uri": "file:///tmp/hov.ono" },
                "position": { "line": 3, "character": 13 }
            }
        }),
        // Definition of `add` in the call.
        json!({
            "jsonrpc": "2.0",
            "id": 11,
            "method": "textDocument/definition",
            "params": {
                "textDocument": { "uri": "file:///tmp/hov.ono" },
                "position": { "line": 3, "character": 13 }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 12,
            "method": "textDocument/documentSymbol",
            "params": {
                "textDocument": { "uri": "file:///tmp/hov.ono" }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 13,
            "method": "textDocument/completion",
            "params": {
                "textDocument": { "uri": "file:///tmp/hov.ono" },
                "position": { "line": 1, "character": 2 }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "shutdown",
            "params": null
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);

    let hov = msgs.iter().find(|m| m["id"] == 10).unwrap();
    let hover_text = hov["result"]["contents"]["value"].as_str().unwrap_or("");
    assert!(
        hover_text.contains("function add") || hover_text.contains("add"),
        "{hov}"
    );

    let def = msgs.iter().find(|m| m["id"] == 11).unwrap();
    assert_eq!(def["result"]["uri"], "file:///tmp/hov.ono");
    assert_eq!(def["result"]["range"]["start"]["line"], 0);

    let syms = msgs.iter().find(|m| m["id"] == 12).unwrap();
    let arr = syms["result"].as_array().unwrap();
    let names: Vec<&str> = arr.iter().filter_map(|s| s["name"].as_str()).collect();
    assert!(names.contains(&"add"), "{names:?}");
    assert!(names.contains(&"total"), "{names:?}");

    let comp = msgs.iter().find(|m| m["id"] == 13).unwrap();
    let labels: Vec<&str> = comp["result"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|c| c["label"].as_str())
        .collect();
    assert!(labels.contains(&"function"), "{labels:?}");
    assert!(labels.contains(&"add"), "{labels:?}");
    assert!(labels.contains(&"a") || labels.contains(&"b"), "{labels:?}");
}

#[test]
fn analysis_path_from_uri() {
    assert_eq!(
        super::analysis::path_from_uri("file:///Users/x/a.ono"),
        "/Users/x/a.ono"
    );
    assert_eq!(
        super::analysis::path_from_uri("file:///tmp/has%20space.ono"),
        "/tmp/has space.ono"
    );
}

/// Byte offset of the first occurrence of `needle` in `src`.
fn byte_of(src: &str, needle: &str) -> u32 {
    src.find(needle).expect(needle) as u32
}

fn position_of(src: &str, needle: &str) -> Position {
    let byte = byte_of(src, needle);
    let mut line = 0u32;
    let mut col = 0u32;
    for (i, ch) in src.char_indices() {
        if i as u32 >= byte {
            break;
        }
        if ch == '\n' {
            line += 1;
            col = 0;
        } else {
            // LSP UTF-16 code units (ASCII-only fixtures).
            col += 1;
        }
    }
    Position {
        line,
        character: col,
    }
}

#[test]
fn field_completion_after_dot_on_shape() {
    // `e.` after list-pattern binding of Entry should offer `key` / `value`,
    // not keywords (screenshot regression).
    let src = r#"export type Entry<K, V> = Entry(key: K, value: V)

function foldInsert<K, V>(of: List<Entry<K, V>>, into: Entry<K, V>): Entry<K, V> {
  return match of {
    [] => into,
    [e, ...rest] => insert(of: into, key: e., value: e.value),
  }
}

function insert<K, V>(of: Entry<K, V>, key: K, value: V): Entry<K, V> {
  return Entry(key, value)
}
"#;
    // Position of the incomplete field after `e.` in `key: e.`
    let line = src
        .lines()
        .position(|l| l.contains("key: e."))
        .expect("target line");
    let line_text = src.lines().nth(line).unwrap();
    let character = line_text.find("key: e.").unwrap() + "key: e.".len();
    let pos = Position {
        line: line as u32,
        character: character as u32,
    };

    let doc = super::analysis::Document {
        uri: "file:///tmp/field_complete.ono".into(),
        version: 1,
        text: src.into(),
    };
    let items = super::analysis::completion_in_workspace(None, &doc, pos);
    let labels: Vec<&str> = items.iter().map(|i| i.label.as_str()).collect();
    assert!(
        labels.contains(&"key") && labels.contains(&"value"),
        "expected shape fields, got {labels:?}"
    );
    assert!(
        !labels.contains(&"function") && !labels.contains(&"async"),
        "field context must not spam keywords: {labels:?}"
    );
}

#[test]
fn module_export_completion_after_dot() {
    let src = r#"import "ono:list"

function main(): Int {
  let xs = list.
  return 0
}
"#;
    let line = src.lines().position(|l| l.contains("list.")).unwrap();
    let line_text = src.lines().nth(line).unwrap();
    let character = line_text.find("list.").unwrap() + "list.".len();
    let pos = Position {
        line: line as u32,
        character: character as u32,
    };
    let doc = super::analysis::Document {
        uri: "file:///tmp/mod_complete.ono".into(),
        version: 1,
        text: src.into(),
    };
    let items = super::analysis::completion_in_workspace(None, &doc, pos);
    let labels: Vec<&str> = items.iter().map(|i| i.label.as_str()).collect();
    assert!(
        labels.contains(&"map") || labels.contains(&"length") || labels.contains(&"prepend"),
        "expected list exports after list., got {labels:?}"
    );
    assert!(
        !labels.contains(&"function") && !labels.contains(&"async"),
        "module. context must not spam keywords: {labels:?}"
    );
}

#[test]
fn after_dot_does_not_fall_through_to_keywords() {
    // Unknown base type after `.` → empty list, not keywords.
    let src = r#"function main(): Int {
  let n: Int = 1
  let x = n.
  return 0
}
"#;
    let line = src.lines().position(|l| l.contains("n.")).unwrap();
    let line_text = src.lines().nth(line).unwrap();
    let character = line_text.find("n.").unwrap() + "n.".len();
    let pos = Position {
        line: line as u32,
        character: character as u32,
    };
    let doc = super::analysis::Document {
        uri: "file:///tmp/int_dot.ono".into(),
        version: 1,
        text: src.into(),
    };
    let items = super::analysis::completion_in_workspace(None, &doc, pos);
    let labels: Vec<&str> = items.iter().map(|i| i.label.as_str()).collect();
    assert!(
        !labels.contains(&"function") && !labels.contains(&"let"),
        "Int. must not offer keywords: {labels:?}"
    );
}

fn hover_session(uri: &str, src: &str, position: Position) -> String {
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": uri,
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 10,
            "method": "textDocument/hover",
            "params": {
                "textDocument": { "uri": uri },
                "position": {
                    "line": position.line,
                    "character": position.character
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "shutdown",
            "params": null
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    let hov = msgs.iter().find(|m| m["id"] == 10).unwrap();
    hov["result"]["contents"]["value"]
        .as_str()
        .unwrap_or("")
        .to_string()
}

#[test]
fn hover_match_residual_binding_is_string() {
    let src = r#"type Method =
  | Get
  | Other(name: String)

function parseMethod(of: String): Method {
  match of {
    "GET" => return Get,
    other => return Other(name: other),
  }
}
"#;
    let pos = position_of(src, "other =>");
    let text = hover_session("file:///tmp/hover_match.ono", src, pos);
    assert!(
        text.contains("other") && text.contains("String"),
        "expected other: String, got: {text}"
    );
}

#[test]
fn hover_function_param_is_annotated_type() {
    let src = r#"function parseMethod(of: String): String {
  return of
}
"#;
    // Hover on the use of `of` in the body.
    let pos = position_of(src, "return of");
    let pos = Position {
        line: pos.line,
        character: pos.character + "return ".len() as u32,
    };
    let text = hover_session("file:///tmp/hover_param.ono", src, pos);
    assert!(
        text.contains("String"),
        "expected String for param `of`, got: {text}"
    );
}

#[test]
fn hover_local_let_is_int() {
    let src = r#"function main(): Int {
  let x = 1
  return x
}
"#;
    let pos = position_of(src, "x = 1");
    let text = hover_session("file:///tmp/hover_let.ono", src, pos);
    assert!(
        text.contains("x") && text.contains("Int"),
        "expected x: Int, got: {text}"
    );
}

#[test]
fn hover_at_trailing_edge_of_ident_still_shows_type() {
    // Cursor often sits just past the last character of a token (half-open end).
    // That must still resolve the binding type, not fall back to bare `` `name` ``.
    let src = r#"function main(): Int {
  let asIpv4 = 1
  return asIpv4
}
"#;
    let byte = byte_of(src, "asIpv4 =") + "asIpv4".len() as u32; // exclusive end
    let mut line = 0u32;
    let mut col = 0u32;
    for (i, ch) in src.char_indices() {
        if i as u32 >= byte {
            break;
        }
        if ch == '\n' {
            line += 1;
            col = 0;
        } else {
            col += 1;
        }
    }
    let pos = Position {
        line,
        character: col,
    };
    let text = hover_session("file:///tmp/hover_edge.ono", src, pos);
    assert!(
        text.contains("asIpv4") && text.contains("Int") && !text.trim().eq("`asIpv4`"),
        "expected asIpv4: Int at trailing edge, got: {text}"
    );
}

#[test]
fn hover_module_let_shows_inferred_type() {
    // Unannotated module-level let must show the checker type, not bare `let name`.
    let src = r#"
let digits = {
  "0": 0,
  "1": 1,
}
export function main(): Option<Int> {
  return digits["0"]
}
"#;
    let pos = position_of(src, "digits =");
    let text = hover_session("file:///tmp/hover_mod_let.ono", src, pos);
    assert!(
        text.contains("digits") && text.contains("Record<") && text.contains("Int"),
        "expected digits: Record<String, Int> = {{ … }}, got: {text}"
    );
}

#[test]
fn hover_keyword_still_works() {
    let src = "function add(a: Int, b: Int): Int {\n  return a + b\n}\n";
    let pos = position_of(src, "function");
    let text = hover_session("file:///tmp/hover_kw.ono", src, pos);
    assert!(
        text.contains("function") && text.contains("Declare"),
        "expected keyword docs, got: {text}"
    );
}

#[test]
fn hover_produce_keyword() {
    let src = r#"function f(x: Option<Int>): Int {
  return match x {
    None => 0,
    Some(n) => {
      produce n
    },
  }
}
"#;
    let pos = position_of(src, "produce");
    let text = hover_session("file:///tmp/hover_produce.ono", src, pos);
    assert!(
        text.contains("produce") && (text.contains("expression block") || text.contains("Yield")),
        "expected produce keyword docs, got: {text}"
    );
}

#[test]
fn hover_top_level_function_still_works() {
    let src =
        "function add(a: Int, b: Int): Int {\n  return a + b\n}\nlet total = add(a: 1, b: 2)\n";
    // Hover on `add` in the call (same as existing integration test).
    let pos = position_of(src, "add(a:");
    let text = hover_session("file:///tmp/hover_fn.ono", src, pos);
    assert!(
        text.contains("function add") || text.contains("add"),
        "expected hover for add, got: {text}"
    );
}

#[test]
fn hover_module_name_is_not_call_result_type() {
    // `string` in `string.length(...)` must not hover as `Int` (the call result).
    let src = r#"import "ono:string"

export function f(of: String): Int {
  return string.length(of: of)
}
"#;
    let pos = position_of(src, "string.length");
    let text = hover_session("file:///tmp/hover_mod.ono", src, pos);
    assert!(
        !text.contains("Int") || text.contains("module") || text.contains("import"),
        "module head must not show call result Int alone, got: {text}"
    );
    assert!(
        text.contains("string") && (text.contains("import") || text.contains("module")),
        "expected module/import hover, got: {text}"
    );
}

#[test]
fn hover_adt_shows_full_constructor_shape() {
    let src = r#"export type Response =
  | Response(status: Int, reason: String, contentType: String, body: String)

export function formatResponse(of: Response): String { return of.body }
"#;
    // Hover on the type annotation `Response` in the parameter list.
    let pos = position_of(src, "of: Response");
    // position_of points at start of needle; advance to the type name.
    let pos = Position {
        line: pos.line,
        character: pos.character + "of: ".len() as u32,
    };
    let text = hover_session("file:///tmp/hover_adt.ono", src, pos);
    assert!(
        text.contains("type Response")
            && text.contains("status: Int")
            && text.contains("reason: String")
            && text.contains("contentType: String")
            && text.contains("body: String"),
        "expected full Response shape, got: {text}"
    );
}

#[test]
fn hover_and_symbols_for_adt_subset() {
    // R-ADT-SUBSET: hover shows `{ Ctor, … } of Parent`; symbols list members.
    let src = r#"type HttpMethod = Get | Head | Post | Delete

type CacheableHttp = { Get, Head } of HttpMethod

export function handle(m: CacheableHttp): Int {
  return match m {
    Get => 1,
    Head => 2,
  }
}
"#;
    let pos = position_of(src, "m: CacheableHttp");
    let pos = Position {
        line: pos.line,
        character: pos.character + "m: ".len() as u32,
    };
    let text = hover_session("file:///tmp/hover_subset.ono", src, pos);
    assert!(
        text.contains("type CacheableHttp")
            && text.contains("{ Get, Head } of HttpMethod")
            && text.contains("R-ADT-SUBSET"),
        "expected subset hover, got: {text}"
    );

    // Document symbols include the subset and its listed constructors.
    use super::analysis::{Document, document_symbols};
    let doc = Document {
        uri: "file:///tmp/hover_subset.ono".into(),
        version: 1,
        text: src.into(),
    };
    let symbols = document_symbols(&doc);
    let subset = symbols
        .iter()
        .find(|s| s.name == "CacheableHttp")
        .expect("CacheableHttp symbol");
    assert!(
        subset
            .detail
            .as_deref()
            .is_some_and(|d| d.contains("Get") && d.contains("Head") && d.contains("HttpMethod")),
        "subset detail: {:?}",
        subset.detail
    );
    let child_names: Vec<&str> = subset.children.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(child_names, vec!["Get", "Head"], "subset children: {child_names:?}");
}

#[test]
fn position_round_trip_ascii() {
    use super::protocol::{byte_to_position, position_to_byte};
    let text = "let x = 1\nlet y = 2\n";
    for (byte, line, ch) in [(0u32, 0u32, 0u32), (4, 0, 4), (10, 1, 0), (14, 1, 4)] {
        let pos = byte_to_position(text, byte);
        assert_eq!(
            pos,
            Position {
                line,
                character: ch
            }
        );
        assert_eq!(position_to_byte(text, pos), Some(byte));
    }
}

fn handshake() -> [Value; 2] {
    [
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
    ]
}

fn shutdown_exit() -> [Value; 2] {
    [
        json!({
            "jsonrpc": "2.0",
            "id": 99,
            "method": "shutdown",
            "params": null
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]
}

#[test]
fn multi_file_import_diagnostics_across_open_buffers() {
    // Two open buffers: lib exports `answer`, main imports and uses it.
    // Without multi-file analysis, main would report module-not-found (E0502).
    let dir = std::env::temp_dir().join(format!("ono_lsp_mf_{}", std::process::id()));
    let _ = std::fs::create_dir_all(&dir);
    let lib_path = dir.join("lib.ono");
    let main_path = dir.join("main.ono");
    let lib_uri = format!("file://{}", lib_path.display());
    let main_uri = format!("file://{}", main_path.display());
    let lib_src = "export function answer(unused: Int): Int {\n  42\n}\n";
    let main_src = "import \"file:./lib.ono\" as lib\nlet x = lib.answer()\n";
    // Paths need to exist so module-key canonicalize aligns with import resolution.
    std::fs::write(&lib_path, lib_src).unwrap();
    std::fs::write(&main_path, main_src).unwrap();

    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": lib_uri,
                "languageId": "ono",
                "version": 1,
                "text": lib_src
            }
        }
    }));
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": main_uri,
                "languageId": "ono",
                "version": 1,
                "text": main_src
            }
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let diags: Vec<&Value> = out
        .iter()
        .filter(|m| m["method"] == "textDocument/publishDiagnostics")
        .collect();
    assert!(
        diags.len() >= 2,
        "expected diagnostics for both open docs, got {diags:?}"
    );
    // After both opens, the latest publish for main must not report E0502 module-not-found.
    let main_diag = diags
        .iter()
        .rev()
        .find(|m| m["params"]["uri"] == main_uri)
        .expect("main diagnostics");
    let list = main_diag["params"]["diagnostics"].as_array().unwrap();
    let codes: Vec<&str> = list.iter().filter_map(|d| d["code"].as_str()).collect();
    assert!(
        !codes.iter().any(|c| *c == "E0502"),
        "multi-file open buffers should resolve import; got codes {codes:?} full={main_diag}"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn definition_jumps_to_module_export() {
    // `list.map` → definition of `map` in lib/std/ono/list.ono
    let src = r#"import "ono:list"

function main(): Int {
  let xs: List<Int> = []
  let _ = list.map(of: xs, transform: (n: Int) => n)
  return 0
}
"#;
    let doc = super::analysis::Document {
        uri: "file:///tmp/def_mod.ono".into(),
        version: 1,
        text: src.into(),
    };
    // Position on `map` in `list.map`
    let line = src.lines().position(|l| l.contains("list.map")).unwrap();
    let line_text = src.lines().nth(line).unwrap();
    let character = line_text.find("list.map").unwrap() + "list.".len();
    let pos = Position {
        line: line as u32,
        character: character as u32,
    };
    let loc =
        super::analysis::definition_in_workspace(None, &doc, pos).expect("definition of list.map");
    assert!(
        loc.uri.contains("list.ono") || loc.uri.contains("std/ono/list"),
        "expected jump into list.ono, got {}",
        loc.uri
    );
}

#[test]
fn definition_jumps_to_shape_field() {
    let src = r#"export type Entry = Entry(key: String, value: Int)

function f(e: Entry): String {
  return e.key
}
"#;
    let doc = super::analysis::Document {
        uri: "file:///tmp/def_field.ono".into(),
        version: 1,
        text: src.into(),
    };
    let line = src.lines().position(|l| l.contains("e.key")).unwrap();
    let line_text = src.lines().nth(line).unwrap();
    let character = line_text.find("e.key").unwrap() + "e.".len();
    let pos = Position {
        line: line as u32,
        character: character as u32,
    };
    let loc =
        super::analysis::definition_in_workspace(None, &doc, pos).expect("definition of e.key");
    assert_eq!(
        loc.range.start.line, 0,
        "field key should be defined on the type line: {loc:?}"
    );
}

#[test]
fn definition_jumps_to_local_function() {
    let src = "function add(a: Int, b: Int): Int {\n  return a + b\n}\nfunction main(): Int {\n  return add(a: 1, b: 2)\n}\n";
    let doc = super::analysis::Document {
        uri: "file:///tmp/def_local.ono".into(),
        version: 1,
        text: src.into(),
    };
    // `add` in the call on line 4
    let pos = Position {
        line: 4,
        character: 9,
    };
    let loc = super::analysis::definition_in_workspace(None, &doc, pos).expect("definition of add");
    assert_eq!(loc.range.start.line, 0);
}

#[test]
fn references_finds_def_and_use() {
    let src = "function add(a: Int, b: Int): Int {\n  a + b\n}\nlet total = add(a: 1, b: 2)\n";
    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "file:///tmp/refs.ono",
                "languageId": "ono",
                "version": 1,
                "text": src
            }
        }
    }));
    // Cursor on `add` in the call (line 3).
    msgs.push(json!({
        "jsonrpc": "2.0",
        "id": 20,
        "method": "textDocument/references",
        "params": {
            "textDocument": { "uri": "file:///tmp/refs.ono" },
            "position": { "line": 3, "character": 13 },
            "context": { "includeDeclaration": true }
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let resp = out.iter().find(|m| m["id"] == 20).unwrap();
    let locs = resp["result"].as_array().expect("references result array");
    assert!(locs.len() >= 2, "expected def + use, got {locs:?}");
    assert!(
        locs.iter().any(|l| l["range"]["start"]["line"] == 0),
        "expected declaration on line 0: {locs:?}"
    );
    assert!(
        locs.iter().any(|l| l["range"]["start"]["line"] == 3),
        "expected use on line 3: {locs:?}"
    );
}

#[test]
fn rename_rewrites_references() {
    let src = "function add(a: Int, b: Int): Int {\n  a + b\n}\nlet total = add(a: 1, b: 2)\n";
    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "file:///tmp/ren.ono",
                "languageId": "ono",
                "version": 1,
                "text": src
            }
        }
    }));
    msgs.push(json!({
        "jsonrpc": "2.0",
        "id": 21,
        "method": "textDocument/rename",
        "params": {
            "textDocument": { "uri": "file:///tmp/ren.ono" },
            "position": { "line": 3, "character": 13 },
            "newName": "sum"
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let resp = out.iter().find(|m| m["id"] == 21).unwrap();
    let edits = resp["result"]["changes"]["file:///tmp/ren.ono"]
        .as_array()
        .expect("workspace edit changes");
    assert!(edits.len() >= 2, "expected ≥2 rename edits, got {edits:?}");
    assert!(edits.iter().all(|e| e["newText"] == "sum"), "{edits:?}");
}

#[test]
fn semantic_tokens_legend_and_full_non_empty() {
    let src = "function add(a: Int, b: Int): Int {\n  a + b\n}\n// trailing\n";
    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "file:///tmp/sem.ono",
                "languageId": "ono",
                "version": 1,
                "text": src
            }
        }
    }));
    msgs.push(json!({
        "jsonrpc": "2.0",
        "id": 22,
        "method": "textDocument/semanticTokens/full",
        "params": {
            "textDocument": { "uri": "file:///tmp/sem.ono" }
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let init = out.iter().find(|m| m["id"] == 1).unwrap();
    let legend = &init["result"]["capabilities"]["semanticTokensProvider"]["legend"];
    let types = legend["tokenTypes"].as_array().unwrap();
    assert!(types.iter().any(|t| t == "function"), "{legend}");
    assert!(types.iter().any(|t| t == "constant"), "{legend}");
    assert!(types.iter().any(|t| t == "keyword"), "{legend}");
    assert!(types.iter().any(|t| t == "comment"), "{legend}");
    assert_eq!(
        init["result"]["capabilities"]["semanticTokensProvider"]["full"],
        true
    );

    let resp = out.iter().find(|m| m["id"] == 22).unwrap();
    let data = resp["result"]["data"].as_array().unwrap();
    assert!(
        !data.is_empty() && data.len() % 5 == 0,
        "expected non-empty relative token stream (5-tuples), got {data:?}"
    );
}

/// Absolute token after decoding LSP relative semantic-token stream.
#[derive(Debug, Clone)]
#[allow(dead_code)]
struct SemTok {
    line: u32,
    start: u32,
    length: u32,
    type_name: String,
    text: String,
}

fn decode_semantic_tokens(src: &str, data: &[Value], legend: &[Value]) -> Vec<SemTok> {
    let lines: Vec<&str> = src.split('\n').collect();
    let mut out = Vec::new();
    let mut line = 0u32;
    let mut start = 0u32;
    let mut i = 0;
    while i + 4 < data.len() {
        let d_line = data[i].as_u64().unwrap() as u32;
        let d_start = data[i + 1].as_u64().unwrap() as u32;
        let len = data[i + 2].as_u64().unwrap() as u32;
        let ty = data[i + 3].as_u64().unwrap() as usize;
        // data[i+4] = modifiers (ignored)
        if d_line > 0 {
            line += d_line;
            start = d_start;
        } else {
            start += d_start;
        }
        let type_name = legend
            .get(ty)
            .and_then(|v| v.as_str())
            .unwrap_or("?")
            .to_string();
        let text = lines
            .get(line as usize)
            .map(|l| {
                let s = start as usize;
                let e = (start + len) as usize;
                l.get(s..e.min(l.len())).unwrap_or("").to_string()
            })
            .unwrap_or_default();
        out.push(SemTok {
            line,
            start,
            length: len,
            type_name,
            text,
        });
        i += 5;
    }
    out
}

fn tokens_named<'a>(tokens: &'a [SemTok], name: &str) -> Vec<&'a SemTok> {
    tokens.iter().filter(|t| t.text == name).collect()
}

fn assert_all_named(tokens: &[SemTok], name: &str, expected_type: &str) {
    let hits = tokens_named(tokens, name);
    assert!(
        !hits.is_empty(),
        "no semantic token with text `{name}` in {tokens:#?}"
    );
    for t in &hits {
        assert_eq!(
            t.type_name, expected_type,
            "`{name}` at {}:{} must be `{expected_type}`, got `{}` (full token {t:?})",
            t.line, t.start, t.type_name
        );
    }
}

/// Constructors (Ok / Some / None) must not share the semantic `function` type
/// with real functions — Zed overlays semantic tokens on tree-sitter highlights.
///
/// Validates **by identifier text**, not only “some token of each kind exists”.
#[test]
fn semantic_tokens_constructors_are_constant_not_function() {
    // Mirrors the http.ono shape: function calls vs Ok/Err/Some/None/BadRequest.
    let src = "\
type ParseError = BadRequest(message: String) | Other
type Box = Ok(Int) | None
function contentLengthValue(values: List<String>): Result<Int, ParseError> {
  return match values {
    [] => Ok(0),
    [only] => Some(only),
    _ => Err(BadRequest(message: \"x\")),
  }
}
function requireBodyLength(body: String, expected: Int): Result<Int, ParseError> {
  return Ok(0)
}
";
    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "file:///tmp/sem_ctor.ono",
                "languageId": "ono",
                "version": 1,
                "text": src
            }
        }
    }));
    msgs.push(json!({
        "jsonrpc": "2.0",
        "id": 221,
        "method": "textDocument/semanticTokens/full",
        "params": {
            "textDocument": { "uri": "file:///tmp/sem_ctor.ono" }
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let init = out.iter().find(|m| m["id"] == 1).unwrap();
    let legend = init["result"]["capabilities"]["semanticTokensProvider"]["legend"]["tokenTypes"]
        .as_array()
        .unwrap();
    assert!(
        legend.iter().any(|t| t == "constant"),
        "legend must advertise constant: {legend:?}"
    );

    let resp = out.iter().find(|m| m["id"] == 221).unwrap();
    let data = resp["result"]["data"].as_array().unwrap();
    assert!(
        !data.is_empty() && data.len() % 5 == 0,
        "relative token stream: {data:?}"
    );

    let tokens = decode_semantic_tokens(src, data, legend);

    // Functions (decls + would be same type for calls)
    assert_all_named(&tokens, "contentLengthValue", "function");
    assert_all_named(&tokens, "requireBodyLength", "function");

    // Types in annotations / type decls — not function
    assert_all_named(&tokens, "ParseError", "type");
    assert_all_named(&tokens, "Box", "type");
    assert_all_named(&tokens, "Result", "type");
    assert_all_named(&tokens, "List", "type");
    assert_all_named(&tokens, "String", "type");
    assert_all_named(&tokens, "Int", "type");

    // ADT constructors — constant everywhere (defs, patterns, values)
    assert_all_named(&tokens, "BadRequest", "constant");
    assert_all_named(&tokens, "Other", "constant");
    assert_all_named(&tokens, "Ok", "constant");
    assert_all_named(&tokens, "None", "constant");
    assert_all_named(&tokens, "Some", "constant");
    assert_all_named(&tokens, "Err", "constant");

    // Hard negative: no constructor text may be classified as function
    for name in ["Ok", "Err", "Some", "None", "BadRequest", "Other"] {
        for t in tokens_named(&tokens, name) {
            assert_ne!(
                t.type_name, "function",
                "constructor `{name}` must not be semantic function: {t:?}"
            );
        }
    }
    // Hard negative: function names must not be constant
    for name in ["contentLengthValue", "requireBodyLength"] {
        for t in tokens_named(&tokens, name) {
            assert_ne!(
                t.type_name, "constant",
                "function `{name}` must not be constant: {t:?}"
            );
            assert_ne!(
                t.type_name, "type",
                "function `{name}` must not be type: {t:?}"
            );
        }
    }
}

/// `list` in `list.append` is a module binder → semantic `variable.special`
/// (One Light: namespace == variable, so namespace is invisible there).
#[test]
fn semantic_tokens_module_path_is_variable_special() {
    let src = "\
import \"ono:list\"
function f(xs: List<Int>): List<Int> {
  return list.append(item: 1, onto: xs)
}
";
    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "file:///tmp/sem_ns.ono",
                "languageId": "ono",
                "version": 1,
                "text": src
            }
        }
    }));
    msgs.push(json!({
        "jsonrpc": "2.0",
        "id": 222,
        "method": "textDocument/semanticTokens/full",
        "params": {
            "textDocument": { "uri": "file:///tmp/sem_ns.ono" }
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let init = out.iter().find(|m| m["id"] == 1).unwrap();
    let legend = init["result"]["capabilities"]["semanticTokensProvider"]["legend"]["tokenTypes"]
        .as_array()
        .unwrap();
    assert!(
        legend.iter().any(|t| t == "variable.special"),
        "legend must advertise variable.special: {legend:?}"
    );

    let resp = out.iter().find(|m| m["id"] == 222).unwrap();
    let data = resp["result"]["data"].as_array().unwrap();
    let tokens = decode_semantic_tokens(src, data, legend);

    assert_all_named(&tokens, "list", "variable.special");
    assert_all_named(&tokens, "append", "function");
    assert_all_named(&tokens, "f", "function");
    for t in tokens_named(&tokens, "list") {
        assert_ne!(
            t.type_name, "variable",
            "module path must not be plain variable: {t:?}"
        );
        assert_ne!(
            t.type_name, "function",
            "module path must not be function: {t:?}"
        );
        assert_ne!(
            t.type_name, "namespace",
            "module path must not use namespace (One Light collision): {t:?}"
        );
    }
}

#[test]
fn code_action_does_not_crash() {
    let src = "let x = 1\n";
    let mut msgs: Vec<Value> = handshake().to_vec();
    msgs.push(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "file:///tmp/ca.ono",
                "languageId": "ono",
                "version": 1,
                "text": src
            }
        }
    }));
    msgs.push(json!({
        "jsonrpc": "2.0",
        "id": 23,
        "method": "textDocument/codeAction",
        "params": {
            "textDocument": { "uri": "file:///tmp/ca.ono" },
            "range": {
                "start": { "line": 0, "character": 0 },
                "end": { "line": 0, "character": 9 }
            },
            "context": { "diagnostics": [] }
        }
    }));
    msgs.extend(shutdown_exit());

    let out = run_session(&msgs);
    let resp = out.iter().find(|m| m["id"] == 23).unwrap();
    assert!(resp.get("error").is_none(), "{resp}");
    assert!(
        resp["result"].is_array(),
        "codeAction must return an array (possibly empty): {resp}"
    );
}

#[test]
fn initialize_advertises_new_providers() {
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    let caps = &msgs[0]["result"]["capabilities"];
    assert_eq!(caps["referencesProvider"], true);
    assert_eq!(caps["renameProvider"]["prepareProvider"], true);
    assert!(
        caps["codeActionProvider"]["codeActionKinds"]
            .as_array()
            .unwrap()
            .iter()
            .any(|k| k == "quickfix")
    );
    assert_eq!(caps["semanticTokensProvider"]["full"], true);
    assert_eq!(caps["documentHighlightProvider"], true);
}

#[test]
fn document_highlight_sibling_returns_and_produces() {
    // Nested if does not create a new return/produce frame — siblings at the
    // same exit level. Different functions / match arms are different frames.
    let src = r#"function f(x: Int): Int {
  if (x < 0) {
    if (x < -10) {
      return -1
    }
    return 0
  }
  return x
}

function g(x: Option<Int>): Int {
  return match x {
    None => {
      produce 99
    },
    Some(n) => {
      if (n < 0) {
        produce 0
      }
      produce n
    },
  }
}
"#;
    let uri = "file:///tmp/hl.ono";
    let ret_pos = position_of(src, "return 0");
    let prod_pos = position_of(src, "produce 0");
    let other_arm_pos = position_of(src, "produce 99");
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": uri,
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": ret_pos.line, "character": ret_pos.character }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 3,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": prod_pos.line, "character": prod_pos.character }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 4,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": other_arm_pos.line, "character": other_arm_pos.character }
            }
        }),
        json!({ "jsonrpc": "2.0", "id": 5, "method": "shutdown", "params": null }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);

    let ret_hl = msgs.iter().find(|m| m["id"] == 2).unwrap();
    assert!(ret_hl.get("error").is_none(), "{ret_hl}");
    let ret_arr = ret_hl["result"]
        .as_array()
        .expect("return highlights array");
    assert_eq!(
        ret_arr.len(),
        3,
        "all three returns in f (nested ifs are same frame), not g: {ret_arr:?}"
    );

    let prod_hl = msgs.iter().find(|m| m["id"] == 3).unwrap();
    assert!(prod_hl.get("error").is_none(), "{prod_hl}");
    let prod_arr = prod_hl["result"]
        .as_array()
        .expect("produce highlights array");
    assert_eq!(
        prod_arr.len(),
        2,
        "produce 0 and produce n in Some arm only (if is transparent): {prod_arr:?}"
    );

    let other_hl = msgs.iter().find(|m| m["id"] == 4).unwrap();
    assert!(other_hl.get("error").is_none(), "{other_hl}");
    let other_arr = other_hl["result"]
        .as_array()
        .expect("other-arm produce highlights");
    assert_eq!(
        other_arr.len(),
        1,
        "produce 99 is alone in the None arm — not a sibling of Some's produces: {other_arr:?}"
    );
}

#[test]
fn document_highlight_if_else_chain() {
    let src = r#"function f(x: Int): Int {
  if (x < 0) {
    return 0
  } else if (x == 0) {
    return 1
  } else {
    return x
  }
}
"#;
    let uri = "file:///tmp/hl_if.ono";
    let if_pos = position_of(src, "if (x < 0)");
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": uri,
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": if_pos.line, "character": if_pos.character }
            }
        }),
        json!({ "jsonrpc": "2.0", "id": 3, "method": "shutdown", "params": null }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    let hl = msgs.iter().find(|m| m["id"] == 2).unwrap();
    assert!(hl.get("error").is_none(), "{hl}");
    let arr = hl["result"].as_array().expect("if-chain highlights");
    // if + else + if + else = 4 keyword tokens in the chain
    assert_eq!(arr.len(), 4, "if/else-if/else chain keywords: {arr:?}");
}

#[test]
fn document_highlight_tightest_scope_match_and_await() {
    // `match` = that construct's keyword + arm `=>` (not nested matches);
    // `await` = same callable, not the other function.
    let src = r#"async function f(x: Option<Int>): AsyncResult<Int, String> {
  let a = await t1
  return match x {
    None => {
      produce match y {
        _ => 0,
      }
    },
    Some(n) => {
      produce n
    },
  }
}

async function g(unused: Int): AsyncResult<Int, String> {
  let b = await t2
  return Ok(b)
}
"#;
    let uri = "file:///tmp/hl_scope.ono";
    let outer_match = position_of(src, "match x");
    let inner_match = position_of(src, "match y");
    let await_f = position_of(src, "await t1");
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": uri,
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": outer_match.line, "character": outer_match.character }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 3,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": inner_match.line, "character": inner_match.character }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 4,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": await_f.line, "character": await_f.character }
            }
        }),
        json!({ "jsonrpc": "2.0", "id": 5, "method": "shutdown", "params": null }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);

    let outer_hl = msgs.iter().find(|m| m["id"] == 2).unwrap();
    assert!(outer_hl.get("error").is_none(), "{outer_hl}");
    let outer_arr = outer_hl["result"].as_array().expect("outer match");
    // Outer match: `match` + `=>` for None arm + `=>` for Some arm.
    // Nested match y's `match`/`=>` are a different construct (not included).
    assert_eq!(
        outer_arr.len(),
        3,
        "outer match keyword + two arm => : {outer_arr:?}"
    );

    let inner_hl = msgs.iter().find(|m| m["id"] == 3).unwrap();
    assert!(inner_hl.get("error").is_none(), "{inner_hl}");
    let inner_arr = inner_hl["result"].as_array().expect("inner match");
    // Inner match: `match` + one `=>` for `_` arm only.
    assert_eq!(
        inner_arr.len(),
        2,
        "inner match keyword + one arm => : {inner_arr:?}"
    );

    let await_hl = msgs.iter().find(|m| m["id"] == 4).unwrap();
    assert!(await_hl.get("error").is_none(), "{await_hl}");
    let await_arr = await_hl["result"].as_array().expect("await highlights");
    assert_eq!(
        await_arr.len(),
        1,
        "await t1 only in f — not await t2 in g: {await_arr:?}"
    );
}

#[test]
fn document_highlight_match_bar_arms() {
    // Bar-form match: highlight `match`, each leading `|`, and each `=>`.
    let src = r#"function f(x: Option<Int>): Int {
  return match x | None => 0 | Some(n) => n
}
"#;
    let uri = "file:///tmp/hl_bar_match.ono";
    let match_pos = position_of(src, "match x");
    let msgs = run_session(&[
        json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": { "processId": null, "rootUri": null, "capabilities": {} }
        }),
        json!({ "jsonrpc": "2.0", "method": "initialized", "params": {} }),
        json!({
            "jsonrpc": "2.0",
            "method": "textDocument/didOpen",
            "params": {
                "textDocument": {
                    "uri": uri,
                    "languageId": "ono",
                    "version": 1,
                    "text": src
                }
            }
        }),
        json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "textDocument/documentHighlight",
            "params": {
                "textDocument": { "uri": uri },
                "position": { "line": match_pos.line, "character": match_pos.character }
            }
        }),
        json!({ "jsonrpc": "2.0", "id": 3, "method": "shutdown", "params": null }),
        json!({ "jsonrpc": "2.0", "method": "exit" }),
    ]);
    let hl = msgs.iter().find(|m| m["id"] == 2).unwrap();
    assert!(hl.get("error").is_none(), "{hl}");
    let arr = hl["result"].as_array().expect("bar match highlights");
    // match + 2× `|` + 2× `=>` = 5
    assert_eq!(
        arr.len(),
        5,
        "bar match: keyword + two | + two => : {arr:?}"
    );
}
