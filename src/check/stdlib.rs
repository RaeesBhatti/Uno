//! Builtin module signature table (M4). Minimal signatures so fixtures typecheck.
//!
//! One table owns path → exported types/functions/ctors. Runtime JS (M6) must
//! not disagree with these signatures (PLAN.md).

use std::collections::HashMap;

use super::call::CallProtocol;
use super::env::{
    CtorBinding, CtorBindingKind, ModuleBinding, TypeBinding, TypeBindingKind, ValueBinding,
};
use super::ty::Type;

/// Build the complete stdlib (and thin non-std stubs needed by fixtures).
pub fn builtin_modules() -> HashMap<String, ModuleBinding> {
    let mut map = HashMap::new();
    map.insert("std/bool".into(), mod_bool());
    map.insert("std/int".into(), mod_int());
    map.insert("std/uint".into(), mod_uint());
    map.insert("std/float".into(), mod_float());
    map.insert("std/string".into(), mod_string());
    map.insert("std/bytes".into(), mod_bytes());
    map.insert("std/list".into(), mod_list());
    map.insert("std/dict".into(), mod_dict());
    map.insert("std/set".into(), mod_set());
    map.insert("std/option".into(), mod_option());
    map.insert("std/result".into(), mod_result());
    map.insert("std/task".into(), mod_task());
    map.insert("std/decode".into(), mod_decode());
    map.insert("std/json".into(), mod_json());
    map.insert("std/log".into(), mod_log());
    map.insert("std/done".into(), mod_done());
    map.insert("std/u8".into(), mod_fixed_width("std/u8", "U8", 0, 255));
    map.insert("std/u16".into(), mod_fixed_width("std/u16", "U16", 0, 65535));
    map.insert("std/u32".into(), mod_fixed_width("std/u32", "U32", 0, 4_294_967_295i64));
    map.insert("std/i32".into(), mod_fixed_width("std/i32", "I32", -2_147_483_648, 2_147_483_647));
    map.insert("std/refine".into(), mod_refine());
    // Thin Node bindings (M6 / PLAN).
    map.insert("std/fs".into(), mod_fs());
    map.insert("std/timer".into(), mod_timer());
    // Fixture support (spec17): not full web/* surface.
    map.insert("web/http".into(), mod_web_http());
    map
}

fn named(module: &str, name: &str) -> Type {
    Type::Named {
        name: name.into(),
        module: module.into(),
        args: vec![],
    }
}

fn abstract_type(home: &str, _name: &str, underlying: Type) -> TypeBinding {
    TypeBinding {
        kind: TypeBindingKind::Abstract,
        generics: vec![],
        home_module: home.into(),
        underlying: Some(underlying),
    }
}

fn labeled(
    labels: &[&str],
    param_types: Vec<Type>,
    ret: Type,
) -> (Type, Option<CallProtocol>, Vec<String>) {
    let labels_owned: Vec<String> = labels.iter().map(|s| (*s).to_string()).collect();
    let proto = CallProtocol::new(labels_owned, param_types.clone(), ret.clone(), true);
    let ty = proto.positional_function_type();
    (ty, Some(proto), vec![])
}

fn fun(labels: &[&str], param_types: Vec<Type>, ret: Type) -> ValueBinding {
    let (ty, protocol, generics) = labeled(labels, param_types, ret);
    ValueBinding {
        ty,
        protocol,
        generics,
    }
}

fn poly(
    generics: &[&str],
    labels: &[&str],
    param_types: Vec<Type>,
    ret: Type,
) -> ValueBinding {
    let labels_owned: Vec<String> = labels.iter().map(|s| (*s).to_string()).collect();
    let proto = CallProtocol::new(labels_owned, param_types.clone(), ret.clone(), true);
    let ty = proto.positional_function_type();
    ValueBinding {
        ty,
        protocol: Some(proto),
        generics: generics.iter().map(|s| (*s).to_string()).collect(),
    }
}

fn empty_module(path: &str) -> ModuleBinding {
    ModuleBinding {
        path: path.into(),
        exports: HashMap::new(),
        type_exports: HashMap::new(),
        ctor_exports: HashMap::new(),
    }
}

fn mod_bool() -> ModuleBinding {
    let mut m = empty_module("std/bool");
    m.exports.insert(
        "not".into(),
        fun(&["of"], vec![Type::Bool], Type::Bool),
    );
    m.exports.insert(
        "and".into(),
        fun(&["left", "right"], vec![Type::Bool, Type::Bool], Type::Bool),
    );
    m.exports.insert(
        "or".into(),
        fun(&["left", "right"], vec![Type::Bool, Type::Bool], Type::Bool),
    );
    m
}

fn mod_int() -> ModuleBinding {
    let mut m = empty_module("std/int");
    m.type_exports.insert(
        "DivisionByZero".into(),
        TypeBinding {
            kind: TypeBindingKind::Abstract,
            generics: vec![],
            home_module: "std/int".into(),
            underlying: Some(Type::Bool),
        },
    );
    m.exports.insert(
        "divisionByZero".into(),
        ValueBinding {
            ty: Type::Named {
                name: "DivisionByZero".into(),
                module: "std/int".into(),
                args: vec![],
            },
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "toString".into(),
        fun(&["of"], vec![Type::Int], Type::String),
    );
    m.exports.insert(
        "toFloat".into(),
        fun(&["of"], vec![Type::Int], Type::Float),
    );
    m.exports.insert(
        "dividedBy".into(),
        fun(
            &["of", "by"],
            vec![Type::Int, Type::Int],
            Type::result(
                Type::Int,
                Type::Named {
                    name: "DivisionByZero".into(),
                    module: "std/int".into(),
                    args: vec![],
                },
            ),
        ),
    );
    m.exports.insert(
        "compare".into(),
        fun(&["left", "right"], vec![Type::Int, Type::Int], Type::Int),
    );
    m
}

fn mod_float() -> ModuleBinding {
    let mut m = empty_module("std/float");
    m.exports.insert(
        "nan".into(),
        ValueBinding {
            ty: Type::Float,
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "infinity".into(),
        ValueBinding {
            ty: Type::Float,
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "toString".into(),
        fun(&["of"], vec![Type::Float], Type::String),
    );
    m.exports.insert(
        "isNaN".into(),
        fun(&["of"], vec![Type::Float], Type::Bool),
    );
    m
}

fn mod_string() -> ModuleBinding {
    let mut m = empty_module("std/string");
    m.exports.insert(
        "length".into(),
        fun(&["of"], vec![Type::String], Type::Int),
    );
    m.exports.insert(
        "utf16Length".into(),
        fun(&["of"], vec![Type::String], Type::Int),
    );
    m.exports.insert(
        "slice".into(),
        fun(
            &["of", "from", "to"],
            vec![Type::String, Type::Int, Type::Int],
            Type::String,
        ),
    );
    m.exports.insert(
        "compare".into(),
        fun(
            &["left", "right"],
            vec![Type::String, Type::String],
            Type::Int,
        ),
    );
    m.exports.insert(
        "concat".into(),
        fun(
            &["left", "right"],
            vec![Type::String, Type::String],
            Type::String,
        ),
    );
    m.exports.insert(
        "isEmpty".into(),
        fun(&["of"], vec![Type::String], Type::Bool),
    );
    m
}

fn t_param(name: &str) -> Type {
    Type::Param(name.into())
}

fn mod_list() -> ModuleBinding {
    let mut m = empty_module("std/list");
    m.exports.insert(
        "map".into(),
        poly(
            &["T", "U"],
            &["of", "transform"],
            vec![
                Type::list(t_param("T")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(t_param("U")),
                },
            ],
            Type::list(t_param("U")),
        ),
    );
    m.exports.insert(
        "filter".into(),
        poly(
            &["T"],
            &["of", "where"],
            vec![
                Type::list(t_param("T")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(Type::Bool),
                },
            ],
            Type::list(t_param("T")),
        ),
    );
    m.exports.insert(
        "fold".into(),
        poly(
            &["T", "A"],
            &["over", "from", "with"],
            vec![
                Type::list(t_param("T")),
                t_param("A"),
                Type::Function {
                    params: vec![t_param("A"), t_param("T")],
                    ret: Box::new(t_param("A")),
                },
            ],
            t_param("A"),
        ),
    );
    m.exports.insert(
        "length".into(),
        poly(&["T"], &["of"], vec![Type::list(t_param("T"))], Type::Int),
    );
    m.exports.insert(
        "isEmpty".into(),
        poly(&["T"], &["of"], vec![Type::list(t_param("T"))], Type::Bool),
    );
    m.exports.insert(
        "sort".into(),
        poly(
            &["T"],
            &["of", "by"],
            vec![
                Type::list(t_param("T")),
                Type::Function {
                    params: vec![t_param("T"), t_param("T")],
                    ret: Box::new(Type::Int),
                },
            ],
            Type::list(t_param("T")),
        ),
    );
    m.exports.insert(
        "head".into(),
        poly(
            &["T"],
            &["of"],
            vec![Type::list(t_param("T"))],
            Type::option(t_param("T")),
        ),
    );
    m.exports.insert(
        "prepend".into(),
        poly(
            &["T"],
            &["item", "onto"],
            vec![t_param("T"), Type::list(t_param("T"))],
            Type::list(t_param("T")),
        ),
    );
    m.exports.insert(
        "append".into(),
        poly(
            &["T"],
            &["item", "onto"],
            vec![t_param("T"), Type::list(t_param("T"))],
            Type::list(t_param("T")),
        ),
    );
    m.exports.insert(
        "contains".into(),
        poly(
            &["T"],
            &["of", "item", "comparedWith"],
            vec![
                Type::list(t_param("T")),
                t_param("T"),
                Type::Function {
                    params: vec![t_param("T"), t_param("T")],
                    ret: Box::new(Type::Bool),
                },
            ],
            Type::Bool,
        ),
    );
    m
}

fn mod_dict() -> ModuleBinding {
    let mut m = empty_module("std/dict");
    m.exports.insert(
        "get".into(),
        poly(
            &["K", "V"],
            &["of", "key"],
            vec![
                Type::dict(t_param("K"), t_param("V")),
                t_param("K"),
            ],
            Type::option(t_param("V")),
        ),
    );
    m.exports.insert(
        "insert".into(),
        poly(
            &["K", "V"],
            &["of", "key", "value"],
            vec![
                Type::dict(t_param("K"), t_param("V")),
                t_param("K"),
                t_param("V"),
            ],
            Type::dict(t_param("K"), t_param("V")),
        ),
    );
    m.exports.insert(
        "empty".into(),
        poly(
            &["K", "V"],
            &[],
            vec![],
            Type::dict(t_param("K"), t_param("V")),
        ),
    );
    m
}

fn mod_set() -> ModuleBinding {
    let mut m = empty_module("std/set");
    m.exports.insert(
        "insert".into(),
        poly(
            &["T"],
            &["of", "item"],
            vec![Type::set(t_param("T")), t_param("T")],
            Type::set(t_param("T")),
        ),
    );
    m.exports.insert(
        "contains".into(),
        poly(
            &["T"],
            &["of", "item"],
            vec![Type::set(t_param("T")), t_param("T")],
            Type::Bool,
        ),
    );
    m.exports.insert(
        "empty".into(),
        poly(&["T"], &[], vec![], Type::set(t_param("T"))),
    );
    m
}

fn mod_option() -> ModuleBinding {
    let mut m = empty_module("std/option");
    m.exports.insert(
        "map".into(),
        poly(
            &["T", "U"],
            &["of", "transform"],
            vec![
                Type::option(t_param("T")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(t_param("U")),
                },
            ],
            Type::option(t_param("U")),
        ),
    );
    m.exports.insert(
        "unwrapOr".into(),
        poly(
            &["T"],
            &["of", "default"],
            vec![Type::option(t_param("T")), t_param("T")],
            t_param("T"),
        ),
    );
    m.exports.insert(
        "isSome".into(),
        poly(
            &["T"],
            &["of"],
            vec![Type::option(t_param("T"))],
            Type::Bool,
        ),
    );
    m
}

fn mod_result() -> ModuleBinding {
    let mut m = empty_module("std/result");
    m.exports.insert(
        "map".into(),
        poly(
            &["T", "U", "E"],
            &["of", "transform"],
            vec![
                Type::result(t_param("T"), t_param("E")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(t_param("U")),
                },
            ],
            Type::result(t_param("U"), t_param("E")),
        ),
    );
    m.exports.insert(
        "mapErr".into(),
        poly(
            &["T", "E", "F"],
            &["of", "to"],
            vec![
                Type::result(t_param("T"), t_param("E")),
                Type::Function {
                    params: vec![t_param("E")],
                    ret: Box::new(t_param("F")),
                },
            ],
            Type::result(t_param("T"), t_param("F")),
        ),
    );
    m.exports.insert(
        "isOk".into(),
        poly(
            &["T", "E"],
            &["of"],
            vec![Type::result(t_param("T"), t_param("E"))],
            Type::Bool,
        ),
    );
    m
}

fn mod_task() -> ModuleBinding {
    let mut m = empty_module("std/task");
    m.exports.insert(
        "map".into(),
        poly(
            &["T", "U", "E"],
            &["of", "transform"],
            vec![
                Type::task(t_param("T"), t_param("E")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(t_param("U")),
                },
            ],
            Type::task(t_param("U"), t_param("E")),
        ),
    );
    m.exports.insert(
        "mapErr".into(),
        poly(
            &["T", "E", "F"],
            &["of", "to"],
            vec![
                Type::task(t_param("T"), t_param("E")),
                Type::Function {
                    params: vec![t_param("E")],
                    ret: Box::new(t_param("F")),
                },
            ],
            Type::task(t_param("T"), t_param("F")),
        ),
    );
    m
}

fn mod_decode() -> ModuleBinding {
    let mut m = empty_module("std/decode");
    m.type_exports.insert(
        "DecodeError".into(),
        TypeBinding {
            kind: TypeBindingKind::Adt,
            generics: vec![],
            home_module: "std/decode".into(),
            underlying: None,
        },
    );
    // Shape ctor DecodeError(path: String, message: String)
    let decode_err_ty = Type::Named {
        name: "DecodeError".into(),
        module: "std/decode".into(),
        args: vec![],
    };
    let err_proto = CallProtocol::new(
        vec!["path".into(), "message".into()],
        vec![Type::String, Type::String],
        decode_err_ty.clone(),
        true,
    );
    m.ctor_exports.insert(
        "DecodeError".into(),
        CtorBinding {
            type_name: "DecodeError".into(),
            home_module: "std/decode".into(),
            generics: vec![],
            kind: CtorBindingKind::Shape(vec![
                ("path".into(), Type::String),
                ("message".into(), Type::String),
            ]),
            result: decode_err_ty.clone(),
            protocol: Some(err_proto),
        },
    );

    m.exports.insert(
        "int".into(),
        ValueBinding {
            ty: Type::decoder(Type::Int),
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "float".into(),
        ValueBinding {
            ty: Type::decoder(Type::Float),
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "string".into(),
        ValueBinding {
            ty: Type::decoder(Type::String),
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "bool".into(),
        ValueBinding {
            ty: Type::decoder(Type::Bool),
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "list".into(),
        poly(
            &["T"],
            &["of"],
            vec![Type::decoder(t_param("T"))],
            Type::decoder(Type::list(t_param("T"))),
        ),
    );
    m.exports.insert(
        "option".into(),
        poly(
            &["T"],
            &["of"],
            vec![Type::decoder(t_param("T"))],
            Type::decoder(Type::option(t_param("T"))),
        ),
    );
    // Decode entry for structured JSON (no Dynamic — R-NO-DYNAMIC).
    let json_value = Type::Named {
        name: "JsonValue".into(),
        module: "std/json".into(),
        args: vec![],
    };
    m.exports.insert(
        "parse".into(),
        poly(
            &["T"],
            &["of", "using"],
            vec![json_value, Type::decoder(t_param("T"))],
            Type::result(
                t_param("T"),
                Type::Named {
                    name: "DecodeError".into(),
                    module: "std/decode".into(),
                    args: vec![],
                },
            ),
        ),
    );
    m.exports.insert(
        "map".into(),
        poly(
            &["T", "U"],
            &["of", "transform"],
            vec![
                Type::decoder(t_param("T")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(t_param("U")),
                },
            ],
            Type::decoder(t_param("U")),
        ),
    );
    m.exports.insert(
        "attempt".into(),
        poly(
            &["T", "U", "E"],
            &["of", "with"],
            vec![
                Type::decoder(t_param("T")),
                Type::Function {
                    params: vec![t_param("T")],
                    ret: Box::new(Type::result(t_param("U"), t_param("E"))),
                },
            ],
            Type::decoder(t_param("U")),
        ),
    );
    // shape / record: `of` is a shape constructor value; `fields` is a record
    // of Decoders. Both are type parameters so M4 need not special-case the
    // structural field map (precise Decoder field checking is M5).
    m.exports.insert(
        "shape".into(),
        poly(
            &["T", "F", "C"],
            &["of", "fields"],
            vec![t_param("C"), t_param("F")],
            Type::decoder(t_param("T")),
        ),
    );
    m.exports.insert(
        "record".into(),
        poly(
            &["T", "F"],
            &["fields"],
            vec![t_param("F")],
            Type::decoder(t_param("T")),
        ),
    );
    m
}

fn mod_json() -> ModuleBinding {
    let mut m = empty_module("std/json");
    m.type_exports.insert(
        "JsonValue".into(),
        TypeBinding {
            kind: TypeBindingKind::Adt,
            generics: vec![],
            home_module: "std/json".into(),
            underlying: None,
        },
    );
    let jv = Type::Named {
        name: "JsonValue".into(),
        module: "std/json".into(),
        args: vec![],
    };
    m.exports.insert(
        "parse".into(),
        fun(
            &["of"],
            vec![Type::String],
            Type::result(
                jv.clone(),
                Type::Named {
                    name: "DecodeError".into(),
                    module: "std/decode".into(),
                    args: vec![],
                },
            ),
        ),
    );
    m.exports.insert(
        "stringify".into(),
        fun(&["of"], vec![jv], Type::String),
    );
    m
}

fn mod_log() -> ModuleBinding {
    let mut m = empty_module("std/log");
    m.type_exports.insert(
        "Logged".into(),
        abstract_type("std/log", "Logged", Type::Bool),
    );
    let logged = named("std/log", "Logged");
    m.exports.insert(
        "info".into(),
        fun(&["message"], vec![Type::String], logged.clone()),
    );
    m.exports.insert(
        "warn".into(),
        fun(&["message"], vec![Type::String], logged.clone()),
    );
    m.exports.insert(
        "error".into(),
        fun(&["message"], vec![Type::String], logged.clone()),
    );
    m.exports.insert(
        "debug".into(),
        fun(&["message"], vec![Type::String], logged),
    );
    m
}

fn mod_done() -> ModuleBinding {
    let mut m = empty_module("std/done");
    m.type_exports.insert(
        "Done".into(),
        abstract_type("std/done", "Done", Type::Bool),
    );
    let done = named("std/done", "Done");
    // Nullary function: no labels (positional empty protocol).
    m.exports.insert(
        "done".into(),
        ValueBinding {
            ty: Type::Function {
                params: vec![],
                ret: Box::new(done.clone()),
            },
            protocol: None,
            generics: vec![],
        },
    );
    let _ = done;
    m
}

/// Thin Node `std/fs` bindings (M6).
fn mod_fs() -> ModuleBinding {
    let mut m = empty_module("std/fs");
    m.type_exports.insert(
        "IoError".into(),
        TypeBinding {
            kind: TypeBindingKind::Adt,
            generics: vec![],
            home_module: "std/fs".into(),
            underlying: None,
        },
    );
    let io_err = Type::Named {
        name: "IoError".into(),
        module: "std/fs".into(),
        args: vec![],
    };
    let io_proto = CallProtocol::new(
        vec!["message".into()],
        vec![Type::String],
        io_err.clone(),
        true,
    );
    m.ctor_exports.insert(
        "IoError".into(),
        CtorBinding {
            type_name: "IoError".into(),
            home_module: "std/fs".into(),
            generics: vec![],
            kind: CtorBindingKind::Shape(vec![("message".into(), Type::String)]),
            result: io_err.clone(),
            protocol: Some(io_proto),
        },
    );
    m.exports.insert(
        "read".into(),
        fun(
            &["path"],
            vec![Type::String],
            Type::result(Type::String, io_err.clone()),
        ),
    );
    m.type_exports.insert(
        "Written".into(),
        abstract_type("std/fs", "Written", Type::Bool),
    );
    let written = named("std/fs", "Written");
    m.exports.insert(
        "write".into(),
        fun(
            &["path", "contents"],
            vec![Type::String, Type::String],
            Type::result(written, io_err),
        ),
    );
    m
}

/// Thin Node `std/timer` bindings (M6).
fn mod_timer() -> ModuleBinding {
    let mut m = empty_module("std/timer");
    m.type_exports.insert(
        "Timer".into(),
        abstract_type("std/timer", "Timer", Type::Bool),
    );
    let timer = named("std/timer", "Timer");
    let done = named("std/done", "Done");
    m.exports.insert(
        "sleep".into(),
        fun(
            &["ms"],
            vec![Type::Int],
            Type::task(done.clone(), Type::String),
        ),
    );
    m.exports.insert(
        "after".into(),
        poly(
            &["E"],
            &["ms", "run"],
            vec![
                Type::Int,
                Type::Function {
                    params: vec![],
                    ret: Box::new(Type::task(done.clone(), t_param("E"))),
                },
            ],
            timer.clone(),
        ),
    );
    m.exports.insert(
        "cancel".into(),
        fun(&["of"], vec![timer], done),
    );
    m
}

/// Minimal web/http surface for spec17 and async fixtures.
fn mod_web_http() -> ModuleBinding {
    let mut m = empty_module("web/http");
    // Opaque response handle (abstract brand — not Dynamic).
    m.type_exports.insert(
        "Response".into(),
        TypeBinding {
            kind: TypeBindingKind::Abstract,
            generics: vec![],
            home_module: "web/http".into(),
            underlying: Some(Type::Bool),
        },
    );
    let response = Type::Named {
        name: "Response".into(),
        module: "web/http".into(),
        args: vec![],
    };
    // Shape type so `e.message` works outside the module (spec §17).
    m.type_exports.insert(
        "HttpError".into(),
        TypeBinding {
            kind: TypeBindingKind::Adt,
            generics: vec![],
            home_module: "web/http".into(),
            underlying: None,
        },
    );
    let http_err = Type::Named {
        name: "HttpError".into(),
        module: "web/http".into(),
        args: vec![],
    };
    let http_err_proto = CallProtocol::new(
        vec!["message".into()],
        vec![Type::String],
        http_err.clone(),
        true,
    );
    m.ctor_exports.insert(
        "HttpError".into(),
        CtorBinding {
            type_name: "HttpError".into(),
            home_module: "web/http".into(),
            generics: vec![],
            kind: CtorBindingKind::Shape(vec![("message".into(), Type::String)]),
            result: http_err.clone(),
            protocol: Some(http_err_proto),
        },
    );
    m.exports.insert(
        "get".into(),
        fun(
            &["url"],
            vec![Type::String],
            Type::task(response.clone(), http_err),
        ),
    );
    m.exports.insert(
        "json".into(),
        poly(
            &["T"],
            &["of", "using"],
            vec![response, Type::decoder(t_param("T"))],
            Type::result(
                t_param("T"),
                Type::Named {
                    name: "DecodeError".into(),
                    module: "std/decode".into(),
                    args: vec![],
                },
            ),
        ),
    );
    m
}


fn mod_uint() -> ModuleBinding {
    let mut m = empty_module("std/uint");
    m.exports.insert(
        "fromInt".into(),
        fun(
            &["of"],
            vec![Type::Int],
            Type::option(Type::UInt),
        ),
    );
    m.exports.insert(
        "from".into(),
        fun(
            &["of"],
            vec![Type::Int],
            Type::option(Type::UInt),
        ),
    );
    m.exports.insert(
        "toInt".into(),
        fun(&["of"], vec![Type::UInt], Type::Int),
    );
    m.exports.insert(
        "toString".into(),
        fun(&["of"], vec![Type::UInt], Type::String),
    );
    m
}

fn mod_bytes() -> ModuleBinding {
    let mut m = empty_module("std/bytes");
    m.exports.insert(
        "empty".into(),
        ValueBinding {
            ty: Type::Bytes,
            protocol: None,
            generics: vec![],
        },
    );
    m.exports.insert(
        "length".into(),
        fun(&["of"], vec![Type::Bytes], Type::UInt),
    );
    m.exports.insert(
        "concat".into(),
        fun(&["left", "right"], vec![Type::Bytes, Type::Bytes], Type::Bytes),
    );
    m.exports.insert(
        "slice".into(),
        fun(
            &["of", "from", "to"],
            vec![Type::Bytes, Type::UInt, Type::UInt],
            Type::Bytes,
        ),
    );
    m.exports.insert(
        "fromUtf8".into(),
        fun(&["of"], vec![Type::String], Type::Bytes),
    );
    m.exports.insert(
        "toUtf8".into(),
        fun(&["of"], vec![Type::Bytes], Type::option(Type::String)),
    );
    m
}

/// Fixed-width abstract numeric brand over Int (U8/U16/U32/I32).
fn mod_fixed_width(path: &str, type_name: &str, min: i64, max: i64) -> ModuleBinding {
    let _ = (min, max); // bounds enforced at runtime in JS helpers
    let mut m = empty_module(path);
    m.type_exports.insert(
        type_name.into(),
        abstract_type(path, type_name, Type::Int),
    );
    let ty = named(path, type_name);
    m.exports.insert(
        "fromInt".into(),
        fun(&["of"], vec![Type::Int], Type::option(ty.clone())),
    );
    m.exports.insert(
        "toInt".into(),
        fun(&["of"], vec![ty.clone()], Type::Int),
    );
    m.exports.insert(
        "toString".into(),
        fun(&["of"], vec![ty], Type::String),
    );
    m
}

fn mod_refine() -> ModuleBinding {
    let mut m = empty_module("std/refine");
    // intInRange / uintInRange: predicate helpers (Bool result).
    m.exports.insert(
        "intInRange".into(),
        fun(
            &["of", "min", "max"],
            vec![Type::Int, Type::Int, Type::Int],
            Type::Bool,
        ),
    );
    m.exports.insert(
        "uintInRange".into(),
        fun(
            &["of", "min", "max"],
            vec![Type::UInt, Type::UInt, Type::UInt],
            Type::Bool,
        ),
    );
    m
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

    // Entry/test proof brand is ambient so `main(): Done` / `done()` work without
    // an import (soft-escape; libraries should prefer domain brands). The same
    // type and mint also live in `std/done` for explicit import.
    types.insert(
        "Done".into(),
        TypeBinding {
            kind: TypeBindingKind::Abstract,
            generics: vec![],
            home_module: "std/done".into(),
            underlying: Some(Type::Bool),
        },
    );
    let done_ty = named("std/done", "Done");
    values.insert(
        "done".into(),
        ValueBinding {
            ty: Type::Function {
                params: vec![],
                ret: Box::new(done_ty),
            },
            protocol: None,
            generics: vec![],
        },
    );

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
