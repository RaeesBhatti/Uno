//! Language ↔ std wiring (R-STD-INTRINSIC).
//!
//! Syntax and type rules refer to **stable package ids** (`std/option`, …), not
//! ghost ambient types with empty `home_module`. The prelude may re-export these
//! names into scope; the **identity** of each type is the std package.

/// Portable package that owns `Option` / `Some` / `None`.
pub const OPTION_MODULE: &str = "std/option";
/// Portable package that owns `Result` / `Ok` / `Err`.
pub const RESULT_MODULE: &str = "std/result";
/// Portable package that owns `Task` (async/await).
pub const TASK_MODULE: &str = "std/task";
/// Portable package that owns list **functions**; list **type** is language-shaped.
pub const LIST_MODULE: &str = "std/list";
/// Portable package that owns `Decoder`.
pub const DECODE_MODULE: &str = "std/decode";
/// Portable package that owns `Bytes`.
pub const BYTES_MODULE: &str = "std/bytes";

/// Names whose type identity is owned by a fixed std package (syntax-wired).
pub fn is_std_intrinsic_type_name(name: &str) -> bool {
    matches!(
        name,
        "Option" | "Result" | "Task" | "List" | "Decoder" | "Bytes"
    )
}

/// Module key for a std-owned intrinsic type name.
pub fn module_for_intrinsic_type(name: &str) -> Option<&'static str> {
    match name {
        "Option" => Some(OPTION_MODULE),
        "Result" => Some(RESULT_MODULE),
        "Task" => Some(TASK_MODULE),
        "List" => Some(LIST_MODULE),
        "Decoder" => Some(DECODE_MODULE),
        "Bytes" => Some(BYTES_MODULE),
        _ => None,
    }
}
