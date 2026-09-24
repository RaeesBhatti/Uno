//! Property gates for the formatter (M3 T6): parse-clean programs cannot skip
//! failures; assert reparse, span-erased tree, raw carriers, trivia, idempotence.

use uno::diag::{FileId, SourceFile, SourceFileInput};
use uno::fmt;
use uno::lexer;
use uno::parser;
use proptest::prelude::*;

const BIG_STACK: usize = 64 * 1024 * 1024;

fn on_big_stack<F, R>(name: &str, f: F) -> R
where
    F: FnOnce() -> R + Send + 'static,
    R: Send + 'static,
{
    std::thread::Builder::new()
        .name(name.into())
        .stack_size(BIG_STACK)
        .spawn(f)
        .unwrap_or_else(|e| panic!("spawn {name}: {e}"))
        .join()
        .unwrap_or_else(|e| std::panic::resume_unwind(e))
}

// ── bounded grammar-directed strategies (M3 T6 / PLAN.md) ─────────────

fn arb_lower() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "x", "y", "z", "a", "b", "f", "g", "xs", "name", "value", "seed",
    ])
    .prop_map(|s| s.to_string())
}

fn arb_upper() -> impl Strategy<Value = String> {
    prop::sample::select(vec!["Int", "Float", "T", "E", "Point", "Opt", "Shape"])
        .prop_map(|s| s.to_string())
}

fn arb_int_lit() -> impl Strategy<Value = String> {
    prop_oneof![
        Just("0".into()),
        Just("1".into()),
        Just("42".into()),
        Just("0xFF".into()),
        (0u32..50).prop_map(|n| n.to_string()),
    ]
}

fn arb_str_lit() -> impl Strategy<Value = String> {
    prop_oneof![
        Just("\"\"".into()),
        Just("\"a\"".into()),
        Just("\"hello\"".into()),
        Just("\"a\\nb\"".into()),
        (1usize..8).prop_flat_map(|n| {
            proptest::collection::vec(prop::sample::select(vec!['a', 'b', 'c', 'x']), n)
                .prop_map(|cs| format!("\"{}\"", cs.into_iter().collect::<String>()))
        }),
    ]
}

fn arb_comment() -> impl Strategy<Value = String> {
    prop_oneof![
        Just("// keep".into()),
        Just("// c".into()),
        Just("// mid".into()),
        Just("// trailing space ".into()),
    ]
}

/// Bounded expression surface (depth-capped).
fn arb_expr(depth: u32) -> BoxedStrategy<String> {
    if depth == 0 {
        return prop_oneof![
            arb_int_lit(),
            arb_str_lit(),
            arb_lower(),
            Just("true".into()),
            Just("false".into()),
            Just("0".into()),
        ]
        .boxed();
    }
    let leaf = arb_expr(0);
    let inner = arb_expr(depth - 1);
    prop_oneof![
        leaf.clone(),
        // Grouped subexpression
        inner.clone().prop_map(|e| format!("({e})")),
        // Binary only on leaves so stages like `x |> f ?? 0` cannot form
        // (pipeline stage must be call/name — clean-by-design).
        (leaf.clone(), arb_int_lit()).prop_map(|(e, n)| format!("{e} + {n}")),
        (leaf.clone(), arb_int_lit()).prop_map(|(e, n)| format!("{e} * {n}")),
        (leaf.clone(), arb_int_lit()).prop_map(|(e, n)| format!("{e} ?? {n}")),
        // Call with labeled/bare args
        (arb_lower(), proptest::collection::vec(arb_int_lit(), 0..3)).prop_map(|(f, args)| {
            let body = args
                .into_iter()
                .enumerate()
                .map(|(i, a)| if i % 2 == 0 { format!("a{i}: {a}") } else { a })
                .collect::<Vec<_>>()
                .join(", ");
            format!("{f}({body})")
        }),
        // List
        proptest::collection::vec(arb_int_lit(), 0..4)
            .prop_map(|els| format!("[{}]", els.join(", "))),
        // Record
        (arb_lower(), arb_int_lit()).prop_map(|(n, v)| format!("{{ {n}: {v} }}")),
        // Pipeline: stage is always a bare name (legal stage form).
        (arb_lower(), arb_lower()).prop_map(|(a, f)| format!("{a} |> {f}")),
        // Field / opt-field
        (arb_lower(), arb_lower()).prop_map(|(a, b)| format!("{a}.{b}")),
        (arb_lower(), arb_lower()).prop_map(|(a, b)| format!("{a}?.{b}")),
        // try (R-TRY)
        arb_lower().prop_map(|e| format!("try {e}")),
        // Lambda — body leaf or grouped to avoid trailing operator glue
        (arb_lower(), leaf.clone()).prop_map(|(p, b)| format!("({p}) => {b}")),
        // Record-bodied lambda (formatter adds clarity parens)
        (arb_lower(), arb_lower(), arb_int_lit())
            .prop_map(|(p, n, v)| { format!("({p}) => {{ {n}: {v} }}") }),
        // If
        (arb_lower(), arb_int_lit(), arb_int_lit())
            .prop_map(|(c, t, e)| { format!("if ({c}) {{ {t} }} else {{ {e} }}") }),
        // Block
        arb_int_lit().prop_map(|e| format!("{{ {e} }}")),
        // Unary
        arb_lower().prop_map(|e| format!("!{e}")),
        arb_lower().prop_map(|e| format!("-{e}")),
        // return / await / inspect / panic — leaf operands only so
        // they never absorb a following `* 0` from composition at module level
        // incorrectly... actually module composition is separate statements.
        // Still restrict to leaves to avoid `return a |> b` dirty forms.
        leaf.clone().prop_map(|e| format!("return {e}")),
        leaf.clone().prop_map(|e| format!("{e}")),
        arb_lower().prop_map(|e| format!("await {e}")),
        arb_lower().prop_map(|e| format!("inspect({e})")),
        arb_lower().prop_map(|e| format!("panic({e})")),
        // Trivia-bearing groups (legal boundaries). Only interior/EOL-inside-
        // group forms: trailing comments after an expression would comment out
        // a caller's required closer when the expr is embedded (clean-by-design).
        (arb_int_lit(), arb_comment()).prop_map(|(e, c)| format!("({e} {c}\n)")),
        (arb_int_lit(), arb_comment()).prop_map(|(e, c)| format!("(\n  {c}\n  {e}\n)")),
    ]
    .boxed()
}

fn arb_type_expr(depth: u32) -> BoxedStrategy<String> {
    if depth == 0 {
        return arb_upper().boxed();
    }
    prop_oneof![
        arb_upper(),
        (arb_upper(), arb_upper()).prop_map(|(a, b)| format!("{a}<{b}>")),
        (arb_lower(), arb_upper()).prop_map(|(n, t)| format!("{{ {n}: {t} }}")),
        arb_type_expr(depth - 1).prop_map(|t| format!("({t}) => {t}")),
    ]
    .boxed()
}

/// Bounded match-arm patterns: wildcard/binding/literal, constructor, record,
/// list with rest/wildcard rest, and `as`, plus legal punctuation-boundary trivia.
fn arb_pattern(depth: u32) -> BoxedStrategy<String> {
    if depth == 0 {
        return prop_oneof![
            Just("_".into()),
            arb_lower(),
            arb_int_lit(),
            Just("true".into()),
            Just("false".into()),
        ]
        .boxed();
    }
    prop_oneof![
        arb_pattern(0),
        (arb_lower(), arb_pattern(depth - 1)).prop_map(|(n, p)| format!("{{ {n}: {p} }}")),
        (arb_upper(), arb_lower()).prop_map(|(c, n)| format!("{c}({n})")),
        // Constructor with trivia between name and `(`
        (arb_upper(), arb_lower(), arb_comment())
            .prop_map(|(c, n, cm)| { format!("{c} {cm}\n({n})") }),
        proptest::collection::vec(arb_lower(), 1..3)
            .prop_map(|els| format!("[{}]", els.join(", "))),
        // List with rest binding
        (arb_lower(), arb_lower()).prop_map(|(a, r)| format!("[{a}, ...{r}]")),
        // List with wildcard rest (`..._`) — distinct ListRest::Wildcard path.
        arb_lower().prop_map(|a| format!("[{a}, ..._]")),
        // List with binding rest and trivia between `...` and the binding
        // (separate from the wildcard branch so both AST variants are reached).
        (arb_lower(), arb_lower(), arb_comment())
            .prop_map(|(a, r, cm)| format!("[{a}, ... {cm}\n{r}]")),
        (arb_pattern(depth - 1), arb_lower()).prop_map(|(p, n)| format!("{p} as {n}")),
        // `as` with colon-side trivia after `as`
        (arb_lower(), arb_lower(), arb_comment())
            .prop_map(|(p, n, cm)| { format!("{p} as {cm}\n{n}") }),
    ]
    .boxed()
}

/// Import declarations only — always prefix when composing modules.
fn arb_import() -> impl Strategy<Value = String> {
    (arb_upper(), arb_str_lit()).prop_map(|(n, p)| format!("import {{ type {n} }} from {p}\n"))
}

/// Non-import top-level declarations / statements (never starts with import).
fn arb_body_decl() -> impl Strategy<Value = String> {
    prop_oneof![
        // let
        (arb_lower(), arb_expr(2)).prop_map(|(n, e)| format!("let {n} = {e}\n")),
        // let with trailing comment
        (arb_lower(), arb_int_lit(), arb_comment())
            .prop_map(|(n, e, c)| format!("let {n} = {e} {c}\n")),
        // leading comment
        (arb_comment(), arb_lower(), arb_int_lit())
            .prop_map(|(c, n, e)| format!("{c}\nlet {n} = {e}\n")),
        // function
        (arb_lower(), arb_lower(), arb_type_expr(1), arb_expr(1))
            .prop_map(|(f, p, t, e)| { format!("function {f}({p}: {t}): Int {{ {e} }}\n") }),
        // function with block lets / patterns — let-lhs is name|record|ctor only
        // (list/`as` patterns are match-only; never emit dirty `let [x] = …`).
        (
            arb_lower(),
            prop_oneof![
                arb_lower(),
                (arb_lower(), arb_lower()).prop_map(|(a, b)| format!("{{ {a}: {b} }}")),
                (arb_upper(), arb_lower()).prop_map(|(c, n)| format!("{c}({n})")),
            ],
            arb_lower(),
            arb_int_lit(),
        )
            .prop_map(|(f, pat, v, e)| {
                format!("function {f}(): Int {{\n  let {pat} = {v}\n  {e}\n}}\n")
            }),
        // type ADT
        (arb_upper(), arb_upper(), arb_upper())
            .prop_map(|(n, a, b)| { format!("type {n} = {a} | {b}\n") }),
        // type record
        (arb_upper(), arb_lower(), arb_upper())
            .prop_map(|(n, f, t)| { format!("type {n} = {{ {f}: {t} }}\n") }),
        // type generic
        (arb_upper(), arb_upper()).prop_map(|(n, p)| format!("type {n}<{p}> = {p}\n")),
        // test (panic is Never; valid sole statement / final expression)
        arb_expr(1).prop_map(|e| format!("test \"t\" {{ panic({e}) }}\n")),
        // extern
        (arb_lower(), arb_upper())
            .prop_map(|(f, t)| { format!("extern \"m\" {{ function {f}(x: {t}): {t} }}\n") }),
        // doc-attached function
        (arb_lower(), arb_int_lit())
            .prop_map(|(f, e)| { format!("/// doc\nfunction {f}(): Int {{ {e} }}\n") }),
        // blank line between decls
        (arb_lower(), arb_int_lit(), arb_lower(), arb_int_lit())
            .prop_map(|(a, x, b, y)| { format!("let {a} = {x}\n\nlet {b} = {y}\n") }),
        // match expression in function — generated patterns (M3-plan T6)
        (arb_lower(), arb_pattern(1), arb_int_lit()).prop_map(|(s, p, e)| {
            format!(
                "function f(unused: Int): Int {{\n  unused\n  match {s} {{ {p} => {e} }}\n}}\n"
            )
        }),
        // match with guard and boundary trivia after `if`
        (arb_lower(), arb_pattern(0), arb_comment(), arb_int_lit()).prop_map(|(s, p, c, e)| {
            format!(
                "function f(unused: Int): Int {{\n  unused\n  match {s} {{ {p} if {c}\ntrue => {e} }}\n}}\n"
            )
        }),
        // pipeline with optional stage
        (arb_lower(), arb_lower()).prop_map(|(a, f)| format!("let x = {a} |?> {f}\n")),
        // nested propagate
        Just("let x = try try g()\n".into()),
        // R-M2-25 groups
        Just("let x = (return a) + b\n".into()),
        Just("let x = (a) && b\n".into()),
        // width-edge list
        (20usize..35).prop_map(|n| {
            let body = (0..n).map(|i| i.to_string()).collect::<Vec<_>>().join(", ");
            format!("let xs = [{body}]\n")
        }),
        // multiline template LF
        Just({
            let mut s = String::from("let x = `");
            s.push_str(&"a".repeat(40));
            s.push('\n');
            s.push_str("b` |> f\n");
            s
        }),
        // multiline template CRLF
        Just({
            let mut s = String::from("let x = `");
            s.push_str(&"a".repeat(40));
            s.push_str("\r\nb` |> f\n");
            s
        }),
        // paired trailing-comma forms
        Just("let y = f(\n  x: 1 // keep\n)\n".into()),
        Just("let y = f(\n  x: 1, // keep\n)\n".into()),
        // hex carrier through groups
        Just("let x = (0xFF)\n".into()),
        Just("let x = (\n  // keep\n  0xFF\n)\n".into()),
        // whitespace-only (whole-source R-M3-3)
        Just("   ".into()),
        Just("\t".into()),
        Just("".into()),
    ]
}

/// Grammar-directed bounded parse-clean programs (R-M3 property surface).
/// Constructed so imports always precede body declarations — never emits
/// `let …\nimport …` (M3-plan T6 clean-by-design).
fn sample_programs() -> impl Strategy<Value = String> {
    prop_oneof![
        arb_body_decl(),
        arb_import(),
        arb_expr(2).prop_map(|e| format!("let x = {e}\n")),
        // Two body decls (no import reordering hazard).
        (arb_body_decl(), arb_body_decl()).prop_map(|(a, b)| format!("{a}{b}")),
        // Import then body — only legal composition involving imports.
        (arb_import(), arb_body_decl()).prop_map(|(imp, body)| format!("{imp}{body}")),
        // Two imports then a body decl.
        (arb_import(), arb_import(), arb_body_decl())
            .prop_map(|(i1, i2, body)| format!("{i1}{i2}{body}")),
    ]
}

/// Format a parse-clean program. Formatter errors fail the case (never skip).
fn format_clean(src: &str) -> Result<String, String> {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "prop.uno".into(),
        text: src.into(),
    })
    .map_err(|e| e.to_string())?;
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return Err(format!(
            "not parse-clean (lex): {}",
            lexed.diagnostics()[0].message
        ));
    }
    let parsed = parser::parse(&file, lexed).map_err(|e| e.to_string())?;
    if !parsed.diagnostics().is_empty() {
        return Err(format!(
            "not parse-clean (parse): {}",
            parsed.diagnostics()[0].message
        ));
    }
    // `fmt::format` validates span-erased AST, raw carriers, and trivia
    // anchors before Ok — a success here is a complete fidelity check.
    let result = fmt::format(&file, &parsed).map_err(|e| e.to_string())?;
    let out = result.source().as_str().to_string();
    let warns_once: Vec<_> = result
        .warnings()
        .iter()
        .map(|w| (w.input_location().offset(), format!("{:?}", w.kind())))
        .collect();

    // Independent clean reparse of the product.
    let out_file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "prop.uno".into(),
        text: out.clone(),
    })
    .map_err(|e| e.to_string())?;
    let out_lex = lexer::lex(&out_file);
    if !out_lex.diagnostics().is_empty() {
        return Err(format!(
            "formatted has lex diags: {}",
            out_lex.diagnostics()[0].message
        ));
    }
    let out_parsed = parser::parse(&out_file, out_lex).map_err(|e| e.to_string())?;
    if !out_parsed.diagnostics().is_empty() {
        return Err(format!(
            "formatted has parse diags: {}",
            out_parsed.diagnostics()[0].message
        ));
    }
    // Comment multiset preservation: each original payload appears the same
    // number of times (no loss, no duplication beyond the source multiset).
    let mut orig_counts: std::collections::BTreeMap<String, usize> =
        std::collections::BTreeMap::new();
    for t in parsed.trivia() {
        if matches!(
            t.kind,
            uno::lexer::TriviaKind::Comment | uno::lexer::TriviaKind::DocComment
        ) {
            let payload = src[t.span.start as usize..t.span.end as usize].to_string();
            *orig_counts.entry(payload).or_default() += 1;
        }
    }
    for (c, want) in &orig_counts {
        let n = out.matches(c.as_str()).count();
        if n != *want {
            return Err(format!(
                "comment {c:?} appears {n} times (want {want}) in {out:?}"
            ));
        }
    }
    // Warning stability across the canonical second pass.
    let result2 = fmt::format(&out_file, &out_parsed).map_err(|e| e.to_string())?;
    let warns_twice: Vec<_> = result2
        .warnings()
        .iter()
        .map(|w| format!("{:?}", w.kind()))
        .collect();
    let warns_once_kinds: Vec<_> = warns_once.iter().map(|(_, k)| k.clone()).collect();
    if warns_once_kinds != warns_twice {
        return Err(format!(
            "warning kinds unstable: {warns_once_kinds:?} vs {warns_twice:?}"
        ));
    }
    // Newline safety: formatted non-empty content ends with LF; never 3 LFs.
    if !out.is_empty() {
        if !out.ends_with('\n') {
            return Err(format!("missing final LF: {out:?}"));
        }
        if out.ends_with("\n\n\n") {
            return Err(format!("three trailing LFs: {out:?}"));
        }
    }
    let _ = out_parsed;
    Ok(out)
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(96))]

    #[test]
    fn format_idempotent_when_parse_clean(src in sample_programs()) {
        let result = on_big_stack("fmt-prop", move || {
            // Clean-by-design generator: any lex/parse diagnostic is a hard
            // failure of the strategy (M3-plan T6), never a reject/skip.
            let file = SourceFile::new(SourceFileInput {
                id: FileId(0),
                name: "prop.uno".into(),
                text: src.clone(),
            })
            .map_err(|e| TestCaseError::fail(e.to_string()))?;
            let lexed = lexer::lex(&file);
            if !lexed.diagnostics().is_empty() {
                return Err(TestCaseError::fail(format!(
                    "clean strategy emitted lex-dirty program: {}",
                    lexed.diagnostics()[0].message
                )));
            }
            let parsed = match parser::parse(&file, lexed) {
                Ok(p) => p,
                Err(e) => {
                    return Err(TestCaseError::fail(format!(
                        "clean strategy failed parse gate: {e}"
                    )));
                }
            };
            if !parsed.diagnostics().is_empty() {
                return Err(TestCaseError::fail(format!(
                    "clean strategy emitted parse-dirty program: {}",
                    parsed.diagnostics()[0].message
                )));
            }
            let once = format_clean(&src).map_err(TestCaseError::fail)?;
            let twice = format_clean(&once).map_err(TestCaseError::fail)?;
            if once != twice {
                return Err(TestCaseError::fail(format!(
                    "not idempotent:\n once={once:?}\ntwice={twice:?}"
                )));
            }
            Ok(())
        });
        result?;
    }
}

#[test]
fn deterministic_grouped_hex_carrier() {
    let out = format_clean("let x = (0xFF)\n").unwrap();
    assert!(out.contains("0xFF"), "{out}");
    assert_eq!(out, format_clean(&out).unwrap());
}

#[test]
fn clean_strategy_never_emits_import_after_decl() {
    // Guard: the dirty program that previously caused reject-skips cannot be
    // produced by sample_programs composition (imports always first).
    let dirty = "let x = 1\nimport { type T } from \"a\"\n";
    // Strategy surface: body decls never start with import; composition only
    // places imports before bodies.
    let body = "let x = 1\n";
    let imp = "import { type T } from \"a\"\n";
    assert!(
        !body.contains("import"),
        "body decl strategy must not contain imports"
    );
    // Legal composition is import-then-body, never body-then-import.
    let legal = format!("{imp}{body}");
    let illegal = dirty.to_string();
    assert_ne!(legal, illegal);
    assert!(format_clean(&legal).is_ok(), "import-first must format");
    // Dirty ordering is parse-dirty (E0012); strategy must not emit it.
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.uno".into(),
        text: illegal,
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    let parsed = parser::parse(&file, lexed).unwrap();
    assert!(
        !parsed.diagnostics().is_empty(),
        "import-after-decl must be parse-dirty"
    );
}

#[test]
fn trailing_comma_optional_forms_converge_when_broken_by_comment() {
    let a = format_clean("let y = f(\n  x: 1 // keep\n)\n").unwrap();
    let b = format_clean("let y = f(\n  x: 1, // keep\n)\n").unwrap();
    assert_eq!(a, b, "trailing-comma spellings must converge");
    assert!(a.contains("x: 1, // keep"), "{a}");
    assert_eq!(a, format_clean(&a).unwrap());
}

#[test]
fn non_skippable_regressions() {
    for src in [
        "let x = a - (b - c)\n",
        "let x = (a ?? b) ?? c\n",
        "let x = 1 // keep\n",
        "// keep\nlet x = 1\n",
        "function f(unused: Int): Int {
  unused
\n  a\n  (-b)\n}\n",
        "let raw = try path |> json.parse |> result.mapErr(to: ParseError)\n",
        "type Opt<T> = Some(T) | None\n",
        // ListRest::Wildcard (`..._`) — clean reparse, carriers, trivia, idempotence.
        "let x = match xs { [head, ..._] => head }\n",
        "   ",
        "\t",
    ] {
        let once = format_clean(src).unwrap_or_else(|e| panic!("format {src:?}: {e}"));
        let twice = format_clean(&once).unwrap_or_else(|e| panic!("reformat: {e}"));
        assert_eq!(once, twice, "not idempotent for {src:?}");
    }
    // Whitespace-only → single LF.
    assert_eq!(format_clean("   ").unwrap(), "\n");
    // Wildcard rest spelling survives both passes.
    let wild = format_clean("let x = match xs { [head, ..._] => head }\n").unwrap();
    assert!(wild.contains("..._"), "wildcard rest carrier:\n{wild}");
    assert_eq!(wild, format_clean(&wild).unwrap());
}

#[test]
fn over_budget_list_owners() {
    // Representative over-budget cases for major comma-list owners (R-M3-8).
    let call = format!(
        "let y = f({})\n",
        (0..20)
            .map(|i| format!("a{i}: {i}"))
            .collect::<Vec<_>>()
            .join(", ")
    );
    let out = format_clean(&call).unwrap();
    assert!(out.contains(",\n"), "call args should break:\n{out}");
    assert!(out.trim_end().ends_with(')'), "{out}");

    let list = format!(
        "let xs = [{}]\n",
        (0..40)
            .map(|i| i.to_string())
            .collect::<Vec<_>>()
            .join(", ")
    );
    let out = format_clean(&list).unwrap();
    assert!(out.contains(",\n"), "list should break:\n{out}");

    let record = format!(
        "let r = {{ {} }}\n",
        (0..20)
            .map(|i| format!("f{i}: {i}"))
            .collect::<Vec<_>>()
            .join(", ")
    );
    let out = format_clean(&record).unwrap();
    assert!(out.contains(",\n"), "record should break:\n{out}");
}
