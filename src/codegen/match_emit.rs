//! Match compilation → chained conditionals on tag / length / literals (§14).

use crate::ast::{
    CtorPatternArg, ListRest, Pattern, PatternKind, PatternLit, RecordFieldPattern,
};

/// JS condition that tests whether `scrut` matches `pattern` (no bindings).
/// Bindings are emitted separately via [`bind_pattern`].
pub(crate) fn match_condition(scrut: &str, pattern: &Pattern) -> String {
    match &pattern.kind {
        PatternKind::Wildcard | PatternKind::Binding(_) => "true".into(),
        PatternKind::Literal(lit) => match lit {
            PatternLit::Int(n) => format!("({scrut}) === {n}"),
            PatternLit::Str(s) => format!("({scrut}) === {}", js_string(s)),
            PatternLit::Bool(true) => format!("({scrut}) === true"),
            PatternLit::Bool(false) => format!("({scrut}) === false"),
            PatternLit::Void => format!("({scrut}) === null"),
        },
        PatternKind::Ctor(ctor) => {
            let tag = &ctor.ctor.name;
            // Nullary / payload / shape: all multi-ctor forms have `.tag`.
            // Single-ctor shapes are tag-free; if args are shape-named we still
            // just check presence. Nullary with no args: tag or bare equality.
            if ctor.args.is_empty() {
                // Nullary multi-ctor: `{ tag: "None" }` or single-ctor unit.
                format!(
                    "(({scrut}) && typeof ({scrut}) === \"object\" && ({scrut}).tag === {tag})",
                    tag = js_string(tag)
                )
            } else {
                // Discriminate on tag when present; for payload/shape always
                // multi-ctor ADTs have tags. Single-ctor shape patterns still
                // typecheck — treat missing tag as success when fields exist.
                let mut parts = vec![format!(
                    "(({scrut}) && typeof ({scrut}) === \"object\" && (({scrut}).tag === {tag} || ({scrut}).tag === undefined))",
                    tag = js_string(tag)
                )];
                for arg in &ctor.args {
                    match arg {
                        CtorPatternArg::Named { name, pattern } => {
                            let field = format!("({scrut}).{}", name.name);
                            let sub = match_condition(&field, pattern);
                            if sub != "true" {
                                parts.push(format!("({sub})"));
                            }
                        }
                        CtorPatternArg::Bare(p) => {
                            // Payload: `.value`; or shape pun — unknown at emit;
                            // prefer payload `.value` when single bare, else fields.
                            if ctor.args.len() == 1 {
                                let field = format!("({scrut}).value");
                                // Also accept shape-field pun: field named like binding.
                                let alt = if let PatternKind::Binding(b) = &p.kind {
                                    format!("({scrut}).{b}")
                                } else {
                                    field.clone()
                                };
                                // Use value if present else first bare as field access
                                let access = format!(
                                    "(({scrut}).value !== undefined ? ({scrut}).value : {alt})"
                                );
                                let sub = match_condition(&access, p);
                                if sub != "true" {
                                    parts.push(format!("({sub})"));
                                }
                            } else {
                                // Multiple bare args: treat as shape puns by binding name.
                                if let PatternKind::Binding(b) = &p.kind {
                                    let field = format!("({scrut}).{b}");
                                    let sub = match_condition(&field, p);
                                    if sub != "true" {
                                        parts.push(format!("({sub})"));
                                    }
                                }
                            }
                        }
                    }
                }
                parts.join(" && ")
            }
        }
        PatternKind::Record(rec) => {
            let mut parts = vec![format!(
                "(({scrut}) && typeof ({scrut}) === \"object\")"
            )];
            for f in &rec.fields {
                match f {
                    RecordFieldPattern::Pun(n) => {
                        parts.push(format!(
                            "Object.prototype.hasOwnProperty.call(({scrut}), {})",
                            js_string(&n.name)
                        ));
                    }
                    RecordFieldPattern::Named { name, pattern } => {
                        parts.push(format!(
                            "Object.prototype.hasOwnProperty.call(({scrut}), {})",
                            js_string(&name.name)
                        ));
                        let field = format!("({scrut}).{}", name.name);
                        let sub = match_condition(&field, pattern);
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
                    // Exact length.
                    let mut parts = vec![
                        format!("Array.isArray(({scrut}))"),
                        format!("({scrut}).length === {n}"),
                    ];
                    for (i, el) in list.elements.iter().enumerate() {
                        let access = format!("({scrut})[{i}]");
                        let sub = match_condition(&access, el);
                        if sub != "true" {
                            parts.push(format!("({sub})"));
                        }
                    }
                    parts.join(" && ")
                }
                Some(ListRest::Binding(_)) | Some(ListRest::Wildcard(_)) => {
                    let mut parts = vec![
                        format!("Array.isArray(({scrut}))"),
                        format!("({scrut}).length >= {n}"),
                    ];
                    for (i, el) in list.elements.iter().enumerate() {
                        let access = format!("({scrut})[{i}]");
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
        // Or-pattern: match if any alternative matches (R-OR-PATTERN).
        PatternKind::Or(alts) => {
            let parts: Vec<String> = alts
                .iter()
                .map(|a| {
                    let c = match_condition(scrut, a);
                    format!("({c})")
                })
                .collect();
            parts.join(" || ")
        }
    }
}

/// Emit `let` bindings for pattern variables from a matched `scrut`.
/// Returns lines (without trailing newlines).
pub(crate) fn bind_pattern(scrut: &str, pattern: &Pattern) -> Vec<String> {
    let mut out = Vec::new();
    bind_pattern_into(scrut, pattern, &mut out);
    out
}

fn bind_pattern_into(scrut: &str, pattern: &Pattern, out: &mut Vec<String>) {
    match &pattern.kind {
        PatternKind::Wildcard | PatternKind::Literal(_) => {}
        PatternKind::Binding(name) => {
            out.push(format!("const {} = ({scrut});", js_ident(name)));
        }
        PatternKind::Ctor(ctor) => {
            for arg in &ctor.args {
                match arg {
                    CtorPatternArg::Named { name, pattern } => {
                        let field = format!("({scrut}).{}", name.name);
                        bind_pattern_into(&field, pattern, out);
                    }
                    CtorPatternArg::Bare(p) => {
                        if ctor.args.len() == 1 {
                            match &p.kind {
                                PatternKind::Binding(b) => {
                                    // Payload binding OR shape pun.
                                    out.push(format!(
                                        "const {} = (({scrut}).value !== undefined ? ({scrut}).value : ({scrut}).{b});",
                                        js_ident(b)
                                    ));
                                }
                                _ => {
                                    let access = format!(
                                        "(({scrut}).value !== undefined ? ({scrut}).value : ({scrut}))"
                                    );
                                    bind_pattern_into(&access, p, out);
                                }
                            }
                        } else if let PatternKind::Binding(b) = &p.kind {
                            out.push(format!(
                                "const {} = ({scrut}).{b};",
                                js_ident(b)
                            ));
                        } else {
                            bind_pattern_into(scrut, p, out);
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
                            "const {} = ({scrut}).{};",
                            js_ident(&n.name),
                            n.name
                        ));
                    }
                    RecordFieldPattern::Named { name, pattern } => {
                        let field = format!("({scrut}).{}", name.name);
                        bind_pattern_into(&field, pattern, out);
                    }
                }
            }
        }
        PatternKind::List(list) => {
            for (i, el) in list.elements.iter().enumerate() {
                let access = format!("({scrut})[{i}]");
                bind_pattern_into(&access, el, out);
            }
            match &list.rest {
                Some(ListRest::Binding(n)) => {
                    let start = list.elements.len();
                    out.push(format!(
                        "const {} = __ono.list(({scrut}).slice({start}));",
                        js_ident(&n.name)
                    ));
                }
                Some(ListRest::Wildcard(_)) | None => {}
            }
        }
        PatternKind::As { inner, name } => {
            out.push(format!(
                "const {} = ({scrut});",
                js_ident(&name.name)
            ));
            bind_pattern_into(scrut, inner, out);
        }
        PatternKind::Or(alts) => {
            // Bindings from the successful alternative. Checker requires the
            // same names across alts; emit an IIFE that tries each alt and
            // returns a binding record, then unpack.
            //
            // Binding-free or-patterns (string/nullary literals) need no
            // bindings — skip. With bindings: try each alt in order and
            // assign from the first that matches.
            let has_bindings = alts.iter().any(pattern_has_bindings);
            if !has_bindings {
                return;
            }
            // Collect the shared binding names from the first alt.
            let mut names = Vec::new();
            collect_binding_names(&alts[0], &mut names);
            if names.is_empty() {
                return;
            }
            // For each name, emit: const x = (() => { if (c0) { …; return v0; }
            // else if (c1) { …; return v1; } … })();
            // Simpler approach: nested if/else that sets locals.
            // Use a block with let assignments via a temp object.
            let tmp = format!("__or{}", out.len());
            out.push(format!("let {tmp};"));
            for (i, alt) in alts.iter().enumerate() {
                let cond = match_condition(scrut, alt);
                let kw = if i == 0 { "if" } else { "else if" };
                out.push(format!("{kw} ({cond}) {{"));
                // Bind this alt's variables into the temp object.
                let mut alt_binds = Vec::new();
                bind_pattern_into(scrut, alt, &mut alt_binds);
                out.push(format!("  {tmp} = {{}};"));
                for line in &alt_binds {
                    // `const name = …;` → assign onto tmp.
                    if let Some(rest) = line.strip_prefix("const ") {
                        if let Some((name, rhs)) = rest.split_once(" = ") {
                            let rhs = rhs.trim_end_matches(';');
                            out.push(format!("  {tmp}.{name} = {rhs};"));
                        }
                    }
                }
                out.push("}".into());
            }
            for name in &names {
                out.push(format!(
                    "const {} = {tmp}.{};",
                    js_ident(name),
                    js_ident(name)
                ));
            }
        }
    }
}

fn pattern_has_bindings(pat: &Pattern) -> bool {
    let mut names = Vec::new();
    collect_binding_names(pat, &mut names);
    !names.is_empty()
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
            // Names are the same across alts; collect from first.
            if let Some(first) = alts.first() {
                collect_binding_names(first, out);
            }
        }
    }
}

pub(crate) fn js_ident(name: &str) -> String {
    // Ono idents are already JS-safe camelCase / PascalCase; only reserve words.
    match name {
        "new" | "class" | "default" | "import" | "export" | "await" | "yield" | "enum"
        | "extends" | "super" | "static" | "implements" | "package" | "private"
        | "protected" | "public" | "interface" | "void" | "delete" | "typeof"
        | "instanceof" | "in" | "of" | "with" | "eval" | "arguments" | "let"
        | "const" | "var" | "function" | "return" | "if" | "else" | "switch"
        | "case" | "break" | "continue" | "for" | "while" | "do" | "try"
        | "catch" | "finally" | "throw" | "debugger" | "this" | "null"
        | "true" | "false" | "undefined" => format!("_{name}"),
        _ => name.to_string(),
    }
}

pub(crate) fn js_string(s: &str) -> String {
    let mut out = String::from("\"");
    for ch in s.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}
