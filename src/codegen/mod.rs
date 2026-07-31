//! ESM codegen (M6): emit readable ES modules from a typechecked AST.
//!
//! Public surface is intentionally small (AGENTS.md law 7).

mod emit;
mod match_emit;
mod runtime_path;
pub(crate) mod tail;

pub use emit::{
    BuildModule, BuildOutput, BuildProgramInput, EmitError, EmitInput, EmitResult, build_program,
    emit_module,
};
pub use runtime_path::{DEFAULT_OUT_DIR, RuntimeLayout, copy_runtime_into, resolve_runtime_root};
