//! Portable `ono:*` packages load from `lib/std/*.ono` (R-STD-ONO).
//!
//! **R-STD-INTRINSIC:** syntax-wired types (`Option`, `Result`, `AsyncResult`, `List`)
//! are re-exported into the root scope with `home_module` = their std package
//! id (same identity as the package, not a parallel definition).
//! `Decoder` / `Dict` / `Set` are normal packages — authors import them.

use std::collections::HashMap;

use super::env::{
    CtorBinding, CtorBindingKind, ModuleBinding, TypeBinding, TypeBindingKind, ValueBinding,
};
use super::intrinsics::{LIST_MODULE, OPTION_MODULE, RESULT_MODULE, ASYNC_RESULT_MODULE};
use super::ty::Type;

/// Residual signature-only packages (empty after R-STD-ONO).
pub fn builtin_modules() -> HashMap<String, ModuleBinding> {
    HashMap::new()
}

fn t_param(name: &str) -> Type {
    Type::Param(name.into())
}

/// Names available in every module without an import.
///
/// Scalars and list syntax; plus `Option` / `Result` / `AsyncResult` (and their
/// constructors) so `try`, `await`, and option operators work out of the box.
/// Package types such as `Dict` and `Decoder` are not listed here.
pub fn install_prelude(
    types: &mut HashMap<String, TypeBinding>,
    ctors: &mut HashMap<String, CtorBinding>,
    values: &mut HashMap<String, ValueBinding>,
) {
    // Pure language carriers (no std package owns these types).
    // `Bytes` lives in `ono:bytes` (not always in scope).
    // Scalars + fixed-width carriers (R-FIXED-WIDTH). Not ADT wrappers.
    for name in [
        "Bool", "Int", "UInt", "Float", "String", "Never", "U8", "U16", "U32", "I32",
    ] {
        types.insert(
            name.into(),
            TypeBinding {
                kind: TypeBindingKind::Builtin,
                generics: vec![],
                home_module: String::new(),
                underlying: None,
            subset: None,
            },
        );
    }

    // List: language literal/pattern type; ops live in `ono:list`.
    types.insert(
        "List".into(),
        TypeBinding {
            kind: TypeBindingKind::Builtin,
            generics: vec!["T".into()],
            home_module: LIST_MODULE.into(),
            underlying: None,
            subset: None,
        },
    );

    // Option / Result / AsyncResult: std package identity, re-exported for zero-import
    // use with `try` / `await` / `?.` / patterns.
    for (name, home, generics) in [
        ("Option", OPTION_MODULE, vec!["T".into()]),
        ("Result", RESULT_MODULE, vec!["T".into(), "E".into()]),
        ("AsyncResult", ASYNC_RESULT_MODULE, vec!["T".into(), "E".into()]),
    ] {
        types.insert(
            name.into(),
            TypeBinding {
                kind: TypeBindingKind::Builtin,
                generics,
                home_module: home.into(),
                underlying: None,
            subset: None,
            },
        );
    }

    // R-VOID: unit is the keyword type/value `void` (not Done/done).

    // Prelude constructors: Some, None, Ok, Err — home matches owning package.
    let some_result = Type::option(t_param("T"));
    ctors.insert(
        "Some".into(),
        CtorBinding {
            type_name: "Option".into(),
            home_module: OPTION_MODULE.into(),
            generics: vec!["T".into()],
            kind: CtorBindingKind::Payload(t_param("T")),
            result: some_result.clone(),
            protocol: None,
        },
    );
    values.insert(
        "Some".into(),
        ValueBinding {
            ty: Type::Function {
                params: vec![t_param("T")],
                ret: Box::new(some_result),
            },
            protocol: None,
            generics: vec!["T".into()],
            overload_index: 0,
        },
    );

    ctors.insert(
        "None".into(),
        CtorBinding {
            type_name: "Option".into(),
            home_module: OPTION_MODULE.into(),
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
            overload_index: 0,
        },
    );

    let ok_result = Type::result(t_param("T"), t_param("E"));
    ctors.insert(
        "Ok".into(),
        CtorBinding {
            type_name: "Result".into(),
            home_module: RESULT_MODULE.into(),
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
            overload_index: 0,
        },
    );

    let err_result = Type::result(t_param("T"), t_param("E"));
    ctors.insert(
        "Err".into(),
        CtorBinding {
            type_name: "Result".into(),
            home_module: RESULT_MODULE.into(),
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
            overload_index: 0,
        },
    );

    // R-ARITH-RESULT: ArithError is language ambient (also exported from ono:core).
    let arith_err = Type::arith_error();
    types.insert(
        "ArithError".into(),
        TypeBinding {
            kind: TypeBindingKind::Adt,
            generics: vec![],
            home_module: "std/ono/core".into(),
            underlying: None,
            subset: None,
        },
    );
    for name in ["Overflow", "DivisionByZero"] {
        ctors.insert(
            name.into(),
            CtorBinding {
                type_name: "ArithError".into(),
                home_module: "std/ono/core".into(),
                generics: vec![],
                kind: CtorBindingKind::Nullary,
                result: arith_err.clone(),
                protocol: None,
            },
        );
        values.insert(
            name.into(),
            ValueBinding {
                ty: arith_err.clone(),
                protocol: None,
                generics: vec![],
                overload_index: 0,
            },
        );
    }
}
