//! The Ono compiler (spec: ono-spec.md, draft 0.8).
//!
//! M1 surface: lexer, spanned AST schema, diagnostics + §15-style renderer,
//! and the CLI driver. M2 adds the parser (src/parser/); see PLAN.md.

pub mod ast;
pub mod cli;
pub mod diag;
pub mod lexer;
pub mod parser;
pub mod token;
