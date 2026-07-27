//! Equality comparability (§10.1).
//!
//! A type is comparable iff every component is. Functions, `AsyncResult`, and
//! functions and `AsyncResult` are never comparable; abstract
//! types inherit the underlying type's capability.

use std::collections::HashSet;

use super::ty::{AbstractTable, AdtTable, CtorShape, Type, Unifier};

/// Result of a comparability check. `path` is a dotted field/component path
/// naming the first incomparable component (empty when the root type itself
/// is the problem).
#[derive(Debug, Clone, PartialEq)]
pub struct Incomparable {
    pub path: String,
    pub ty: Type,
}

/// Returns `Ok(())` when `ty` may appear under `==` / `!=`, or the first
/// incomparable component with a human-readable path.
pub fn check_comparable(
    ty: &Type,
    unifier: &Unifier,
    home: &str,
    abstracts: &AbstractTable,
    adts: &AdtTable,
) -> Result<(), Incomparable> {
    check_at(ty, "", unifier, home, abstracts, adts, 0)
}

fn check_at(
    ty: &Type,
    path: &str,
    unifier: &Unifier,
    home: &str,
    abstracts: &AbstractTable,
    adts: &AdtTable,
    depth: usize,
) -> Result<(), Incomparable> {
    // Guard against pathological recursive types via unification variables.
    if depth > 64 {
        return Ok(());
    }
    let ty = unifier.expand_abstract(ty, home, abstracts);
    let ty = unifier.prune(&ty);
    match ty {
        Type::Bool
        | Type::Int
        | Type::UInt
        | Type::U8
        | Type::U16
        | Type::U32
        | Type::I32
        | Type::Float
        | Type::String
        | Type::Void
        | Type::Never
        | Type::Param(_)
        | Type::Var(_) => Ok(()),

        Type::Function { .. } => Err(Incomparable {
            path: path.to_string(),
            ty: ty.clone(),
        }),
        Type::Record(fields) => {
            for (name, ft) in &fields {
                let child = join_path(path, name);
                check_at(ft, &child, unifier, home, abstracts, adts, depth + 1)?;
            }
            Ok(())
        }
        Type::Named {
            ref name,
            ref module,
            ref args,
        } => {
            // AsyncResult is never comparable.
            if name == "AsyncResult" {
                return Err(Incomparable {
                    path: path.to_string(),
                    ty: ty.clone(),
                });
            }
            // Abstract outside home: expand via capability (equation hidden,
            // capability not). expand_abstract already did home expansion;
            // outside home the Named form remains — look up underlying for
            // capability inheritance (§10.1).
            if let Some(info) = abstracts.get(&(module.clone(), name.clone())) {
                if info.home_module != home {
                    let mut map = std::collections::HashMap::new();
                    for (param, arg) in info.params.iter().zip(args.iter()) {
                        map.insert(param.clone(), arg.clone());
                    }
                    let underlying = super::ty::substitute_params(&info.underlying, &map);
                    return check_at(&underlying, path, unifier, home, abstracts, adts, depth + 1);
                }
            }
            // Builtin structural containers: recurse into args.
            if matches!(
                name.as_str(),
                "Option" | "Result" | "List" | "Dict" | "Set" | "Decoder"
            ) {
                for (i, a) in args.iter().enumerate() {
                    let child = join_path(path, &format!("<{i}>"));
                    check_at(a, &child, unifier, home, abstracts, adts, depth + 1)?;
                }
                return Ok(());
            }
            // User ADT: every constructor payload/field must be comparable.
            if let Some(adt) = adts.get(&(module.clone(), name.clone())) {
                for ctor in &adt.ctors {
                    match &ctor.kind {
                        CtorShape::Nullary => {}
                        CtorShape::Payload(p) => {
                            let child = join_path(path, &ctor.name);
                            // Instantiate payload params with args.
                            let p = instantiate_ctor_payload(p, &adt.params, args);
                            check_at(&p, &child, unifier, home, abstracts, adts, depth + 1)?;
                        }
                        CtorShape::Shape(fields) => {
                            for f in fields {
                                let child = join_path(path, &format!("{}.{}", ctor.name, f.name));
                                let ft = instantiate_ctor_payload(&f.ty, &adt.params, args);
                                check_at(&ft, &child, unifier, home, abstracts, adts, depth + 1)?;
                            }
                        }
                    }
                }
                return Ok(());
            }
            // Unknown named / foreign: treat as comparable (opaque foreign).
            Ok(())
        }
        Type::CtorSet {
            ref parent_module,
            ref parent_name,
            ref ctors,
            ref args,
        } => {
            // Residual / structural subset: same rules as parent ADT, only listed ctors.
            if let Some(adt) = adts.get(&(parent_module.clone(), parent_name.clone())) {
                for ctor in &adt.ctors {
                    if !ctors.iter().any(|c| c == &ctor.name) {
                        continue;
                    }
                    match &ctor.kind {
                        CtorShape::Nullary => {}
                        CtorShape::Payload(p) => {
                            let child = join_path(path, &ctor.name);
                            let p = instantiate_ctor_payload(p, &adt.params, args);
                            check_at(&p, &child, unifier, home, abstracts, adts, depth + 1)?;
                        }
                        CtorShape::Shape(fields) => {
                            for f in fields {
                                let child = join_path(path, &format!("{}.{}", ctor.name, f.name));
                                let ft = instantiate_ctor_payload(&f.ty, &adt.params, args);
                                check_at(&ft, &child, unifier, home, abstracts, adts, depth + 1)?;
                            }
                        }
                    }
                }
            }
            Ok(())
        }
    }
}

fn instantiate_ctor_payload(ty: &Type, params: &[String], args: &[Type]) -> Type {
    if params.is_empty() || args.is_empty() {
        return ty.clone();
    }
    let mut map = std::collections::HashMap::new();
    for (p, a) in params.iter().zip(args.iter()) {
        map.insert(p.clone(), a.clone());
    }
    super::ty::substitute_params(ty, &map)
}

fn join_path(base: &str, part: &str) -> String {
    if base.is_empty() {
        part.to_string()
    } else {
        format!("{base}.{part}")
    }
}

/// Key types legal for `Dict<K, _>` / `Set<T>` (§10.2): Int, String, Bool,
/// or an abstract type whose underlying (after home expansion / capability
/// inheritance) is one of those.
pub fn is_legal_dict_set_key(
    ty: &Type,
    unifier: &Unifier,
    home: &str,
    abstracts: &AbstractTable,
) -> bool {
    is_legal_dict_set_key_rec(ty, unifier, home, abstracts, &mut HashSet::new())
}

/// Key types legal for dynamic record `has` / `get` / `r[k]` (R-RECORD-INDEX):
/// `String` and all integer-family carriers (`Int`, `UInt`, `U8`…`I32`), or an
/// abstract type over one of those. (Not `Bool` / `Float`.)
pub fn is_legal_record_key(
    ty: &Type,
    unifier: &Unifier,
    home: &str,
    abstracts: &AbstractTable,
) -> bool {
    is_legal_record_key_rec(ty, unifier, home, abstracts, &mut HashSet::new())
}

fn is_legal_record_key_rec(
    ty: &Type,
    unifier: &Unifier,
    home: &str,
    abstracts: &AbstractTable,
    visiting: &mut HashSet<(String, String)>,
) -> bool {
    let ty = unifier.expand_abstract(ty, home, abstracts);
    let ty = unifier.prune(&ty);
    match ty {
        Type::Int | Type::UInt | Type::U8 | Type::U16 | Type::U32 | Type::I32 | Type::String => {
            true
        }
        Type::Named {
            ref name,
            ref module,
            ref args,
        } => {
            let key = (module.clone(), name.clone());
            if !visiting.insert(key.clone()) {
                return false;
            }
            if let Some(info) = abstracts.get(&key) {
                let mut map = std::collections::HashMap::new();
                for (param, arg) in info.params.iter().zip(args.iter()) {
                    map.insert(param.clone(), arg.clone());
                }
                let underlying = super::ty::substitute_params(&info.underlying, &map);
                let ok = is_legal_record_key_rec(&underlying, unifier, home, abstracts, visiting);
                visiting.remove(&key);
                return ok;
            }
            visiting.remove(&key);
            false
        }
        _ => false,
    }
}

fn is_legal_dict_set_key_rec(
    ty: &Type,
    unifier: &Unifier,
    home: &str,
    abstracts: &AbstractTable,
    visiting: &mut HashSet<(String, String)>,
) -> bool {
    let ty = unifier.expand_abstract(ty, home, abstracts);
    let ty = unifier.prune(&ty);
    match ty {
        Type::Int
        | Type::UInt
        | Type::U8
        | Type::U16
        | Type::U32
        | Type::I32
        | Type::String
        | Type::Bool => true,
        Type::Named {
            ref name,
            ref module,
            ref args,
        } => {
            let key = (module.clone(), name.clone());
            if !visiting.insert(key.clone()) {
                // Self-equation brand (e.g. `type Bytes = Bytes`) is not a key type.
                return false;
            }
            if let Some(info) = abstracts.get(&key) {
                let mut map = std::collections::HashMap::new();
                for (param, arg) in info.params.iter().zip(args.iter()) {
                    map.insert(param.clone(), arg.clone());
                }
                let underlying = super::ty::substitute_params(&info.underlying, &map);
                return is_legal_dict_set_key_rec(&underlying, unifier, home, abstracts, visiting);
            }
            false
        }
        Type::Param(_) | Type::Var(_) => true, // unconstrained generic; accept
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::super::ty::{AbstractInfo, Unifier};
    use super::*;

    #[test]
    fn function_field_is_incomparable_with_path() {
        let u = Unifier::new();
        let abstracts = AbstractTable::new();
        let adts = AdtTable::new();
        let ty = Type::Record(vec![
            ("name".into(), Type::String),
            (
                "handler".into(),
                Type::Function {
                    params: vec![Type::Int],
                    ret: Box::new(Type::Bool),
                },
            ),
        ]);
        let err = check_comparable(&ty, &u, "", &abstracts, &adts).unwrap_err();
        assert_eq!(err.path, "handler");
    }

    #[test]
    fn abstract_over_int_is_legal_key() {
        let u = Unifier::new();
        let mut abstracts = AbstractTable::new();
        abstracts.insert(
            ("m".into(), "UserId".into()),
            AbstractInfo {
                home_module: "m".into(),
                params: vec![],
                underlying: Type::Int,
            },
        );
        let ty = Type::Named {
            name: "UserId".into(),
            module: "m".into(),
            args: vec![],
        };
        // Outside home: still legal via capability inheritance.
        assert!(is_legal_dict_set_key(&ty, &u, "other", &abstracts));
    }
}
