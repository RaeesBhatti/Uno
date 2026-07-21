//! `ono lsp` — Language Server Protocol 3.17 subset over stdio.
//!
//! Reuses lexer / parser / check / fmt. JSON-RPC framing is hand-rolled;
//! message bodies use `serde_json` (DECISIONS.md R-LSP-1). No async runtime.

mod analysis;
mod protocol;
mod server;

pub use server::run_stdio;

#[cfg(test)]
mod tests;
