//! R-RELEVANT: every named value binding must be used ≥1 time (default).
//! Silent pattern wildcards (`_`, `..._`) are errors.
//! Intentional discard is only via the keyword expression `discard e`.

use std::collections::HashMap;

use crate::ast::{
    Arg, Block, BlockItem, BlockLet, CtorPattern, CtorPatternArg, Decl, DictLitEntry, ElseBranch,
    Expr, ExprKind, FunctionDecl, LetLhs, ListRest, MatchArm, Module, Pattern, PatternKind,
    RecordFieldPattern, RecordItem, RecordPattern,
};
use crate::diag::{Diagnostic, Span};

use super::error;

/// Append Relevant diagnostics for `module`.
pub fn check_module_relevant(module: &Module, diags: &mut Vec<Diagnostic>) {
    let mut stack = ScopeStack::new();

    // Module-level function / let names.
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => {
                // Function *names* are declarations (module surface / helpers).
                // R-RELEVANT targets params, locals, and pattern binds.
                stack.bind(f.name.name.clone(), f.name.span, true);
            }
            Decl::Let(l) => {
                stack.bind(l.name.name.clone(), l.name.span, l.export);
            }
            _ => {}
        }
    }

    for decl in &module.decls {
        match decl {
            Decl::Function(f) => {
                stack.push();
                for p in &f.params {
                    stack.bind(p.label.name.clone(), p.label.span, false);
                }
                check_block_in(&f.body, &mut stack, diags);
                stack.pop_flush(diags);
            }
            Decl::Let(l) => {
                use_expr(&l.value, &mut stack);
                check_expr_nested(&l.value, &mut stack, diags);
            }
            Decl::Test(t) => {
                stack.push();
                check_block_in(&t.body, &mut stack, diags);
                stack.pop_flush(diags);
            }
            _ => {}
        }
    }

    stack.pop_flush(diags); // module scope
}

fn check_block_in(block: &Block, stack: &mut ScopeStack, diags: &mut Vec<Diagnostic>) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => {
                use_expr(&l.value, stack);
                check_expr_nested(&l.value, stack, diags);
                bind_let_lhs(l, stack, diags);
            }
            BlockItem::Expr(e) => {
                use_expr(e, stack);
                check_expr_nested(e, stack, diags);
            }
        }
    }
}

fn bind_let_lhs(l: &BlockLet, stack: &mut ScopeStack, diags: &mut Vec<Diagnostic>) {
    match &l.lhs {
        LetLhs::Name(n) => stack.bind(n.name.clone(), n.span, false),
        LetLhs::Record(rp) => bind_record_pattern(rp, stack, diags),
        LetLhs::Ctor(cp) => bind_ctor_pattern(cp, stack, diags),
    }
}

fn use_expr(expr: &Expr, stack: &mut ScopeStack) {
    match &expr.kind {
        ExprKind::Var(name) => stack.mark_used(name),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => use_expr(base, stack),
        ExprKind::Index { base, index } => {
            use_expr(base, stack);
            use_expr(index, stack);
        }
        ExprKind::Call { callee, args } => {
            use_expr(callee, stack);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        use_expr(value, stack)
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. } | ExprKind::Pipe { subject: lhs, stage: rhs, .. } => {
            use_expr(lhs, stack);
            use_expr(rhs, stack);
        }
        ExprKind::Unary { operand, .. } => use_expr(operand, stack),
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            use_expr(cond, stack);
            use_expr(then_branch, stack);
            use_expr(else_branch, stack);
        }
        ExprKind::Block(b) => {
            for item in &b.items {
                match item {
                    BlockItem::Let(l) => use_expr(&l.value, stack),
                    BlockItem::Expr(e) => use_expr(e, stack),
                }
            }
        }
        ExprKind::If(i) => {
            use_expr(&i.cond, stack);
            use_block_shallow(&i.then, stack);
            use_else(i.else_.as_ref(), stack);
        }
        ExprKind::Match { scrutinee, arms, .. } => {
            use_expr(scrutinee, stack);
            for arm in arms {
                use_expr(&arm.body, stack);
            }
        }
        ExprKind::Lambda { body, .. } => use_expr(body, stack),
        ExprKind::List(elems) => {
            for e in elems {
                use_expr(e, stack);
            }
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } => use_expr(value, stack),
                    RecordItem::Spread(e) => use_expr(e, stack),
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for DictLitEntry { key, value } in entries {
                use_expr(key, stack);
                use_expr(value, stack);
            }
        }
        ExprKind::Propagate(inner)
        | ExprKind::Await(inner)
        | ExprKind::Return(inner)
        | ExprKind::Produce(inner)
        | ExprKind::Panic(inner)
        | ExprKind::Inspect(inner)
        | ExprKind::Discard(inner) => use_expr(inner, stack),
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                use_expr(hole, stack);
            }
        }
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Bool(_)
        | ExprKind::Str(_)
        | ExprKind::Void
        | ExprKind::CtorName(_) => {}
    }
}

fn use_block_shallow(block: &Block, stack: &mut ScopeStack) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => use_expr(&l.value, stack),
            BlockItem::Expr(e) => use_expr(e, stack),
        }
    }
}

fn use_else(else_: Option<&ElseBranch>, stack: &mut ScopeStack) {
    match else_ {
        None => {}
        Some(ElseBranch::Block(b)) => use_block_shallow(b, stack),
        Some(ElseBranch::If(i)) => {
            use_expr(&i.cond, stack);
            use_block_shallow(&i.then, stack);
            use_else(i.else_.as_ref(), stack);
        }
    }
}

fn check_expr_nested(expr: &Expr, stack: &mut ScopeStack, diags: &mut Vec<Diagnostic>) {
    match &expr.kind {
        ExprKind::Block(b) => {
            stack.push();
            check_block_in(b, stack, diags);
            stack.pop_flush(diags);
        }
        ExprKind::Lambda { params, body } => {
            stack.push();
            for p in params {
                stack.bind(p.name.name.clone(), p.name.span, false);
            }
            match &body.kind {
                ExprKind::Block(b) => check_block_in(b, stack, diags),
                _ => {
                    use_expr(body, stack);
                    check_expr_nested(body, stack, diags);
                }
            }
            stack.pop_flush(diags);
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            check_expr_nested(scrutinee, stack, diags);
            for arm in arms {
                check_match_arm(arm, stack, diags);
            }
        }
        ExprKind::If(i) => {
            check_expr_nested(&i.cond, stack, diags);
            stack.push();
            check_block_in(&i.then, stack, diags);
            stack.pop_flush(diags);
            check_else_nested(i.else_.as_ref(), stack, diags);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            check_expr_nested(cond, stack, diags);
            check_expr_nested(then_branch, stack, diags);
            check_expr_nested(else_branch, stack, diags);
        }
        ExprKind::Call { callee, args } => {
            check_expr_nested(callee, stack, diags);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        check_expr_nested(value, stack, diags)
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. } | ExprKind::Pipe { subject: lhs, stage: rhs, .. } => {
            check_expr_nested(lhs, stack, diags);
            check_expr_nested(rhs, stack, diags);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand)
        | ExprKind::Discard(operand)
        | ExprKind::Field { base: operand, .. }
        | ExprKind::OptField { base: operand, .. } => {
            check_expr_nested(operand, stack, diags)
        }
        ExprKind::Index { base, index } => {
            check_expr_nested(base, stack, diags);
            check_expr_nested(index, stack, diags);
        }
        ExprKind::List(es) => {
            for e in es {
                check_expr_nested(e, stack, diags);
            }
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } => check_expr_nested(value, stack, diags),
                    RecordItem::Spread(e) => check_expr_nested(e, stack, diags),
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for DictLitEntry { key, value } in entries {
                check_expr_nested(key, stack, diags);
                check_expr_nested(value, stack, diags);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                check_expr_nested(hole, stack, diags);
            }
        }
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Bool(_)
        | ExprKind::Str(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => {}
    }
}

fn check_else_nested(
    else_: Option<&ElseBranch>,
    stack: &mut ScopeStack,
    diags: &mut Vec<Diagnostic>,
) {
    match else_ {
        None => {}
        Some(ElseBranch::Block(b)) => {
            stack.push();
            check_block_in(b, stack, diags);
            stack.pop_flush(diags);
        }
        Some(ElseBranch::If(i)) => {
            check_expr_nested(&i.cond, stack, diags);
            stack.push();
            check_block_in(&i.then, stack, diags);
            stack.pop_flush(diags);
            check_else_nested(i.else_.as_ref(), stack, diags);
        }
    }
}

fn check_match_arm(arm: &MatchArm, stack: &mut ScopeStack, diags: &mut Vec<Diagnostic>) {
    stack.push();
    bind_pattern(&arm.pattern, stack, diags, true);
    if let Some(g) = &arm.guard {
        use_expr(g, stack);
        check_expr_nested(g, stack, diags);
    }
    match &arm.body.kind {
        ExprKind::Block(b) => check_block_in(b, stack, diags),
        _ => {
            use_expr(&arm.body, stack);
            check_expr_nested(&arm.body, stack, diags);
        }
    }
    stack.pop_flush(diags);
}

fn bind_pattern(
    pat: &Pattern,
    stack: &mut ScopeStack,
    diags: &mut Vec<Diagnostic>,
    allow_top_wildcard: bool,
) {
    match &pat.kind {
        PatternKind::Wildcard => {
            if !allow_top_wildcard {
                diags.push(error::e0415_discard_wildcard(pat.span));
            }
        }
        PatternKind::Binding(name) => stack.bind(name.clone(), pat.span, false),
        PatternKind::Literal(_) => {}
        PatternKind::Ctor(cp) => bind_ctor_pattern(cp, stack, diags),
        PatternKind::Record(rp) => bind_record_pattern(rp, stack, diags),
        PatternKind::List(lp) => {
            for e in &lp.elements {
                bind_pattern(e, stack, diags, false);
            }
            if let Some(rest) = &lp.rest {
                match rest {
                    ListRest::Binding(n) => stack.bind(n.name.clone(), n.span, false),
                    ListRest::Wildcard(span) => {
                        diags.push(error::e0415_discard_wildcard(*span));
                    }
                }
            }
        }
        PatternKind::As { inner, name } => {
            bind_pattern(inner, stack, diags, false);
            stack.bind(name.name.clone(), name.span, false);
        }
        PatternKind::Or(alts) => {
            if let Some(first) = alts.first() {
                bind_pattern(first, stack, diags, allow_top_wildcard);
            }
            for alt in alts.iter().skip(1) {
                reject_wildcards(alt, diags, allow_top_wildcard);
            }
        }
    }
}

fn bind_ctor_pattern(cp: &CtorPattern, stack: &mut ScopeStack, diags: &mut Vec<Diagnostic>) {
    for arg in &cp.args {
        match arg {
            CtorPatternArg::Named { pattern, .. } | CtorPatternArg::Bare(pattern) => {
                bind_pattern(pattern, stack, diags, false);
            }
        }
    }
}

fn bind_record_pattern(rp: &RecordPattern, stack: &mut ScopeStack, diags: &mut Vec<Diagnostic>) {
    for fp in &rp.fields {
        match fp {
            RecordFieldPattern::Pun(n) => stack.bind(n.name.clone(), n.span, false),
            RecordFieldPattern::Named { pattern, .. } => {
                bind_pattern(pattern, stack, diags, false);
            }
        }
    }
}

fn reject_wildcards(pat: &Pattern, diags: &mut Vec<Diagnostic>, allow_top_wildcard: bool) {
    match &pat.kind {
        PatternKind::Wildcard => {
            if !allow_top_wildcard {
                diags.push(error::e0415_discard_wildcard(pat.span));
            }
        }
        PatternKind::Ctor(cp) => {
            for arg in &cp.args {
                match arg {
                    CtorPatternArg::Named { pattern, .. } | CtorPatternArg::Bare(pattern) => {
                        reject_wildcards(pattern, diags, false);
                    }
                }
            }
        }
        PatternKind::Record(rp) => {
            for fp in &rp.fields {
                if let RecordFieldPattern::Named { pattern, .. } = fp {
                    reject_wildcards(pattern, diags, false);
                }
            }
        }
        PatternKind::List(lp) => {
            for e in &lp.elements {
                reject_wildcards(e, diags, false);
            }
            if let Some(ListRest::Wildcard(span)) = &lp.rest {
                diags.push(error::e0415_discard_wildcard(*span));
            }
        }
        PatternKind::As { inner, .. } => reject_wildcards(inner, diags, false),
        PatternKind::Or(alts) => {
            for a in alts {
                reject_wildcards(a, diags, allow_top_wildcard);
            }
        }
        PatternKind::Binding(_) | PatternKind::Literal(_) => {}
    }
}

struct ScopeStack {
    frames: Vec<HashMap<String, (Span, bool)>>,
}

impl ScopeStack {
    fn new() -> Self {
        Self {
            frames: vec![HashMap::new()],
        }
    }

    fn push(&mut self) {
        self.frames.push(HashMap::new());
    }

    fn bind(&mut self, name: String, span: Span, already_used: bool) {
        self.frames
            .last_mut()
            .unwrap()
            .insert(name, (span, already_used));
    }

    fn mark_used(&mut self, name: &str) {
        for frame in self.frames.iter_mut().rev() {
            if let Some((_, used)) = frame.get_mut(name) {
                *used = true;
                return;
            }
        }
    }

    fn pop_flush(&mut self, diags: &mut Vec<Diagnostic>) {
        let frame = self.frames.pop().expect("scope frame");
        let mut items: Vec<_> = frame.into_iter().collect();
        items.sort_by_key(|(_, (span, _))| span.start);
        for (name, (span, used)) in items {
            if !used {
                diags.push(error::e0414_unused_binding(span, &name));
            }
        }
    }
}
