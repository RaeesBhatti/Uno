//! Equality comparability (§10.1).
//!
//! A type is comparable iff every component is. Functions, `Task`, and
//! `Dynamic` are never comparable; `Cell` is identity-comparable; abstract
//! types inherit the underlying type's capability.

use super::ty::{
    AbstractTable, AdtTable, CtorShape, Type, Unifier,
};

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
        | Type::Float
        | Type::String
        | Type::Nil
        | Type::Never
        | Type::Param(_)
        | Type::Var(_) => Ok(()),
        Type::Dynamic => Err(Incomparable {
            path: path.to_string(),
            ty: Type::Dynamic,
        }),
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
            // Task and Dynamic-as-named are never comparable.
            if name == "Task" {
                return Err(Incomparable {
                    path: path.to_string(),
                    ty: ty.clone(),
                });
            }
            if name == "Dynamic" {
                return Err(Incomparable {
                    path: path.to_string(),
                    ty: Type::Dynamic,
                });
            }
            // Cell: identity-comparable regardless of payload (payload is not
            // walked for == — same cell, not same contents).
            if name == "Cell" {
                return Ok(());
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
                    return check_at(
                        &underlying,
                        path,
                        unifier,
                        home,
                        abstracts,
                        adts,
                        depth + 1,
                    );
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
                            check_at(
                                &p,
                                &child,
                                unifier,
                                home,
                                abstracts,
                                adts,
                                depth + 1,
                            )?;
                        }
                        CtorShape::Shape(fields) => {
                            for (fname, ft) in fields {
                                let child = join_path(path, &format!("{}.{}", ctor.name, fname));
                                let ft = instantiate_ctor_payload(ft, &adt.params, args);
                                check_at(
                                    &ft,
                                    &child,
                                    unifier,
                                    home,
                                    abstracts,
                                    adts,
                                    depth + 1,
                                )?;
                            }
                        }
                    }
                }
                return Ok(());
            }
            // Unknown named / foreign: treat as comparable (opaque foreign).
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
    let ty = unifier.expand_abstract(ty, home, abstracts);
    let ty = unifier.prune(&ty);
    match ty {
        Type::Int | Type::String | Type::Bool => true,
        Type::Named {
            ref name,
            ref module,
            ref args,
        } => {
            if let Some(info) = abstracts.get(&(module.clone(), name.clone())) {
                let mut map = std::collections::HashMap::new();
                for (param, arg) in info.params.iter().zip(args.iter()) {
                    map.insert(param.clone(), arg.clone());
                }
                let underlying = super::ty::substitute_params(&info.underlying, &map);
                return is_legal_dict_set_key(&underlying, unifier, home, abstracts);
            }
            false
        }
        Type::Param(_) | Type::Var(_) => true, // unconstrained generic; accept
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::ty::{AbstractInfo, Unifier};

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
                    ret: Box::new(Type::Nil),
                },
            ),
        ]);
        let err = check_comparable(&ty, &u, "", &abstracts, &adts).unwrap_err();
        assert_eq!(err.path, "handler");
    }

    #[test]
    fn cell_is_comparable() {
        let u = Unifier::new();
        let abstracts = AbstractTable::new();
        let adts = AdtTable::new();
        let ty = Type::cell(Type::Int);
        assert!(check_comparable(&ty, &u, "", &abstracts, &adts).is_ok());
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
