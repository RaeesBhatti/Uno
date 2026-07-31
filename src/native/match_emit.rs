//! Match compilation for native Rust (mirrors JS match semantics).

use crate::ast::{CtorPatternArg, ListRest, Pattern, PatternKind, PatternLit, RecordFieldPattern};

/// Rust condition that tests whether `scrut` matches `pattern`.
pub(crate) fn match_condition(scrut: &str, pattern: &Pattern) -> String {
    match &pattern.kind {
        PatternKind::Wildcard | PatternKind::Binding(_) => "true".into(),
        PatternKind::Literal(lit) => match lit {
            PatternLit::Int(n) => format!("(is_int(&{scrut}) && as_int(&{scrut}) == {n}i64)"),
            PatternLit::Str(s) => {
                format!("(is_string(&{scrut}) && as_str(&{scrut}) == {})", rs_string(s))
            }
            PatternLit::Bool(true) => format!("(is_bool(&{scrut}) && as_bool(&{scrut}))"),
            PatternLit::Bool(false) => format!("(is_bool(&{scrut}) && !as_bool(&{scrut}))"),
            PatternLit::Void => format!("is_null(&{scrut})"),
        },
        PatternKind::Ctor(ctor) => {
            let tag = &ctor.ctor.name;
            if ctor.args.is_empty() {
                format!("is_ctor(&{scrut}, {})", rs_string(tag))
            } else {
                let mut clean = vec![format!(
                    "(is_ctor(&{scrut}, {t}) || is_record(&{scrut}))",
                    t = rs_string(tag)
                )];
                for arg in &ctor.args {
                    match arg {
                        CtorPatternArg::Named { name, pattern } => {
                            clean.push(format!("has_field(&{scrut}, {})", rs_string(&name.name)));
                            let field_e = format!("field(&{scrut}, {})", rs_string(&name.name));
                            let sub = match_condition(&field_e, pattern);
                            if sub != "true" {
                                clean.push(format!("({sub})"));
                            }
                        }
                        CtorPatternArg::Bare(p) => {
                            if ctor.args.len() == 1 {
                                let access = format!("payload_value(&{scrut})");
                                let sub = match_condition(&access, p);
                                if sub != "true" {
                                    clean.push(format!("({sub})"));
                                }
                            } else if let PatternKind::Binding(b) = &p.kind {
                                clean.push(format!("has_field(&{scrut}, {})", rs_string(b)));
                            }
                        }
                    }
                }
                clean.join(" && ")
            }
        }
        PatternKind::Record(rec) => {
            let mut parts = vec![format!("(is_record(&{scrut}) || is_adt(&{scrut}))")];
            for f in &rec.fields {
                match f {
                    RecordFieldPattern::Pun(n) => {
                        parts.push(format!("has_field(&{scrut}, {})", rs_string(&n.name)));
                    }
                    RecordFieldPattern::Named { name, pattern } => {
                        parts.push(format!("has_field(&{scrut}, {})", rs_string(&name.name)));
                        let field_e = format!("field(&{scrut}, {})", rs_string(&name.name));
                        let sub = match_condition(&field_e, pattern);
                        if sub != "true" {
                            parts.push(format!("({sub})"));
                        }
                    }
                }
            }
            parts.join(" && ")
        }
        PatternKind::List(list) => {
            let n = list.elements.len();
            match &list.rest {
                None => {
                    let mut parts = vec![
                        format!("is_list(&{scrut})"),
                        format!("list_len(&{scrut}) == {n}"),
                    ];
                    for (i, el) in list.elements.iter().enumerate() {
                        let access = format!("list_get(&{scrut}, {i})");
                        let sub = match_condition(&access, el);
                        if sub != "true" {
                            parts.push(format!("({sub})"));
                        }
                    }
                    parts.join(" && ")
                }
                Some(ListRest::Binding(_)) | Some(ListRest::Wildcard(_)) => {
                    let mut parts = vec![
                        format!("is_list(&{scrut})"),
                        format!("list_len(&{scrut}) >= {n}"),
                    ];
                    for (i, el) in list.elements.iter().enumerate() {
                        let access = format!("list_get(&{scrut}, {i})");
                        let sub = match_condition(&access, el);
                        if sub != "true" {
                            parts.push(format!("({sub})"));
                        }
                    }
                    parts.join(" && ")
                }
            }
        }
        PatternKind::As { inner, .. } => match_condition(scrut, inner),
        PatternKind::Or(alts) => alts
            .iter()
            .map(|a| format!("({})", match_condition(scrut, a)))
            .collect::<Vec<_>>()
            .join(" || "),
    }
}

/// Emit Rust local bindings for pattern variables from a matched `scrut`.
pub(crate) fn bind_pattern(scrut: &str, pattern: &Pattern) -> Vec<String> {
    let mut out = Vec::new();
    bind_into(scrut, pattern, &mut out);
    out
}

fn bind_into(scrut: &str, pattern: &Pattern, out: &mut Vec<String>) {
    match &pattern.kind {
        PatternKind::Wildcard | PatternKind::Literal(_) => {}
        PatternKind::Binding(name) => {
            out.push(format!("let {} = ({scrut}).clone();", rs_ident(name)));
        }
        PatternKind::Ctor(ctor) => {
            for arg in &ctor.args {
                match arg {
                    CtorPatternArg::Named { name, pattern } => {
                        let field_e = format!("field(&{scrut}, {})", rs_string(&name.name));
                        bind_into(&field_e, pattern, out);
                    }
                    CtorPatternArg::Bare(p) => {
                        if ctor.args.len() == 1 {
                            match &p.kind {
                                PatternKind::Binding(b) => {
                                    let bn = rs_string(b);
                                    out.push(format!(
                                        "let {} = if has_field(&{scrut}, \"value\") {{ field(&{scrut}, \"value\") }} else if has_field(&{scrut}, {bn}) {{ field(&{scrut}, {bn}) }} else {{ payload_value(&{scrut}) }};",
                                        rs_ident(b)
                                    ));
                                }
                                _ => {
                                    let access = format!("payload_value(&{scrut})");
                                    bind_into(&access, p, out);
                                }
                            }
                        } else if let PatternKind::Binding(b) = &p.kind {
                            out.push(format!(
                                "let {} = field(&{scrut}, {});",
                                rs_ident(b),
                                rs_string(b)
                            ));
                        } else {
                            bind_into(scrut, p, out);
                        }
                    }
                }
            }
        }
        PatternKind::Record(rec) => {
            for f in &rec.fields {
                match f {
                    RecordFieldPattern::Pun(n) => {
                        out.push(format!(
                            "let {} = field(&{scrut}, {});",
                            rs_ident(&n.name),
                            rs_string(&n.name)
                        ));
                    }
                    RecordFieldPattern::Named { name, pattern } => {
                        let field_e = format!("field(&{scrut}, {})", rs_string(&name.name));
                        bind_into(&field_e, pattern, out);
                    }
                }
            }
        }
        PatternKind::List(list) => {
            for (i, el) in list.elements.iter().enumerate() {
                let access = format!("list_get(&{scrut}, {i})");
                bind_into(&access, el, out);
            }
            if let Some(ListRest::Binding(n)) = &list.rest {
                let start = list.elements.len();
                out.push(format!(
                    "let {} = list_slice(&{scrut}, {start});",
                    rs_ident(&n.name)
                ));
            }
        }
        PatternKind::As { inner, name } => {
            out.push(format!("let {} = ({scrut}).clone();", rs_ident(&name.name)));
            bind_into(scrut, inner, out);
        }
        PatternKind::Or(alts) => {
            let mut names = Vec::new();
            if let Some(first) = alts.first() {
                collect_binding_names(first, &mut names);
            }
            if names.is_empty() {
                return;
            }
            for name in &names {
                out.push(format!("let mut {}: OnoVal;", rs_ident(name)));
            }
            for (i, alt) in alts.iter().enumerate() {
                let cond = match_condition(scrut, alt);
                let kw = if i == 0 { "if" } else { "else if" };
                out.push(format!("{kw} {cond} {{"));
                let mut alt_binds = Vec::new();
                bind_into(scrut, alt, &mut alt_binds);
                for line in alt_binds {
                    if let Some(rest) = line.strip_prefix("let ") {
                        if let Some((name, rhs)) = rest.split_once(" = ") {
                            let name = name.trim();
                            let rhs = rhs.trim_end_matches(';');
                            out.push(format!("  {name} = {rhs};"));
                        }
                    }
                }
                out.push("}".into());
            }
        }
    }
}

fn collect_binding_names(pat: &Pattern, out: &mut Vec<String>) {
    match &pat.kind {
        PatternKind::Wildcard | PatternKind::Literal(_) => {}
        PatternKind::Binding(name) => {
            if !out.iter().any(|n| n == name) {
                out.push(name.clone());
            }
        }
        PatternKind::Ctor(ctor) => {
            for arg in &ctor.args {
                match arg {
                    CtorPatternArg::Named { pattern, .. } | CtorPatternArg::Bare(pattern) => {
                        collect_binding_names(pattern, out);
                    }
                }
            }
        }
        PatternKind::Record(rec) => {
            for f in &rec.fields {
                match f {
                    RecordFieldPattern::Pun(n) => {
                        if !out.iter().any(|x| x == &n.name) {
                            out.push(n.name.clone());
                        }
                    }
                    RecordFieldPattern::Named { pattern, .. } => {
                        collect_binding_names(pattern, out);
                    }
                }
            }
        }
        PatternKind::List(list) => {
            for el in &list.elements {
                collect_binding_names(el, out);
            }
            if let Some(ListRest::Binding(n)) = &list.rest {
                if !out.iter().any(|x| x == &n.name) {
                    out.push(n.name.clone());
                }
            }
        }
        PatternKind::As { inner, name } => {
            if !out.iter().any(|x| x == &name.name) {
                out.push(name.name.clone());
            }
            collect_binding_names(inner, out);
        }
        PatternKind::Or(alts) => {
            if let Some(first) = alts.first() {
                collect_binding_names(first, out);
            }
        }
    }
}

pub(crate) fn rs_ident(name: &str) -> String {
    match name {
        "as" | "async" | "await" | "break" | "const" | "continue" | "crate" | "dyn" | "else"
        | "enum" | "extern" | "false" | "fn" | "for" | "if" | "impl" | "in" | "let" | "loop"
        | "match" | "mod" | "move" | "mut" | "pub" | "ref" | "return" | "self" | "Self"
        | "static" | "struct" | "super" | "trait" | "true" | "type" | "unsafe" | "use"
        | "where" | "while" | "main" | "box" | "try" | "yield" => format!("ono_{name}"),
        _ => name.replace('$', "_"),
    }
}

pub(crate) fn rs_string(s: &str) -> String {
    format!("{s:?}")
}
