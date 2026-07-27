//! Helpers for constructing type-checker diagnostics (codes live in `diag::Code`).

use crate::diag::{Code, Diagnostic, Span};

use super::ty::Type;

pub fn unbound(span: Span, kind: &str, name: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0300,
        span,
        message: format!("unbound {kind} `{name}`"),
        hint: None,
    }
}

pub fn type_mismatch(span: Span, expected: &Type, found: &Type) -> Diagnostic {
    Diagnostic {
        code: Code::E0401,
        span,
        message: format!("type mismatch: expected `{expected}`, found `{found}`"),
        hint: None,
    }
}

pub fn cannot_unify(span: Span, left: &Type, right: &Type) -> Diagnostic {
    Diagnostic {
        code: Code::E0402,
        span,
        message: format!("cannot unify `{left}` with `{right}`"),
        hint: None,
    }
}

/// `/` or `%` with a divisor proven zero on this path (R-FLOW-REFINE).
pub fn div_by_proven_zero(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0413,
        span,
        message: "division or remainder by a proven-zero divisor".into(),
        hint: Some(
            "this path always yields `Err(DivisionByZero)`; use a nonzero divisor or handle zero before dividing"
                .into(),
        ),
    }
}

pub fn unknown_field(span: Span, ty: &Type, field: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0601,
        span,
        message: format!(
            "`{ty}` has no field `{field}` — the dot reads data, it does not call functions"
        ),
        hint: Some(format!(
            "use a qualified call if you meant behavior: `value |> module.fn(…)`"
        )),
    }
}

pub fn field_on_non_record(span: Span, ty: &Type) -> Diagnostic {
    Diagnostic {
        code: Code::E0311,
        span,
        message: format!(
            "field access requires a record or single-constructor shape, found `{ty}`"
        ),
        hint: None,
    }
}

pub fn unknown_receiver(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0311,
        span,
        message: "field access on undetermined receiver — annotate the parameter".into(),
        hint: Some(
            "e.g. declare `type User = User(name: String)` and write `(u: User) => u.name`".into(),
        ),
    }
}

pub fn e0631_single_ctor_payload(span: Span, type_name: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0631,
        span,
        message: "a single-constructor type with an unnamed payload needs a field name".into(),
        hint: Some(format!(
            "type {type_name} = {type_name}(val: Int)  — name the payload field"
        )),
    }
}

/// Private field access / pattern / construction outside the defining module.
pub fn e0634_private_field(span: Span, type_name: &str, field: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0634,
        span,
        message: format!(
            "field `{field}` of `{type_name}` is private to its defining module"
        ),
        hint: Some(
            "use the package API to work with this value; private fields are not part of the public surface"
                .into(),
        ),
    }
}

/// `type A = B` where `B` is another type (not a self-brand, not an ADT).
pub fn e0633_type_equation(span: Span, type_name: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0633,
        span,
        message: format!("type `{type_name}` cannot be defined as an equation to another type"),
        hint: Some(format!(
            "use an ADT holder (`type {type_name} = {type_name}(val: Int)`), \
             variants (`type {type_name} = | A | B(x: Int)`), \
             or a self-brand (`type {type_name} = {type_name}`) for host opaques"
        )),
    }
}

/// Named value binding never used (R-RELEVANT).
pub fn e0414_unused_binding(span: Span, name: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0414,
        span,
        message: format!("unused binding `{name}`"),
        hint: Some(format!(
            "every named value must be used at least once (R-RELEVANT); \
             use the value, or ignore a match/let payload with `_` in a pattern \
             (not `let _ = {name}` — that does not count as a use; \
             parameters cannot be named `_`)"
        )),
    }
}

/// Same-scope rebind of a value name (R-NO-REBIND). `_` is exempt.
pub fn e0417_duplicate_binding(span: Span, name: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0417,
        span,
        message: format!("duplicate binding `{name}`"),
        hint: Some(
            "a name may be bound only once in the same scope (R-NO-REBIND); \
             choose a different name, bind as `_` to ignore, or nest a block to shadow"
                .into(),
        ),
    }
}

pub fn e0632_record_rest(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0632,
        span,
        message: "a record here needs a name".into(),
        hint: Some(
            "anonymous records are values only — use a record literal, or declare a named type for signatures (§3.2)"
                .into(),
        ),
    }
}

/// Written `{ … }` in type position (R-RECORD-VALUE-ONLY).
pub fn e0632_record_as_type(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0632,
        span,
        message: "anonymous records cannot be used as types".into(),
        hint: Some(
            "use a record value `{ field: expr, … }`, or declare a named type \
             (`type Point = Point(x: Int, y: Int)`) for parameters, returns, and annotations (§3.2)"
                .into(),
        ),
    }
}

/// Record value exported or record type on the public surface (R3 seal).
pub fn e0632_record_public_api(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0632,
        span,
        message: "anonymous record cannot appear in the module's public API".into(),
        hint: Some(
            "do not export record values; declare a named type for any public shape (§3.2)".into(),
        ),
    }
}

pub fn wrong_label(span: Span, label: &str, decl: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0711,
        span,
        message: format!("unlabeled or wrong argument form for `{label}` in call to `{decl}`"),
        hint: None,
    }
}

pub fn missing_label(span: Span, label: &str, decl: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0712,
        span,
        message: format!("missing label `{label}` in call to `{decl}`"),
        hint: None,
    }
}

pub fn extra_label(span: Span, label: &str, decl: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0713,
        span,
        message: format!("unknown label `{label}` in call to `{decl}`"),
        hint: None,
    }
}

pub fn duplicate_label(span: Span, label: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0714,
        span,
        message: format!("duplicate label `{label}`"),
        hint: None,
    }
}

pub fn module_not_found(span: Span, path: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0502,
        span,
        message: format!("module not found: `{path}`"),
        hint: None,
    }
}

pub fn non_exhaustive_match(span: Span, missing: &[String]) -> Diagnostic {
    let list = if missing.is_empty() {
        "_".into()
    } else {
        missing.join(", ")
    };
    Diagnostic {
        code: Code::E0801,
        span,
        message: format!("non-exhaustive match: missing pattern(s) {list}"),
        hint: Some("add the missing cases or a catch-all `_` / binding arm".into()),
    }
}

pub fn redundant_match_arm(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0802,
        span,
        message: "redundant match arm — this pattern is already covered".into(),
        hint: Some("remove the arm or reorder patterns".into()),
    }
}

/// R-MATCH-IDENTITY: match only rebuilds the scrutinee (`None => None`, `Some(x) => Some(x)`).
pub fn identity_match(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0803,
        span,
        message: "identity match — every arm rebuilds the scrutinee unchanged".into(),
        hint: Some(
            "use the scrutinee expression directly instead of matching \
             `None => None | Some(x) => Some(x)` (or `Ok`/`Err` / binding `x => x`)"
                .into(),
        ),
    }
}

/// R-MATCH-MULTI-ARM: a match with fewer than two arms is pure destructuring.
pub fn single_arm_match(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0804,
        span,
        message: "match must have at least two arms".into(),
        hint: Some(
            "a one-arm match only unpacks — nest the pattern in the outer match \
             (`[Entry(key: k, value: v), ...rest]`), use `let` / field access, \
             or add another arm if you need a real branch"
                .into(),
        ),
    }
}

/// R-FLOW-DEAD: condition is statically always true or always false.
pub fn dead_condition(span: Span, always_true: bool) -> Diagnostic {
    let (message, hint) = if always_true {
        (
            "condition is always true on this path".into(),
            "remove the `if` / ternary and keep the then branch, or use a non-constant condition"
                .into(),
        )
    } else {
        (
            "condition is always false on this path".into(),
            "remove the `if` / ternary and keep the else branch (or delete dead code), or use a non-constant condition"
                .into(),
        )
    };
    Diagnostic {
        code: Code::E0805,
        span,
        message,
        hint: Some(hint),
    }
}

/// R-FLOW-DEAD: match arm cannot match a known-constant scrutinee.
pub fn impossible_match_arm(span: Span, scrutinee_display: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0806,
        span,
        message: format!(
            "match arm can never match: scrutinee is always `{scrutinee_display}` on this path"
        ),
        hint: Some(
            "remove this arm, or use a non-constant scrutinee (E0802 is for arms covered by earlier patterns)"
                .into(),
        ),
    }
}

/// R-MATCH-RESIDUAL: catch-all when only one constructor remains — write it.
pub fn singleton_residual_catchall(span: Span, ctor: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0807,
        span,
        message: format!(
            "catch-all is not allowed when only `{ctor}` remains — name the constructor"
        ),
        hint: Some(format!(
            "write an explicit `{ctor}` / `{ctor}(…)` arm instead of `_` or a bare binding"
        )),
    }
}

pub fn incomparable(span: Span, ty: &Type, path: &str) -> Diagnostic {
    let where_ = if path.is_empty() {
        format!("`{ty}`")
    } else {
        format!("`{ty}` at `{path}`")
    };
    Diagnostic {
        code: Code::E0810,
        span,
        message: format!("type {where_} is not comparable with `==` / `!=`"),
        hint: Some(
            "functions and AsyncResult are never comparable; \
             pass an explicit comparison function for generics (§10.1)"
                .into(),
        ),
    }
}

pub fn illegal_dict_set_key(span: Span, ty: &Type) -> Diagnostic {
    Diagnostic {
        code: Code::E0811,
        span,
        message: format!(
            "Dict/Set key type must be Int, UInt, String, or Bool (or an abstract type over one), found `{ty}`"
        ),
        hint: Some("Float keys are rejected — NaN would poison lookup (§10.2)".into()),
    }
}

pub fn template_hole_type(span: Span, ty: &Type) -> Diagnostic {
    Diagnostic {
        code: Code::E0820,
        span,
        message: format!(
            "template hole has type `{ty}`, which has no `toString(of: {ty}): String` in its home module"
        ),
        hint: Some(
            "export `toString(of: T): String` from the module that defines `T`, or convert explicitly (e.g. `${inspect(value)}`) (§2.3)"
                .into(),
        ),
    }
}

pub fn bad_main_shape(span: Span, found: &Type) -> Diagnostic {
    Diagnostic {
        code: Code::E0830,
        span,
        message: format!(
            "exported `main` must be `() => T`, `() => Result<T, E>`, or `() => AsyncResult<T, E>` (any success payload; no params), found `{found}`"
        ),
        hint: Some("§8.5 entry-point shapes (R-NO-DONE)".into()),
    }
}

pub fn question_outside_result(span: Span, detail: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0840,
        span,
        message: detail.into(),
        hint: Some(
            "`?` is legal only in a function whose return type is Result or AsyncResult; \
             inside lambdas keep the Result and combine (§7.2)"
                .into(),
        ),
    }
}

pub fn return_issue(span: Span, message: String, hint: Option<String>) -> Diagnostic {
    Diagnostic {
        code: Code::E0841,
        span,
        message,
        hint,
    }
}

/// R-NO-PROP: function / lambda / extern result must not be pure `Bool`.
pub fn pure_proposition_return(span: Span) -> Diagnostic {
    Diagnostic {
        code: Code::E0410,
        span,
        message: "function must not return a pure proposition".into(),
        hint: Some(
            "result type must not be `Bool` (or an abstract type equal to `Bool`). \
             Use `==`/`if` for tests; return domain ADTs, Option/Result, or other data"
                .into(),
        ),
    }
}

/// R-RESULT-ERR: `Result`/`AsyncResult` error type must not be a language scalar.
pub fn scalar_result_error(span: Span, wrapper: &str, err: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0416,
        span,
        message: format!("`{wrapper}` error type must not be the scalar `{err}`"),
        hint: Some(
            "use a domain error ADT for `Err` (e.g. `IoError`, `DecodeError`); \
             scalars (`String`, `Int`, `Bool`, …) are not valid error types (R-RESULT-ERR)"
                .into(),
        ),
    }
}

/// R-PRODUCE: `produce` legality / multi-op block must produce.
pub fn produce_issue(span: Span, message: String, hint: Option<String>) -> Diagnostic {
    Diagnostic {
        code: Code::E0412,
        span,
        message,
        hint,
    }
}

/// R-NO-NULLARY-FN: a parameter-less function that holds no state is a value — use `let`.
pub fn nullary_function(span: Span, name: &str) -> Diagnostic {
    Diagnostic {
        code: Code::E0411,
        span,
        message: format!(
            "function `{name}` has no parameters — a function without parameters or state is not a function"
        ),
        hint: Some(
            "use a module-level `let` for a constant value (e.g. `let notFound: Response = Response(…)`). \
             Only `main` may be a nullary function (entry point). Extern signatures may still be nullary"
                .into(),
        ),
    }
}
