//! Dynamic index `base[index]` targets for codegen (R-RECORD-INDEX).
//! Empty `{}` typed as Dict (R-DICT-LITERAL).

use std::collections::{HashMap, HashSet};

/// Where `base[index]` should lower.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IndexTarget {
    /// `record.get(record, key)` — language record, key is String.
    RecordGet,
    /// `dict.get(dict, key)` — package Dict; `module` is the Dict type's home.
    DictGet { module: String },
}

/// Span (start, end) → index target.
pub type IndexTargets = HashMap<(u32, u32), IndexTarget>;

/// Spans of empty `{}` literals that type as `Dict` (not empty records).
pub type EmptyDictLits = HashSet<(u32, u32)>;

/// Expr spans `(start, end)` that are `String` in a `VNode` position (JSX
/// children etc.) and must codegen as `Text(…)` (R-JSX type-directed lift).
/// Full span (not start alone): field `todo.title` shares start with base `todo`.
pub type VnodeStringCoercions = HashSet<(u32, u32)>;

/// Spans of `{ … }` expression-key literals that type as **Dict**
/// (R-DICT-LITERAL). Untyped braces with string-ident keys default to Record;
/// only an expected `Dict` (or explicit dict path) lands here for codegen.
pub type DictLitAsDict = HashSet<(u32, u32)>;
