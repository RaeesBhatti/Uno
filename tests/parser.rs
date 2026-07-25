//! Integration AST asserts for the M2 parser (T7).
//!
//! Uses only the public `ono::` API: `SourceFile`, `lexer::lex`, `parser::parse`,
//! `ast::*`. Fixtures under `tests/fixtures/` must lex and parse clean.

use ono::ast::{Arg, CtorKind, Decl, Expr, ExprKind, ImportKind, PatternKind, PipeOp, RecordItem};
use ono::diag::{FileId, SourceFile};
use ono::lexer;
use ono::parser;

fn parse_module(name: &str, text: &str) -> (SourceFile, ono::parser::ParseOutput) {
    let file = SourceFile::new(ono::diag::SourceFileInput {
        id: FileId(0),
        name: name.into(),
        text: text.to_string(),
    })
    .expect("fixture source must fit");
    let lexed = lexer::lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "{name}: lex diagnostics:\n{}",
        lexed
            .diagnostics()
            .iter()
            .map(|d| file.render(d))
            .collect::<String>()
    );
    let parsed = parser::parse(&file, lexed).expect("parse input must be clean and origin-matched");
    (file, parsed)
}

fn parse_clean(name: &str, text: &str) -> ono::ast::Module {
    let (file, parsed) = parse_module(name, text);
    assert!(
        parsed.diagnostics().is_empty(),
        "{name}: parse diagnostics:\n{}",
        parsed
            .diagnostics()
            .iter()
            .map(|d| file.render(d))
            .collect::<String>()
    );
    parsed.module().clone()
}

// ── fixtures ────────────────────────────────────────────────────────────

#[test]
fn fixtures_parse_clean() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
    let mut files: Vec<_> = std::fs::read_dir(&dir)
        .unwrap_or_else(|e| panic!("cannot read fixtures dir {}: {e}", dir.display()))
        .map(|e| e.expect("dir entry").path())
        .filter(|p| p.extension().is_some_and(|ext| ext == "ono"))
        .collect();
    files.sort();
    assert!(
        !files.is_empty(),
        "tests/fixtures/ has no .ono files — expected at least spec17.ono"
    );
    for path in &files {
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .expect("UTF-8 fixture names");
        let text = std::fs::read_to_string(path).expect("read fixture");
        let _ = parse_clean(name, &text);
    }
}

#[test]
fn normally_constructed_newline_keeps_doc_attachment_coherent() {
    let module = parse_clean("doc-newline.ono", "/// d\nlet x = 1\n");
    let Decl::Let(decl) = &module.decls[0] else {
        panic!("expected let declaration");
    };
    assert_eq!(decl.doc.len(), 1);
    assert_eq!(decl.doc[0].text, " d");
}

// ── spec17 AST spot-asserts ─────────────────────────────────────────────

#[test]
fn spec17_ast_spot_asserts() {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/spec17.ono");
    let text = std::fs::read_to_string(path).expect("spec17.ono");
    let module = parse_clean("spec17.ono", &text);

    // 6 plain + 1 named (`Keep`/`Drop` from ono:core).
    assert_eq!(module.imports.len(), 7, "expected 7 imports");
    let named = module
        .imports
        .iter()
        .filter(|imp| matches!(imp.kind, ImportKind::Named(_)))
        .count();
    assert_eq!(named, 1, "expected one named import");

    // `Row` shape decl (TypeAdt with a Shape ctor).
    let row = module
        .decls
        .iter()
        .find_map(|d| match d {
            Decl::TypeAdt(t) if t.name.name == "Row" => Some(t),
            _ => None,
        })
        .expect("Row type decl");
    assert_eq!(row.ctors.len(), 1);
    match &row.ctors[0].kind {
        CtorKind::Shape(fields) => {
            assert_eq!(fields.len(), 2);
            assert_eq!(fields[0].name.name, "name");
            assert_eq!(fields[1].name.name, "active");
        }
        other => panic!("Row should be a Shape ctor, got {other:?}"),
    }

    // Module-level `decodeUsers` let whose value contains a multi-line record literal.
    let decode_users = module
        .decls
        .iter()
        .find_map(|d| match d {
            Decl::Let(l) if l.name.name == "decodeUsers" => Some(l),
            _ => None,
        })
        .expect("decodeUsers let");
    assert!(
        expr_contains_record(&decode_users.value),
        "decodeUsers value must contain a record literal (fields: {{ name, active }})"
    );

    // Portable §17: sync activeNames + exported main (no async host fetch).
    let fns: Vec<_> = module
        .decls
        .iter()
        .filter_map(|d| match d {
            Decl::Function(f) => Some(f.name.name.as_str()),
            _ => None,
        })
        .collect();
    assert!(
        fns.contains(&"activeNames") && fns.contains(&"main"),
        "expected activeNames and main, got {fns:?}"
    );

    // Match containing list patterns and a template with holes somewhere in the module.
    let main = module
        .decls
        .iter()
        .find_map(|d| match d {
            Decl::Function(f) if f.name.name == "main" => Some(f),
            _ => None,
        })
        .expect("main");
    let match_expr = main
        .body
        .items
        .iter()
        .find_map(|item| match item {
            ono::ast::BlockItem::Expr(e) => match &e.kind {
                ExprKind::Match { .. } => Some(e),
                // R-MATCH-NO-RETURN: function result is `return match { … }`
                ExprKind::Return(inner) => match &inner.kind {
                    ExprKind::Match { .. } => Some(inner.as_ref()),
                    _ => None,
                },
                _ => None,
            },
            _ => None,
        })
        .expect("match in main body");
    match &match_expr.kind {
        ExprKind::Match { arms, .. } => {
            assert!(arms.len() >= 3, "expected ≥3 arms, got {}", arms.len());
            let list_arm_count = arms
                .iter()
                .filter(|a| matches!(a.pattern.kind, PatternKind::List(_)))
                .count();
            assert_eq!(
                list_arm_count, 2,
                "expected exactly 2 list-pattern arms, got {list_arm_count}"
            );
            let has_binding_pat = arms
                .iter()
                .any(|a| matches!(a.pattern.kind, PatternKind::Binding(_)));
            assert!(
                has_binding_pat,
                "match should include a binding-pattern arm"
            );
            let has_template = arms
                .iter()
                .any(|a| expr_contains_template_with_hole(&a.body));
            assert!(
                has_template,
                "at least one arm body should contain a template with holes"
            );
        }
        other => panic!("expected Match, got {other:?}"),
    }

    // Test block present.
    let test = module
        .decls
        .iter()
        .find_map(|d| match d {
            Decl::Test(t) => Some(t),
            _ => None,
        })
        .expect("test block");
    assert_eq!(test.name.value, "inactive users are excluded");
}

fn expr_contains_record(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Record(_) => true,
        ExprKind::Call { callee, args } => {
            expr_contains_record(callee)
                || args.iter().any(|a| match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        expr_contains_record(value)
                    }
                })
        }
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            expr_contains_record(base)
        }
        ExprKind::Pipe { subject, stage, .. } => {
            expr_contains_record(subject) || expr_contains_record(stage)
        }
        ExprKind::Propagate(inner)
        | ExprKind::Await(inner)
        | ExprKind::Return(inner)
        | ExprKind::Panic(inner)
        | ExprKind::Inspect(inner)
        | ExprKind::Discard(inner)
        | ExprKind::Unary { operand: inner, .. } => expr_contains_record(inner),
        ExprKind::Binary { lhs, rhs, .. } => expr_contains_record(lhs) || expr_contains_record(rhs),
        ExprKind::Lambda { body, .. } => expr_contains_record(body),
        ExprKind::List(items) => items.iter().any(expr_contains_record),
        ExprKind::Block(b) => b.items.iter().any(|it| match it {
            ono::ast::BlockItem::Expr(e) => expr_contains_record(e),
            ono::ast::BlockItem::Let(l) => expr_contains_record(&l.value),
        }),
        ExprKind::If(i) => {
            expr_contains_record(&i.cond)
                || i.then.items.iter().any(|it| match it {
                    ono::ast::BlockItem::Expr(e) => expr_contains_record(e),
                    ono::ast::BlockItem::Let(l) => expr_contains_record(&l.value),
                })
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => expr_contains_record(scrutinee) || arms.iter().any(|a| expr_contains_record(&a.body)),
        ExprKind::Template(t) => t.rest.iter().any(|(hole, _)| expr_contains_record(hole)),
        _ => false,
    }
}

fn expr_contains_template_with_hole(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Template(t) => !t.rest.is_empty(),
        ExprKind::Call { callee, args } => {
            expr_contains_template_with_hole(callee)
                || args.iter().any(|a| match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        expr_contains_template_with_hole(value)
                    }
                })
        }
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            expr_contains_template_with_hole(base)
        }
        ExprKind::Pipe { subject, stage, .. } => {
            expr_contains_template_with_hole(subject) || expr_contains_template_with_hole(stage)
        }
        ExprKind::Propagate(inner)
        | ExprKind::Await(inner)
        | ExprKind::Return(inner)
        | ExprKind::Panic(inner)
        | ExprKind::Inspect(inner)
        | ExprKind::Discard(inner)
        | ExprKind::Unary { operand: inner, .. } => expr_contains_template_with_hole(inner),
        ExprKind::Binary { lhs, rhs, .. } => {
            expr_contains_template_with_hole(lhs) || expr_contains_template_with_hole(rhs)
        }
        ExprKind::Lambda { body, .. } => expr_contains_template_with_hole(body),
        ExprKind::List(items) => items.iter().any(expr_contains_template_with_hole),
        ExprKind::Block(b) => b.items.iter().any(|it| match it {
            ono::ast::BlockItem::Expr(e) => expr_contains_template_with_hole(e),
            ono::ast::BlockItem::Let(l) => expr_contains_template_with_hole(&l.value),
        }),
        ExprKind::If(i) => {
            expr_contains_template_with_hole(&i.cond)
                || i.then.items.iter().any(|it| match it {
                    ono::ast::BlockItem::Expr(e) => expr_contains_template_with_hole(e),
                    ono::ast::BlockItem::Let(l) => expr_contains_template_with_hole(&l.value),
                })
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            expr_contains_template_with_hole(scrutinee)
                || arms
                    .iter()
                    .any(|a| expr_contains_template_with_hole(&a.body))
        }
        _ => false,
    }
}

// ── grouping asserts (not already inline in T4/T5) ──────────────────────

/// Value expression of the sole module-level `let`.
fn let_value(src: &str) -> Expr {
    let module = parse_clean("grouping.ono", src);
    match module.decls.as_slice() {
        [Decl::Let(l)] => l.value.clone(),
        other => panic!("expected one Let decl, got {other:?}"),
    }
}

#[test]
fn try_await_grouping() {
    // `try await task.map(of: t, transform: f)` ≡ Propagate(Await(Call(...)))
    let e = let_value("let r = try await task.map(of: t, transform: f)\n");
    match &e.kind {
        ExprKind::Propagate(inner) => match &inner.kind {
            ExprKind::Await(call) => match &call.kind {
                ExprKind::Call { callee, args } => {
                    match &callee.kind {
                        ExprKind::Field { base, name } => {
                            assert!(matches!(&base.kind, ExprKind::Var(s) if s == "task"));
                            assert_eq!(name.name, "map");
                        }
                        other => panic!("expected Field task.map, got {other:?}"),
                    }
                    assert_eq!(args.len(), 2);
                    match &args[0] {
                        Arg::Labeled { label, .. } => assert_eq!(label.name, "of"),
                        other => panic!("expected labeled of arg, got {other:?}"),
                    }
                }
                other => panic!("expected Call under Await, got {other:?}"),
            },
            other => panic!("expected Await under Propagate, got {other:?}"),
        },
        other => panic!("expected Propagate(Await(Call)), got {other:?}"),
    }
}

#[test]
fn try_wraps_whole_pipe_chain() {
    // `try x |> f(a) |> g(b) |> h(c)` ≡ Propagate(Pipe(Pipe(Pipe(...))))
    let e = let_value("let r = try x |> f(a) |> g(b) |> h(c)\n");
    match &e.kind {
        ExprKind::Propagate(inner) => {
            // Three Pipe nodes, left-assoc.
            match &inner.kind {
                ExprKind::Pipe {
                    op: PipeOp::Pipe,
                    subject,
                    stage,
                } => {
                    // outermost stage is h(c)
                    match &stage.kind {
                        ExprKind::Call { callee, .. } => {
                            assert!(matches!(&callee.kind, ExprKind::Var(s) if s == "h"));
                        }
                        other => panic!("expected Call h, got {other:?}"),
                    }
                    match &subject.kind {
                        ExprKind::Pipe {
                            op: PipeOp::Pipe,
                            subject: mid_sub,
                            stage: mid_stage,
                        } => {
                            match &mid_stage.kind {
                                ExprKind::Call { callee, .. } => {
                                    assert!(matches!(&callee.kind, ExprKind::Var(s) if s == "g"));
                                }
                                other => panic!("expected Call g, got {other:?}"),
                            }
                            match &mid_sub.kind {
                                ExprKind::Pipe {
                                    op: PipeOp::Pipe,
                                    subject: innermost,
                                    stage: first_stage,
                                } => {
                                    assert!(
                                        matches!(&innermost.kind, ExprKind::Var(s) if s == "x")
                                    );
                                    match &first_stage.kind {
                                        ExprKind::Call { callee, .. } => {
                                            assert!(
                                                matches!(&callee.kind, ExprKind::Var(s) if s == "f")
                                            );
                                        }
                                        other => panic!("expected Call f, got {other:?}"),
                                    }
                                }
                                other => panic!("expected innermost Pipe, got {other:?}"),
                            }
                        }
                        other => panic!("expected middle Pipe, got {other:?}"),
                    }
                }
                other => panic!("expected Pipe under Propagate, got {other:?}"),
            }
        }
        other => panic!("expected Propagate wrapping Pipe chain, got {other:?}"),
    }
}

#[test]
fn record_bodied_lambda_both_spellings() {
    // Parenthesized record: `(x) => ({ value: x })`
    let e = let_value("let f = (x) => ({ value: x })\n");
    match &e.kind {
        ExprKind::Lambda { params, body } => {
            assert_eq!(params.len(), 1);
            assert_eq!(params[0].name.name, "x");
            assert!(
                matches!(&body.kind, ExprKind::Record(_)),
                "parenthesized spelling body should be Record, got {:?}",
                body.kind
            );
            match &body.kind {
                ExprKind::Record(items) => {
                    assert_eq!(items.len(), 1);
                    match &items[0] {
                        RecordItem::Field { name, value } => {
                            assert_eq!(name.name, "value");
                            assert!(matches!(&value.kind, ExprKind::Var(s) if s == "x"));
                        }
                        other => panic!("expected Field, got {other:?}"),
                    }
                }
                _ => unreachable!(),
            }
        }
        other => panic!("expected Lambda, got {other:?}"),
    }

    // Unparenthesized §2.5 record-classified spelling: `(x) => { value: x }`
    let e = let_value("let g = (x) => { value: x }\n");
    match &e.kind {
        ExprKind::Lambda { params, body } => {
            assert_eq!(params.len(), 1);
            assert_eq!(params[0].name.name, "x");
            assert!(
                matches!(&body.kind, ExprKind::Record(_)),
                "§2.5 record-classified body should be Record, got {:?}",
                body.kind
            );
        }
        other => panic!("expected Lambda, got {other:?}"),
    }
}

#[test]
fn trailing_commas_accepted_in_each_list_form() {
    // One compact module exercising trailing commas in every list form.
    let src = r#"
import { type A, B } from "m"

type Box<T> = Box(value: T)

function f(x: Int, y: Int): List<Int> {
  let r = { a: 1, b: 2 }
  let xs = [1, 2, 3]
  let g = (a, b) => a
  match xs {
    [h, ...t] => return h,
    { a, b } => return a,
    Box(value: v) => return v,
    _ => return 0,
  }
}
"#;
    let module = parse_clean("trailing_commas.ono", src);
    assert_eq!(module.imports.len(), 1);
    match &module.imports[0].kind {
        ImportKind::Named(items) => assert_eq!(items.len(), 2),
        other => panic!("expected Named import, got {other:?}"),
    }
    assert!(
        module.decls.iter().any(|d| matches!(d, Decl::TypeAdt(_))),
        "type Box"
    );
    assert!(
        module.decls.iter().any(|d| matches!(d, Decl::Function(_))),
        "function f"
    );
}

// Note: `let x = f` NEWLINE `(y)` two-items assert is already covered inline
// in src/parser/expr.rs (`t5_block_two_items_let_then_group`) and
// src/parser/decl.rs — skipped here per T7.
