//! Synchronous stdio LSP server loop.

use std::io::{self, BufRead, BufReader, Write};

use serde_json::Value;

use super::analysis::{
    code_actions, completion_in_workspace, definition_in_workspace, document_highlights,
    document_symbols, format_document, hover_in_workspace, prepare_rename,
    publishable_diagnostics_workspace, references, rename, semantic_tokens_full,
    signature_help_in_workspace, DocumentStore,
};
use super::protocol::{
    self, params_as, server_capabilities, write_message, CodeActionParams,
    DidChangeTextDocumentParams, DidCloseTextDocumentParams, DidOpenTextDocumentParams,
    IncomingMessage, NotificationMessage, PublishDiagnosticsParams, ReferenceParams, RenameParams,
    RequestId, ResponseMessage, TextDocumentPositionParams, INVALID_PARAMS, INVALID_REQUEST,
    METHOD_NOT_FOUND, PARSE_ERROR, REQUEST_FAILED, SERVER_NOT_INITIALIZED,
};

/// Server lifecycle state.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// Waiting for `initialize`.
    Boot,
    /// `initialize` answered; waiting for `initialized` notification.
    Initializing,
    /// Fully running.
    Running,
    /// `shutdown` received; waiting for `exit`.
    Shutdown,
}

/// Run the LSP server on the given reader/writer until `exit` or EOF.
///
/// Returns `Ok(())` on a clean `exit` notification (after shutdown) or clean
/// EOF. IO / protocol hard failures return `Err`.
pub fn run(reader: &mut impl BufRead, writer: &mut impl Write) -> io::Result<()> {
    let mut phase = Phase::Boot;
    let mut store = DocumentStore::new();

    loop {
        let Some(body) = protocol::read_message(reader)? else {
            // Clean EOF.
            return Ok(());
        };
        let msg: IncomingMessage = match serde_json::from_slice(&body) {
            Ok(m) => m,
            Err(e) => {
                // JSON-RPC parse error — no id available.
                let err = ResponseMessage {
                    jsonrpc: "2.0",
                    id: RequestId::Number(0),
                    result: None,
                    error: Some(protocol::ResponseError {
                        code: PARSE_ERROR,
                        message: format!("parse error: {e}"),
                        data: None,
                    }),
                };
                // Best-effort; id 0 is a last resort when the envelope is garbage.
                send_response(writer, &err)?;
                continue;
            }
        };

        match (msg.id.clone(), msg.method.as_deref()) {
            // ── requests ──
            (Some(id), Some(method)) => {
                let response = handle_request(
                    &mut phase,
                    &mut store,
                    writer,
                    id,
                    method,
                    msg.params,
                )?;
                if let Some(resp) = response {
                    send_response(writer, &resp)?;
                }
            }
            // ── notifications ──
            (None, Some(method)) => {
                let should_exit = handle_notification(
                    &mut phase,
                    &mut store,
                    writer,
                    method,
                    msg.params,
                )?;
                if should_exit {
                    return Ok(());
                }
            }
            // Malformed: id without method, or empty.
            (Some(id), None) => {
                send_response(
                    writer,
                    &ResponseMessage::failure(id, INVALID_REQUEST, "missing method"),
                )?;
            }
            (None, None) => {
                // Drop empty noise.
            }
        }
    }
}

/// Convenience: run on process stdin/stdout.
pub fn run_stdio() -> io::Result<()> {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut reader = BufReader::new(stdin.lock());
    let mut writer = stdout.lock();
    run(&mut reader, &mut writer)
}

fn send_response(writer: &mut impl Write, resp: &ResponseMessage) -> io::Result<()> {
    let body = serde_json::to_vec(resp).map_err(|e| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("serialize response: {e}"),
        )
    })?;
    write_message(writer, &body)
}

fn send_notification(
    writer: &mut impl Write,
    method: &'static str,
    params: Value,
) -> io::Result<()> {
    let note = NotificationMessage::new(method, params);
    let body = serde_json::to_vec(&note).map_err(|e| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("serialize notification: {e}"),
        )
    })?;
    write_message(writer, &body)
}

fn handle_request(
    phase: &mut Phase,
    store: &mut DocumentStore,
    writer: &mut impl Write,
    id: RequestId,
    method: &str,
    params: Value,
) -> io::Result<Option<ResponseMessage>> {
    match method {
        "initialize" => {
            if *phase != Phase::Boot {
                return Ok(Some(ResponseMessage::failure(
                    id,
                    INVALID_REQUEST,
                    "initialize already received",
                )));
            }
            *phase = Phase::Initializing;
            let result = server_capabilities();
            let value = serde_json::to_value(result).map_err(|e| {
                io::Error::new(io::ErrorKind::InvalidData, format!("serialize init: {e}"))
            })?;
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "shutdown" => {
            if *phase == Phase::Boot {
                return Ok(Some(ResponseMessage::failure(
                    id,
                    SERVER_NOT_INITIALIZED,
                    "server not initialized",
                )));
            }
            *phase = Phase::Shutdown;
            Ok(Some(ResponseMessage::success(id, Value::Null)))
        }
        _ if *phase == Phase::Boot => Ok(Some(ResponseMessage::failure(
            id,
            SERVER_NOT_INITIALIZED,
            "server not initialized",
        ))),
        _ if *phase == Phase::Shutdown => Ok(Some(ResponseMessage::failure(
            id,
            INVALID_REQUEST,
            "server is shut down",
        ))),
        "textDocument/hover" => {
            let p: TextDocumentPositionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store.get(&p.text_document.uri).and_then(|doc| {
                hover_in_workspace(Some(store), doc, p.position)
            });
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/definition" => {
            let p: TextDocumentPositionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store
                .get(&p.text_document.uri)
                .and_then(|doc| definition_in_workspace(Some(store), doc, p.position));
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/documentSymbol" => {
            let uri = match params
                .get("textDocument")
                .and_then(|t| t.get("uri"))
                .and_then(|u| u.as_str())
            {
                Some(u) => u.to_string(),
                None => {
                    return Ok(Some(ResponseMessage::failure(
                        id,
                        INVALID_PARAMS,
                        "missing textDocument.uri",
                    )));
                }
            };
            let result = store
                .get(&uri)
                .map(document_symbols)
                .unwrap_or_default();
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/documentHighlight" => {
            let p: TextDocumentPositionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store
                .get(&p.text_document.uri)
                .map(|doc| document_highlights(doc, p.position))
                .unwrap_or_default();
            let value = serde_json::to_value(result).unwrap_or(Value::Array(vec![]));
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/completion" => {
            let p: TextDocumentPositionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store
                .get(&p.text_document.uri)
                .map(|doc| completion_in_workspace(Some(store), doc, p.position))
                .unwrap_or_default();
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/formatting" => {
            let uri = match params
                .get("textDocument")
                .and_then(|t| t.get("uri"))
                .and_then(|u| u.as_str())
            {
                Some(u) => u.to_string(),
                None => {
                    return Ok(Some(ResponseMessage::failure(
                        id,
                        INVALID_PARAMS,
                        "missing textDocument.uri",
                    )));
                }
            };
            let Some(doc) = store.get(&uri) else {
                return Ok(Some(ResponseMessage::success(id, Value::Array(vec![]))));
            };
            match format_document(doc) {
                Ok(edits) => {
                    let value = serde_json::to_value(edits).unwrap_or(Value::Array(vec![]));
                    Ok(Some(ResponseMessage::success(id, value)))
                }
                Err(e) => Ok(Some(ResponseMessage::failure(id, REQUEST_FAILED, e))),
            }
        }
        "textDocument/signatureHelp" => {
            let p: TextDocumentPositionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store
                .get(&p.text_document.uri)
                .and_then(|doc| signature_help_in_workspace(Some(store), doc, p.position));
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/references" => {
            let p: ReferenceParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let locs = references(
                store,
                &p.text_document.uri,
                p.position,
                p.context.include_declaration,
            );
            let value = serde_json::to_value(locs).unwrap_or(Value::Array(vec![]));
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/rename" => {
            let p: RenameParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = rename(store, &p.text_document.uri, p.position, &p.new_name);
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/prepareRename" => {
            let p: TextDocumentPositionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store
                .get(&p.text_document.uri)
                .and_then(|doc| prepare_rename(doc, p.position));
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/codeAction" => {
            let p: CodeActionParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => return Ok(Some(ResponseMessage::failure(id, INVALID_PARAMS, e))),
            };
            let result = store
                .get(&p.text_document.uri)
                .map(|doc| code_actions(doc, p.range, &p.context.diagnostics))
                .unwrap_or_default();
            let value = serde_json::to_value(result).unwrap_or(Value::Array(vec![]));
            Ok(Some(ResponseMessage::success(id, value)))
        }
        "textDocument/semanticTokens/full" => {
            let uri = match params
                .get("textDocument")
                .and_then(|t| t.get("uri"))
                .and_then(|u| u.as_str())
            {
                Some(u) => u.to_string(),
                None => {
                    return Ok(Some(ResponseMessage::failure(
                        id,
                        INVALID_PARAMS,
                        "missing textDocument.uri",
                    )));
                }
            };
            let result = store.get(&uri).map(semantic_tokens_full);
            let value = serde_json::to_value(result).unwrap_or(Value::Null);
            Ok(Some(ResponseMessage::success(id, value)))
        }
        // Client capability probes / ignored optional requests.
        "$/cancelRequest" => Ok(Some(ResponseMessage::success(id, Value::Null))),
        _ => {
            let _ = writer; // reserved for future request→client traffic
            Ok(Some(ResponseMessage::failure(
                id,
                METHOD_NOT_FOUND,
                format!("method not found: {method}"),
            )))
        }
    }
}

/// Returns `true` when the server should exit the main loop.
fn handle_notification(
    phase: &mut Phase,
    store: &mut DocumentStore,
    writer: &mut impl Write,
    method: &str,
    params: Value,
) -> io::Result<bool> {
    match method {
        "exit" => {
            // Exit is allowed at any phase; non-zero process exit is the
            // caller's concern when shutdown was not received. We always
            // stop the loop cleanly here.
            return Ok(true);
        }
        "initialized" => {
            if *phase == Phase::Initializing {
                *phase = Phase::Running;
            }
            // Drop if unexpected — never crash.
            return Ok(false);
        }
        // Pre-initialize notifications (except exit) are dropped.
        _ if *phase == Phase::Boot => return Ok(false),
        "textDocument/didOpen" => {
            let p: DidOpenTextDocumentParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => {
                    // Law 4: never silent — log via window/logMessage.
                    let _ = send_notification(
                        writer,
                        "window/logMessage",
                        serde_json::json!({
                            "type": 1,
                            "message": format!("didOpen ignored: {e}"),
                        }),
                    );
                    return Ok(false);
                }
            };
            store.open(
                p.text_document.uri.clone(),
                p.text_document.version,
                p.text_document.text,
            );
            publish_all_diags(writer, store)?;
        }
        "textDocument/didChange" => {
            let p: DidChangeTextDocumentParams = match params_as(params) {
                Ok(p) => p,
                Err(e) => {
                    let _ = send_notification(
                        writer,
                        "window/logMessage",
                        serde_json::json!({
                            "type": 1,
                            "message": format!("didChange ignored: {e}"),
                        }),
                    );
                    return Ok(false);
                }
            };
            // Full document sync: last change's text wins. Range edits with
            // full `text` replacement are treated the same when range is set
            // but we only accept the text payload (advertised Full sync).
            let Some(change) = p.content_changes.last() else {
                let _ = send_notification(
                    writer,
                    "window/logMessage",
                    serde_json::json!({
                        "type": 2,
                        "message": "didChange with empty contentChanges",
                    }),
                );
                return Ok(false);
            };
            if change.range.is_some() {
                // Incremental not advertised; still apply text if client sends
                // a full body with a range (some clients do whole-doc + range).
                // For true partial range edits we refuse silently? Law 4: log.
                // If the client sends range+text for a partial edit, applying
                // `text` as full document would corrupt — only accept when the
                // range covers the whole document OR range is absent.
                // Safer: require Full (no range). Log and skip partial.
                let _ = send_notification(
                    writer,
                    "window/logMessage",
                    serde_json::json!({
                        "type": 2,
                        "message": "ono lsp uses full document sync; ignoring ranged didChange",
                    }),
                );
                return Ok(false);
            }
            if !store.change_full(&p.text_document.uri, p.text_document.version, change.text.clone())
            {
                // Unknown doc — open implicitly so diagnostics still work.
                store.open(
                    p.text_document.uri.clone(),
                    p.text_document.version,
                    change.text.clone(),
                );
            }
            // Re-analyze all open docs so dependents refresh.
            publish_all_diags(writer, store)?;
        }
        "textDocument/didClose" => {
            let p: DidCloseTextDocumentParams = match params_as(params) {
                Ok(p) => p,
                Err(_) => return Ok(false),
            };
            store.close(&p.text_document.uri);
            // Clear diagnostics for the closed document.
            let params = PublishDiagnosticsParams {
                uri: p.text_document.uri,
                version: None,
                diagnostics: Vec::new(),
            };
            let value = serde_json::to_value(params).unwrap_or(Value::Null);
            send_notification(writer, "textDocument/publishDiagnostics", value)?;
            // Remaining open docs may depend on the closed buffer — refresh.
            if !store.is_empty() {
                publish_all_diags(writer, store)?;
            }
        }
        // Ignore client noise: cancel, setTrace, etc.
        "$/cancelRequest" | "$/setTrace" | "workspace/didChangeConfiguration" => {}
        other => {
            let _ = send_notification(
                writer,
                "window/logMessage",
                serde_json::json!({
                    "type": 3,
                    "message": format!("ignored notification: {other}"),
                }),
            );
        }
    }
    Ok(false)
}

fn publish_all_diags(writer: &mut impl Write, store: &DocumentStore) -> io::Result<()> {
    for (uri, version, diagnostics) in publishable_diagnostics_workspace(store) {
        let params = PublishDiagnosticsParams {
            uri,
            version: Some(version),
            diagnostics,
        };
        let value = serde_json::to_value(params).map_err(|e| {
            io::Error::new(
                io::ErrorKind::InvalidData,
                format!("serialize diagnostics: {e}"),
            )
        })?;
        send_notification(writer, "textDocument/publishDiagnostics", value)?;
    }
    Ok(())
}
