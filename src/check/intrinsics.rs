//! Language ↔ std wiring (R-STD-INTRINSIC).
//!
//! Syntax and type rules refer to **stable package ids** (`std/ono/option`, …), not
//! ghost ambient types with empty `home_module`. The prelude may re-export these
//! names into scope; the **identity** of each type is the std package.

/// Portable package that owns `Option` / `Some` / `None`.
pub const OPTION_MODULE: &str = "std/ono/option";
/// Portable package that owns `Result` / `Ok` / `Err`.
pub const RESULT_MODULE: &str = "std/ono/result";
/// Portable package that owns `AsyncResult` (async/await).
pub const ASYNC_RESULT_MODULE: &str = "std/ono/asyncresult";
/// Portable package that owns list **functions**; list **type** is language-shaped.
pub const LIST_MODULE: &str = "std/ono/list";
/// Portable package that owns `Decoder`.
pub const DECODE_MODULE: &str = "std/ono/decode";
/// Portable package that owns `Bytes`.
pub const BYTES_MODULE: &str = "std/ono/bytes";

/// Names whose type identity is owned by a fixed std package (syntax-wired).
pub fn is_std_intrinsic_type_name(name: &str) -> bool {
    matches!(
        name,
        "Option" | "Result" | "AsyncResult" | "List" | "Decoder" | "Bytes"
    )
}

/// Module key for a std-owned intrinsic type name.
pub fn module_for_intrinsic_type(name: &str) -> Option<&'static str> {
    match name {
        "Option" => Some(OPTION_MODULE),
        "Result" => Some(RESULT_MODULE),
        "AsyncResult" => Some(ASYNC_RESULT_MODULE),
        "List" => Some(LIST_MODULE),
        "Decoder" => Some(DECODE_MODULE),
        "Bytes" => Some(BYTES_MODULE),
        _ => None,
    }
}
