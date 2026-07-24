//! Portable `ono:*` packages load from `lib/std/*.ono` (R-STD-ONO).
//!
//! Ambient prelude types/constructors (`Option`, `Some`, `List`, …) remain
//! installed here. Residual [`builtin_modules`] is empty — signatures come
//! from typechecking the `.ono` sources on the module graph.

use std::collections::HashMap;

use super::env::{
    CtorBinding, CtorBindingKind, ModuleBinding, TypeBinding, TypeBindingKind, ValueBinding,
};
use super::ty::Type;

/// Residual signature-only packages (empty after R-STD-ONO).
///
/// Portable `ono:*` packages load from `lib/std/*.ono`. Ambient prelude types
/// and constructors remain in [`install_prelude`]. Host I/O is `nodejs:*` /
/// user `extern` (R-NO-HOST-STD), not `ono:`.
pub fn builtin_modules() -> HashMap<String, ModuleBinding> {
    HashMap::new()
}

fn t_param(name: &str) -> Type {
    Type::Param(name.into())
}

/// Ambient prelude type names (always in scope).
pub fn install_prelude(
    types: &mut HashMap<String, TypeBinding>,
    ctors: &mut HashMap<String, CtorBinding>,
    values: &mut HashMap<String, ValueBinding>,
) {
    for (name, kind) in [
        ("Bool", TypeBindingKind::Builtin),
        ("Int", TypeBindingKind::Builtin),
        ("UInt", TypeBindingKind::Builtin),
        ("Float", TypeBindingKind::Builtin),
        ("String", TypeBindingKind::Builtin),
        ("Bytes", TypeBindingKind::Builtin),
        ("Option", TypeBindingKind::Builtin),
        ("Result", TypeBindingKind::Builtin),
        ("List", TypeBindingKind::Builtin),
        ("Dict", TypeBindingKind::Builtin),
        ("Set", TypeBindingKind::Builtin),
        ("Task", TypeBindingKind::Builtin),

        ("Decoder", TypeBindingKind::Builtin),
    ] {
        let generics = match name {
            "Option" | "List" | "Set" | "Decoder" => vec!["T".into()],
            "Result" | "Task" | "Dict" => vec!["T".into(), "E".into()],
            _ => vec![],
        };
        // Dict uses K,V
        let generics = if name == "Dict" {
            vec!["K".into(), "V".into()]
        } else if name == "Result" || name == "Task" {
            vec!["T".into(), "E".into()]
        } else {
            generics
        };
        types.insert(
            name.into(),
            TypeBinding {
                kind,
                generics,
                home_module: String::new(),
                underlying: None,
            },
        );
    }

    // R-VOID: unit is the keyword type/value `void` (not Done/done).

    // Prelude constructors: Some, None, Ok, Err (payload/nullary — no labels).
    let some_result = Type::option(t_param("T"));
    ctors.insert(
        "Some".into(),
        CtorBinding {
            type_name: "Option".into(),
            home_module: String::new(),
            generics: vec!["T".into()],
            kind: CtorBindingKind::Payload(t_param("T")),
            result: some_result.clone(),
            protocol: None, // payload: bare arg
        },
    );
    // Also as value (constructors are functions)
    values.insert(
        "Some".into(),
        ValueBinding {
            ty: Type::Function {
                params: vec![t_param("T")],
                ret: Box::new(some_result),
            },
            protocol: None,
            generics: vec!["T".into()],
        },
    );

    ctors.insert(
        "None".into(),
        CtorBinding {
            type_name: "Option".into(),
            home_module: String::new(),
            generics: vec!["T".into()],
            kind: CtorBindingKind::Nullary,
            result: Type::option(t_param("T")),
            protocol: None,
        },
    );
    values.insert(
        "None".into(),
        ValueBinding {
            ty: Type::option(t_param("T")),
            protocol: None,
            generics: vec!["T".into()],
        },
    );

    let ok_result = Type::result(t_param("T"), t_param("E"));
    ctors.insert(
        "Ok".into(),
        CtorBinding {
            type_name: "Result".into(),
            home_module: String::new(),
            generics: vec!["T".into(), "E".into()],
            kind: CtorBindingKind::Payload(t_param("T")),
            result: ok_result.clone(),
            protocol: None,
        },
    );
    values.insert(
        "Ok".into(),
        ValueBinding {
            ty: Type::Function {
                params: vec![t_param("T")],
                ret: Box::new(ok_result),
            },
            protocol: None,
            generics: vec!["T".into(), "E".into()],
        },
    );

    let err_result = Type::result(t_param("T"), t_param("E"));
    ctors.insert(
        "Err".into(),
        CtorBinding {
            type_name: "Result".into(),
            home_module: String::new(),
            generics: vec!["T".into(), "E".into()],
            kind: CtorBindingKind::Payload(t_param("E")),
            result: err_result.clone(),
            protocol: None,
        },
    );
    values.insert(
        "Err".into(),
        ValueBinding {
            ty: Type::Function {
                params: vec![t_param("E")],
                ret: Box::new(err_result),
            },
            protocol: None,
            generics: vec!["T".into(), "E".into()],
        },
    );
}
