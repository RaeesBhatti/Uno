//! Bidirectional type checking: synthesize and check (M4–M5).

use std::collections::{HashMap, HashSet};

use crate::ast::{
    self, Arg, BinaryOp, Block, BlockItem, CtorKind, CtorPatternArg, Decl, ElseBranch, Expr,
    ExprKind, FunctionDecl, ImportItem, ImportKind, LetLhs, ListRest, MatchArm, Module, Pattern,
    PatternKind, PatternLit, RecordFieldPattern, RecordItem, TypeExpr, TypeExprKind, UnaryOp,
};
use crate::diag::{Code, Diagnostic, FileId, Span};

use super::arith_overload::{self, ArithOpTarget, ArithOpTargets};
use super::call::{CallProtocol, CallProtocols};
use super::comparable;
use super::env::{
    AdtSubsetInfo, CtorBinding, CtorBindingKind, DefineValueResult, Env, ModuleBinding, TypeBinding,
    TypeBindingKind, ValueBinding,
};
use super::error;
use super::pattern_util::{
    arm_is_identity, collect_exports, collect_pattern_binding_spans, is_self_brand_equation,
    literal_key_field_name, match_case_count, type_display_key,
};
use super::exhaust::{self, ExhaustCtx, ExhaustResult};
use super::fixed_width::{self, ArithDomain, ArithDomains, FixedWidthLits};
use super::flow::{self, CondConst, PathFact, PathKey, PayloadUnwraps};
use super::index_access::{DictLitAsDict, EmptyDictLits, IndexTarget, IndexTargets};
use super::modules::{self, ModuleGraph};
use super::stdlib;
use super::to_bool::{self, ToBoolTarget, ToBoolTargets};
use super::to_string::{self, TemplateToString, TemplateToStrings};
use super::ty::{
    self, AbstractInfo, AbstractTable, AdtInfo, AdtTable, CtorInfo, CtorShape, ShapeField, Type,
    Unifier, storage_holds_anonymous_record,
};
use super::{TypeAtEntry, TypeInfo};

/// One `{ … }` expression-block produce frame (R-PRODUCE).
pub struct ProduceFrame {
    pub expected: Type,
    /// True once a `produce` is seen; return/panic-only blocks leave this false
    /// so the block type is `Never` rather than an unconstrained var.
    pub used: bool,
}

/// Parent ADT + allowed tags (declared subset or structural residual).
struct CtorSetView {
    parent_module: String,
    parent_name: String,
    ctors: Vec<String>,
    args: Vec<Type>,
}

/// Mutable checker state for one module.
pub struct Checker<'a> {
    pub home: String,
    pub env: Env,
    pub unifier: Unifier,
    pub abstracts: AbstractTable,
    pub adts: AdtTable,
    pub diagnostics: Vec<Diagnostic>,
    pub protocols: CallProtocols,
    /// Span → type entries for IDE hover (bindings + expressions).
    pub type_entries: Vec<TypeAtEntry>,
    /// Int literals coerced to fixed-width types (span start → ctor name).
    pub fixed_width_lits: FixedWidthLits,
    /// Numeric arithmetic Ok domains (span start → domain) for codegen bounds.
    pub arith_domains: ArithDomains,
    /// Operator spans → resolved overload targets (R-ARITH-OVERLOAD).
    pub arith_op_targets: ArithOpTargets,
    /// Untagged template holes → resolved `toString` targets (R-TEMPLATE-TOSTRING).
    pub template_to_strings: TemplateToStrings,
    /// Operand spans → resolved `toBool` targets (R-TOBOOL).
    pub to_bool_targets: ToBoolTargets,
    /// Index expression spans → Record/Dict get target (R-RECORD-INDEX).
    pub index_targets: IndexTargets,
    /// Empty `{}` spans typed as Dict (R-DICT-LITERAL).
    pub empty_dict_lits: EmptyDictLits,
    /// Expression-key braces typed as Dict (not default Record).
    pub dict_lit_as_dict: DictLitAsDict,
    pub builtins: &'a HashMap<String, ModuleBinding>,
    /// Expected error type for `?` propagation (from enclosing Result/AsyncResult).
    pub prop_err: Option<Type>,
    /// Expected return type for `return` (function payload; AsyncResult peeled for async).
    pub return_ty: Option<Type>,
    /// Stack of produce frames for **value regions** (R-PRODUCE / B1).
    /// Value regions: match-arm `{…}`, standalone value `{…}`, value-`if`/`else`
    /// arms. Statement-`if`/`else` braces do **not** push a frame (transparent —
    /// `produce` targets the enclosing value region). Empty ⇒ `produce` illegal
    /// (function/test bodies). `used` is set when a `produce` appears so
    /// return-only blocks stay `Never`.
    pub produce_stack: Vec<ProduceFrame>,
    /// Nesting depth inside `match` expressions (R-MATCH-NO-RETURN).
    /// `return` is illegal when this is > 0; arms use values / `produce`.
    match_depth: u32,
    /// True while checking an `async function` body (§8.2 `await` legality).
    pub in_async: bool,
    /// When > 0, unbound named types in type expressions are treated as
    /// opaque foreign types (§12.2 trusted extern surface) rather than E0300.
    pub extern_type_depth: usize,
    /// Path-sensitive facts about access paths (R-FLOW-REFINE).
    /// Each frame is a nested `if`/`else`/ternary/match-arm refinement scope.
    path_facts: Vec<HashMap<PathKey, PathFact>>,
    /// Expr spans that must codegen as `.value` (payload unwrap).
    pub payload_unwraps: PayloadUnwraps,
    /// String exprs checked against `VNode` (JSX children) → emit as `Text`.
    pub vnode_string_coercions: super::VnodeStringCoercions,
    /// Scope stack of known constants for paths (R-FLOW-DEAD / ConstValue).
    const_values: flow::ConstScopes,
}

impl<'a> Checker<'a> {
    pub fn new(home: String, builtins: &'a HashMap<String, ModuleBinding>) -> Self {
        let mut env = Env::new();
        // Install prelude into the root scope.
        {
            let mut types = HashMap::new();
            let mut ctors = HashMap::new();
            let mut values = HashMap::new();
            stdlib::install_prelude(&mut types, &mut ctors, &mut values);
            let scope = env.current_mut();
            for (k, v) in types {
                scope.define_type(k, v);
            }
            for (k, v) in ctors {
                scope.define_ctor(k, v);
            }
            for (k, v) in values {
                scope.define_value(k, v);
            }
        }
        Checker {
            home,
            env,
            unifier: Unifier::new(),
            abstracts: AbstractTable::new(),
            adts: AdtTable::new(),
            diagnostics: Vec::new(),
            protocols: CallProtocols::new(),
            type_entries: Vec::new(),
            fixed_width_lits: FixedWidthLits::new(),
            arith_domains: ArithDomains::new(),
            arith_op_targets: ArithOpTargets::new(),
            template_to_strings: TemplateToStrings::new(),
            to_bool_targets: ToBoolTargets::new(),
            index_targets: IndexTargets::new(),
            empty_dict_lits: EmptyDictLits::new(),
            dict_lit_as_dict: DictLitAsDict::new(),
            builtins,
            prop_err: None,
            return_ty: None,
            produce_stack: Vec::new(),
            match_depth: 0,
            in_async: false,
            extern_type_depth: 0,
            path_facts: Vec::new(),
            payload_unwraps: PayloadUnwraps::new(),
            vnode_string_coercions: super::VnodeStringCoercions::new(),
            // Root scope for module-level constants.
            const_values: vec![HashMap::new()],
        }
    }

    fn emit(&mut self, d: Diagnostic) {
        self.diagnostics.push(d);
    }

    fn push_scope(&mut self) {
        self.env.push();
        self.const_values.push(HashMap::new());
    }

    fn pop_scope(&mut self) {
        self.const_values.pop();
        self.env.pop();
    }

    fn with_path_facts<R>(
        &mut self,
        facts: HashMap<PathKey, PathFact>,
        f: impl FnOnce(&mut Self) -> R,
    ) -> R {
        let pushed = !facts.is_empty();
        if pushed {
            self.path_facts.push(facts);
        }
        let r = f(self);
        if pushed {
            self.path_facts.pop();
        }
        r
    }

    /// Binding type after path refinements (Payload facts override env).
    fn lookup_refined_ty(&self, name: &str) -> Option<Type> {
        let path = PathKey::var(name);
        if let Some(ty) = flow::refined_payload(&path, &self.path_facts) {
            return Some(ty);
        }
        self.env.lookup_value(name).map(|b| {
            if b.generics.is_empty() {
                b.ty.clone()
            } else {
                b.ty.clone()
            }
        })
    }

    /// Type of an expression path after payload refinement.
    fn lookup_path_ty(&self, path: &PathKey) -> Option<Type> {
        if let Some(ty) = flow::refined_payload(path, &self.path_facts) {
            return Some(ty);
        }
        match path {
            PathKey::Var(n) => self.lookup_refined_ty(n),
            PathKey::Field { base, name } => {
                let base_ty = self.lookup_path_ty(base)?;
                let base_ty = self.prune(&self.expand(&base_ty));
                match base_ty {
                    Type::Record(fs) => fs
                        .into_iter()
                        .find(|(f, _)| f == name)
                        .map(|(_, t)| t),
                    Type::Named { name: ty_name, module, args } => {
                        let key = (module, ty_name);
                        let adt = self.adts.get(&key)?;
                        let fields = adt.single_shape_fields()?;
                        let mut map = HashMap::new();
                        for (p, a) in adt.params.iter().zip(args.iter()) {
                            map.insert(p.clone(), a.clone());
                        }
                        fields.iter().find(|f| &f.name == name).map(|f| {
                            ty::substitute_params(&f.ty, &map)
                        })
                    }
                    _ => None,
                }
            }
            PathKey::Index { base, index } => {
                let base_ty = self.lookup_path_ty(base)?;
                let base_ty = self.prune(&self.expand(&base_ty));
                match (&base_ty, index) {
                    (
                        Type::Named { name, args, .. },
                        flow::PathIndex::Int(_),
                    ) if name == "List" && args.len() == 1 => Some(args[0].clone()),
                    // Dynamic list index: element type is still List's param.
                    (
                        Type::Named { name, args, .. },
                        flow::PathIndex::Dyn(_),
                    ) if name == "List" && args.len() == 1 => Some(args[0].clone()),
                    (
                        Type::Named { name, args, .. },
                        _,
                    ) if name == "Dict" && args.len() == 2 => Some(args[1].clone()),
                    (Type::Record(fs), flow::PathIndex::String(s)) => fs
                        .iter()
                        .find(|(f, _)| f == s)
                        .map(|(_, t)| t.clone()),
                    _ => None,
                }
            }
        }
    }

    /// Whether `ty` has a resolvable `toBool` (no diagnostics kept).
    fn type_has_to_bool(&mut self, ty: &Type) -> bool {
        let ty = self.prune(&self.expand(ty));
        if matches!(ty, Type::Bool) {
            return true;
        }
        let n = self.diagnostics.len();
        let dummy = Span {
            file: FileId(0),
            start: 0,
            end: 0,
        };
        let ok = self.resolve_to_bool(dummy, &ty).is_some();
        self.diagnostics.truncate(n);
        ok
    }

    /// Condition facts using current env + path refinements.
    fn cond_facts(&mut self, cond: &Expr) -> flow::CondFacts {
        let lookup = |name: &str| self.lookup_refined_ty(name);
        let mut facts =
            flow::facts_from_condition(cond, &lookup, &self.path_facts, &self.const_values);
        // Presence on path: Option, or 2-ctor ADT with toBool (nullary + payload).
        if let Some(path) = flow::expr_path(cond, &self.path_facts, &self.const_values) {
            if let Some(ty) = self.lookup_path_ty(&path) {
                let ty = self.prune(&self.expand(&ty));
                if let Some(payload) = flow::presence_payload(&ty, &self.adts) {
                    if self.type_has_to_bool(&ty) {
                        let pres = flow::facts_presence(path, payload);
                        for (k, v) in pres.on_true {
                            facts.on_true.entry(k).or_insert(v);
                        }
                    }
                }
            }
        }
        facts
    }

    /// R-FLOW-DEAD: emit E0805 when the condition is statically constant.
    fn reject_dead_condition(&mut self, cond: &Expr) {
        match flow::condition_constness(cond, &self.path_facts, &self.const_values) {
            CondConst::AlwaysTrue => self.emit(error::dead_condition(cond.span, true)),
            CondConst::AlwaysFalse => self.emit(error::dead_condition(cond.span, false)),
            CondConst::Unknown => {}
        }
    }

    /// Record `let name = <const tree>` for R-FLOW-DEAD.
    fn note_const_from_expr(&mut self, name: &str, value: &Expr) {
        self.note_const_from_expr_ty(name, value, None);
    }

    fn note_const_from_expr_ty(&mut self, name: &str, value: &Expr, ty: Option<&Type>) {
        if name == "_" {
            return;
        }
        let Some(mut cv) = flow::eval_const(value, &self.path_facts, &self.const_values) else {
            return;
        };
        if let Some(t) = ty {
            cv = flow::coerce_const_to_type(cv, &self.prune(&self.expand(t)));
        }
        if let Some(frame) = self.const_values.last_mut() {
            frame.insert(PathKey::var(name), cv);
        }
    }

    fn note_const_binds(&mut self, binds: HashMap<String, flow::ConstValue>) {
        if let Some(frame) = self.const_values.last_mut() {
            for (name, cv) in binds {
                if name != "_" {
                    frame.insert(PathKey::var(name), cv);
                }
            }
        }
    }

    /// If `expr` is a path with Payload refinement, record unwrap for codegen.
    fn maybe_payload_unwrap(&mut self, expr: &Expr) -> Option<Type> {
        let path = flow::expr_path(expr, &self.path_facts, &self.const_values)?;
        let ty = flow::refined_payload(&path, &self.path_facts)?;
        if expr.span.start < expr.span.end {
            self.payload_unwraps.insert((expr.span.start, expr.span.end));
        }
        Some(ty)
    }

    /// Type-directed resolution of binary operators on the overload protocol
    /// (R-ARITH-OVERLOAD / R-OP-OVERLOAD): arith, `String+String`, `==`/`!=`,
    /// and ordering.
    fn resolve_binary_arith(
        &mut self,
        span: Span,
        op: BinaryOp,
        lhs: &Expr,
        rhs: &Expr,
        lt: &Type,
        rt: &Type,
    ) -> Option<Type> {
        let method = arith_overload::binary_method(op)?;
        let invert = arith_overload::op_inverts(op);

        // Soft-default free vars: prefer Int for numeric/order; String if the
        // other side is already String (concat / string compare).
        let mut lt = lt.clone();
        let mut rt = rt.clone();
        if matches!(lt, Type::Var(_)) {
            if matches!(rt, Type::String) {
                self.expect(lhs.span, &Type::String, &lt);
                lt = Type::String;
            } else if !matches!(rt, Type::Bool) {
                self.expect(lhs.span, &Type::Int, &lt);
                lt = Type::Int;
            }
        }
        if matches!(rt, Type::Var(_)) {
            if matches!(lt, Type::String) {
                self.expect(rhs.span, &Type::String, &rt);
                rt = Type::String;
            } else if !matches!(lt, Type::Bool) {
                self.expect(rhs.span, &Type::Int, &rt);
                rt = Type::Int;
            }
        }

        let homes = arith_overload::binary_search_homes(&lt, &rt, &self.home);
        let mut matches: Vec<(ArithOpTarget, Type)> = Vec::new();

        for home in &homes {
            self.collect_arith_matches(
                method,
                &[lt.clone(), rt.clone()],
                home,
                invert,
                &mut matches,
            );
        }

        if matches.is_empty() {
            for io in arith_overload::intrinsic_op_overloads() {
                if io.method != method {
                    continue;
                }
                let Some(right_ty) = &io.right else {
                    continue;
                };
                if self.types_compatible(&io.left, &lt) && self.types_compatible(right_ty, &rt) {
                    let local = io.home == self.home;
                    matches.push((
                        ArithOpTarget {
                            module_path: io.home.into(),
                            method: method.into(),
                            overload_index: 0,
                            local,
                            invert,
                        },
                        io.ret.clone(),
                    ));
                }
            }
            matches.dedup_by(|a, b| {
                a.0.module_path == b.0.module_path
                    && a.0.method == b.0.method
                    && a.0.invert == b.0.invert
                    && type_display_key(&a.1) == type_display_key(&b.1)
            });
        }

        // Structural `==` / `!=` for comparable composite types (records/ADTs)
        // when no home `eq` overload exists. Incomparable → E0810; mismatch → E0402.
        if matches.is_empty() && matches!(op, BinaryOp::Eq | BinaryOp::Ne) {
            if self
                .unifier
                .unify(&lt, &rt, &self.home, &self.abstracts)
                .is_ok()
            {
                let unified = self.prune(&lt);
                match comparable::check_comparable(
                    &unified,
                    &self.unifier,
                    &self.home,
                    &self.abstracts,
                    &self.adts,
                ) {
                    Ok(()) => {
                        self.arith_op_targets.insert(
                            (span.start, span.end),
                            ArithOpTarget {
                                module_path: String::new(),
                                method: "eq".into(),
                                overload_index: 0,
                                local: false,
                                invert,
                            },
                        );
                        return Some(Type::Bool);
                    }
                    Err(bad) => {
                        self.emit(error::incomparable(span, &bad.ty, &bad.path));
                        return Some(Type::Bool);
                    }
                }
            } else {
                self.emit(error::cannot_unify(span, &lt, &rt));
                return Some(Type::Bool);
            }
        }

        match matches.len() {
            0 => None,
            1 => {
                let (target, ret) = matches.pop().unwrap();
                if let Type::Named { name, args, .. } = self.prune(&ret) {
                    if name == "Result" && args.len() == 2 {
                        if let Some(domain) = ArithDomain::from_type(&args[0]) {
                            self.arith_domains.insert(span.start, domain);
                        }
                    }
                }
                self.arith_op_targets.insert((span.start, span.end), target);
                Some(ret)
            }
            _ => {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "ambiguous `{method}` for `{}` and `{}`: multiple matching overloads",
                        type_display_key(&lt),
                        type_display_key(&rt)
                    ),
                    hint: Some(
                        "define only one overload for this pair on Home(left) or Home(right)"
                            .into(),
                    ),
                });
                Some(self.unifier.fresh_var())
            }
        }
    }

    fn collect_arith_matches(
        &mut self,
        method: &str,
        arg_tys: &[Type],
        home: &str,
        invert: bool,
        matches: &mut Vec<(ArithOpTarget, Type)>,
    ) {
        let local = home == self.home;
        if local {
            if let Some(vs) = self.env.lookup_values(method) {
                let vs = vs.to_vec();
                for b in vs {
                    if let Some(ret) = arith_overload::binding_matches_args(
                        &b,
                        arg_tys,
                        &mut self.unifier,
                        &self.home,
                        &self.abstracts,
                    ) {
                        matches.push((
                            ArithOpTarget {
                                module_path: home.into(),
                                method: method.into(),
                                overload_index: b.overload_index,
                                local: true,
                                invert,
                            },
                            ret,
                        ));
                    }
                }
            }
        }
        let overloads: Option<Vec<ValueBinding>> = self
            .env
            .module_by_path(home)
            .and_then(|m| m.export_overloads(method).map(|s| s.to_vec()))
            .or_else(|| {
                self.builtins
                    .get(home)
                    .and_then(|m| m.export_overloads(method).map(|s| s.to_vec()))
            });
        if let Some(vs) = overloads {
            for b in vs {
                if let Some(ret) = arith_overload::binding_matches_args(
                    &b,
                    arg_tys,
                    &mut self.unifier,
                    &self.home,
                    &self.abstracts,
                ) {
                    if matches.iter().any(|(t, _)| {
                        t.module_path == home
                            && t.method == method
                            && t.overload_index == b.overload_index
                    }) {
                        continue;
                    }
                    matches.push((
                        ArithOpTarget {
                            module_path: home.into(),
                            method: method.into(),
                            overload_index: b.overload_index,
                            local: false,
                            invert,
                        },
                        ret,
                    ));
                }
            }
        }
    }

    /// Record Ok domain for codegen and build `Result<ok, ArithError>`.
    fn arith_result_at(&mut self, span: Span, ok: Type) -> Type {
        if let Some(domain) = ArithDomain::from_type(&ok) {
            self.arith_domains.insert(span.start, domain);
        }
        Type::arith_result(ok)
    }

    /// Record a type for a source span (expression or binding).
    fn record_type_at(&mut self, span: Span, ty: &Type, name: Option<String>) {
        self.record_type_at_full(span, ty, name, None);
    }

    /// Record a function type with declaration-order parameter labels for hover.
    fn record_function_type_at(
        &mut self,
        span: Span,
        ty: &Type,
        name: Option<String>,
        labels: Option<Vec<String>>,
    ) {
        self.record_type_at_full(span, ty, name, labels);
    }

    fn record_type_at_full(
        &mut self,
        span: Span,
        ty: &Type,
        name: Option<String>,
        param_labels: Option<Vec<String>>,
    ) {
        if span.start >= span.end {
            return;
        }
        self.type_entries.push(TypeAtEntry {
            start: span.start,
            end: span.end,
            ty: self.unifier.prune(ty),
            name,
            param_labels,
        });
    }

    /// Record a named binding's type at its name span.
    fn record_binding(&mut self, span: Span, name: &str, ty: &Type) {
        self.record_type_at(span, ty, Some(name.to_string()));
    }

    fn define_value_at(&mut self, name: String, span: Span, binding: ValueBinding) -> DefineValueResult {
        // `_` is not a real binding (R-RELEVANT / R-NO-REBIND exempt).
        if name == "_" {
            return DefineValueResult::Inserted;
        }
        let r = self.env.define_value(name.clone(), binding);
        if r == DefineValueResult::DuplicateBinding {
            self.emit(error::e0417_duplicate_binding(span, &name));
        }
        r
    }

    /// Snapshot type entries with current substitutions applied (end of check).
    /// Free unification vars are polished to `T`/`U`/… for IDE display.
    fn finalize_type_info(&self) -> TypeInfo {
        let entries = self
            .type_entries
            .iter()
            .map(|e| TypeAtEntry {
                start: e.start,
                end: e.end,
                ty: ty::polish_free_vars(&self.unifier.prune(&e.ty)),
                name: e.name.clone(),
                param_labels: e.param_labels.clone(),
            })
            .collect();
        TypeInfo::from_entries(entries)
    }

    fn prune(&self, ty: &Type) -> Type {
        self.unifier.prune(ty)
    }

    fn expand(&self, ty: &Type) -> Type {
        self.unifier
            .expand_abstract(ty, &self.home, &self.abstracts)
    }

    /// R-NO-PROP: a function **result type** is a pure proposition when it is
    /// `Bool`, or an abstract type whose equation expands to `Bool`.
    ///
    /// Domain ADTs (including two-nullary sums like `Close|KeepAlive`) are
    /// allowed as results. Wrappers are not peeled: only the top-level result
    /// type is checked (`Result<Bool, E>` is OK).
    fn is_pure_proposition(&self, ty: &Type) -> bool {
        self.is_pure_proposition_rec(ty, &mut std::collections::HashSet::new())
    }

    fn is_pure_proposition_rec(
        &self,
        ty: &Type,
        visiting: &mut std::collections::HashSet<(String, String)>,
    ) -> bool {
        let ty = self.prune(ty);
        match ty {
            Type::Bool => true,
            Type::Named {
                ref name,
                ref module,
                ref args,
            } => {
                let key = (module.clone(), name.clone());
                if !visiting.insert(key.clone()) {
                    // Self-equation abstract (`type T = T`): not Bool.
                    return false;
                }
                if let Some(info) = self.abstracts.get(&key) {
                    let mut map = std::collections::HashMap::new();
                    for (param, arg) in info.params.iter().zip(args.iter()) {
                        map.insert(param.clone(), arg.clone());
                    }
                    let underlying = ty::substitute_params(&info.underlying, &map);
                    let r = self.is_pure_proposition_rec(&underlying, visiting);
                    visiting.remove(&key);
                    return r;
                }
                if let Some(tb) = self.env.lookup_type(name) {
                    if tb.kind == TypeBindingKind::Abstract {
                        if module.is_empty()
                            || module == &tb.home_module
                            || tb.home_module.is_empty()
                        {
                            if let Some(und) = &tb.underlying {
                                let r = self.is_pure_proposition_rec(und, visiting);
                                visiting.remove(&key);
                                return r;
                            }
                        }
                    }
                }
                if let Some(mod_bind) = self.env.module_by_path(module) {
                    if let Some(tb) = mod_bind.type_exports.get(name) {
                        if tb.kind == TypeBindingKind::Abstract {
                            if let Some(und) = &tb.underlying {
                                let r = self.is_pure_proposition_rec(und, visiting);
                                visiting.remove(&key);
                                return r;
                            }
                        }
                    }
                }
                if let Some(mod_bind) = self.builtins.get(module) {
                    if let Some(tb) = mod_bind.type_exports.get(name) {
                        if tb.kind == TypeBindingKind::Abstract {
                            if let Some(und) = &tb.underlying {
                                let r = self.is_pure_proposition_rec(und, visiting);
                                visiting.remove(&key);
                                return r;
                            }
                        }
                    }
                }
                visiting.remove(&key);
                let _ = args;
                false
            }
            _ => false,
        }
    }

    /// Language scalars (R-RESULT-ERR): not valid as `Result`/`AsyncResult` error types.
    fn is_language_scalar(&self, ty: &Type) -> bool {
        let ty = self.expand(&self.prune(ty));
        matches!(
            ty,
            Type::Bool
                | Type::Int
                | Type::UInt
                | Type::Float
                | Type::String
                | Type::U8
                | Type::U16
                | Type::U32
                | Type::I32
                | Type::Void
        )
    }

    /// R-RESULT-ERR: reject scalar `E` in `Result<T, E>` / `AsyncResult<T, E>`.
    fn reject_scalar_result_error(&mut self, span: Span, wrapper: &str, err: &Type) {
        let err = self.prune(err);
        // Generics / unsolved vars are not yet concrete scalars.
        if matches!(err, Type::Param(_) | Type::Var(_) | Type::Never) {
            return;
        }
        if self.is_language_scalar(&err) {
            let display = format!("{}", self.prune(&err));
            self.emit(error::scalar_result_error(span, wrapper, &display));
        }
    }

    /// E0410 pure-Bool results; exempt `toBool`/`eq`/order/`has` (R-TOBOOL / R-OP-OVERLOAD).
    fn reject_proposition_return(&mut self, span: Span, ret: &Type) {
        self.reject_proposition_return_named(span, ret, None);
    }

    fn reject_proposition_return_named(&mut self, span: Span, ret: &Type, fn_name: Option<&str>) {
        if matches!(fn_name, Some("toBool" | "eq" | "lt" | "le" | "gt" | "ge" | "has")) {
            if matches!(self.prune(ret), Type::Bool) {
                return;
            }
        }
        if self.is_pure_proposition(ret) {
            self.emit(error::pure_proposition_return(span));
        }
    }
    fn unify(&mut self, span: Span, left: &Type, right: &Type) {
        if self
            .unifier
            .unify(left, right, &self.home, &self.abstracts)
            .is_err()
        {
            let l = self.prune(left);
            let r = self.prune(right);
            self.emit(error::cannot_unify(span, &l, &r));
        }
    }

    fn expect(&mut self, span: Span, expected: &Type, found: &Type) {
        let e = self.prune(expected);
        let f = self.prune(found);
        // R-ADT-SUBSET: subset ≤ parent (same family, tags ⊆).
        if self.is_adt_subset_of(&f, &e) {
            return;
        }
        if self
            .unifier
            .unify(&e, &f, &self.home, &self.abstracts)
            .is_err()
        {
            let e = self.prune(&e);
            let f = self.prune(&f);
            self.emit(error::type_mismatch(span, &e, &f));
        }
    }

    /// Whether `found` is an ADT subset of `expected` (or equal subset family).
    ///
    /// Handles declared subsets ([`TypeBindingKind::AdtSubset`]) and structural
    /// [`Type::CtorSet`] residuals (R-MATCH-RESIDUAL).
    fn is_adt_subset_of(&self, found: &Type, expected: &Type) -> bool {
        let Some(f) = self.ctor_set_view(found) else {
            return false;
        };
        // found ≤ parent ADT (same family; type args compared loosely — caller
        // unifies when needed).
        if let Type::Named {
            name: en_name,
            module: en_mod,
            args: en_args,
        } = expected
        {
            if f.parent_module == *en_mod
                && f.parent_name == *en_name
                && (f.args.is_empty() && en_args.is_empty()
                    || f.args.len() == en_args.len())
            {
                return true;
            }
        }
        // found ≤ expected subset / ctor-set if same parent and tags ⊆
        if let Some(e) = self.ctor_set_view(expected) {
            return f.parent_module == e.parent_module
                && f.parent_name == e.parent_name
                && f.ctors.iter().all(|c| e.ctors.contains(c))
                && f.args.len() == e.args.len();
        }
        false
    }

    /// View a named ADT subset or structural [`Type::CtorSet`] as parent + tags.
    fn ctor_set_view(&self, ty: &Type) -> Option<CtorSetView> {
        match self.prune(ty) {
            Type::CtorSet {
                parent_module,
                parent_name,
                ctors,
                args,
            } => Some(CtorSetView {
                parent_module,
                parent_name,
                ctors,
                args,
            }),
            Type::Named {
                name,
                module,
                args,
            } => {
                let info = self.subset_info(&module, &name)?;
                Some(CtorSetView {
                    parent_module: info.parent_module,
                    parent_name: info.parent_name,
                    ctors: info.ctors,
                    args,
                })
            }
            _ => None,
        }
    }

    fn subset_info(&self, module: &str, name: &str) -> Option<AdtSubsetInfo> {
        let tb = self.env.lookup_type(name)?;
        if tb.kind != TypeBindingKind::AdtSubset {
            return None;
        }
        // `Type::Named.module` is the subset decl's home; imports keep that key.
        if tb.home_module != module {
            return None;
        }
        tb.subset.clone()
    }

    /// If `expected` is an ADT subset and `expr` constructs an allowed parent ctor, accept.
    fn check_subset_ctor_intro(&mut self, expr: &Expr, expected: &Type) -> bool {
        let expected = self.prune(expected);
        let Type::Named {
            name: exp_name,
            module: exp_mod,
            args: exp_args,
        } = &expected
        else {
            return false;
        };
        if !exp_args.is_empty() {
            return false;
        }
        let Some(info) = self.subset_info(exp_mod, exp_name) else {
            // Try lookup by name only (imported subset: module key is subset home).
            let Some(tb) = self.env.lookup_type(exp_name) else {
                return false;
            };
            if tb.kind != TypeBindingKind::AdtSubset {
                return false;
            }
            let Some(info) = tb.subset.clone() else {
                return false;
            };
            return self.check_subset_ctor_intro_with(expr, &expected, &info);
        };
        self.check_subset_ctor_intro_with(expr, &expected, &info)
    }

    fn check_subset_ctor_intro_with(
        &mut self,
        expr: &Expr,
        expected: &Type,
        info: &AdtSubsetInfo,
    ) -> bool {
        let ctor_name = match &expr.kind {
            ExprKind::CtorName(n) => n.clone(),
            ExprKind::Call { callee, .. } => match &callee.kind {
                ExprKind::CtorName(n) => n.clone(),
                _ => return false,
            },
            _ => return false,
        };
        if !info.ctors.iter().any(|c| c == &ctor_name) {
            return false;
        }
        // Typecheck as parent ADT value (ctor result type).
        let parent_ty = Type::Named {
            name: info.parent_name.clone(),
            module: info.parent_module.clone(),
            args: vec![],
        };
        // Avoid recursion through check_subset_ctor_intro: synth then unify with parent.
        let found = match &expr.kind {
            ExprKind::CtorName(n) => self.synth_ctor_name(expr.span, n),
            ExprKind::Call { callee, args } => self.synth_call(expr.span, callee, args),
            _ => return false,
        };
        let found = self.prune(&found);
        // Accept if found is parent or already subset.
        if self
            .unifier
            .unify(&parent_ty, &found, &self.home, &self.abstracts)
            .is_ok()
        {
            return true;
        }
        if self.is_adt_subset_of(&found, expected) {
            return true;
        }
        false
    }

    // ── type expressions ──────────────────────────────────────────────

    /// Resolve a type expression. `rest_context` enables E0632 for rest positions.
    pub fn resolve_type(&mut self, te: &TypeExpr, rest_context: RestContext) -> Type {
        match &te.kind {
            TypeExprKind::Void => Type::Void,
            TypeExprKind::Named { name, args } => {
                let resolved_args: Vec<Type> = args
                    .iter()
                    .map(|a| {
                        // Args of storage builtins are rest (R2) when the outer is storage.
                        self.resolve_type(a, RestContext::Flow)
                    })
                    .collect();
                let binding = self.env.lookup_type(&name.name).cloned();
                let ty = if let Some(b) = binding {
                    match b.kind {
                        TypeBindingKind::Param => Type::Param(name.name.clone()),
                        TypeBindingKind::Builtin => {
                            let expected_arity = b.generics.len();
                            if resolved_args.len() != expected_arity {
                                self.emit(Diagnostic {
                                    code: Code::E0401,
                                    span: te.span,
                                    message: format!(
                                        "type `{}` expects {} type argument(s), found {}",
                                        name.name,
                                        expected_arity,
                                        resolved_args.len()
                                    ),
                                    hint: None,
                                });
                            }
                            // Primitives are Type::Int/…; generic builtins stay Named.
                            match name.name.as_str() {
                                "Bool" => Type::Bool,
                                "Int" => Type::Int,
                                "UInt" => Type::UInt,
                                "Float" => Type::Float,
                                "U8" => Type::U8,
                                "U16" => Type::U16,
                                "U32" => Type::U32,
                                "I32" => Type::I32,
                                "String" => Type::String,
                                "Never" => Type::Never,
                                "Option" => {
                                    let inner = resolved_args
                                        .first()
                                        .cloned()
                                        .unwrap_or_else(|| self.unifier.fresh_var());
                                    Type::option(inner)
                                }
                                "Result" => {
                                    let ok = resolved_args
                                        .first()
                                        .cloned()
                                        .unwrap_or_else(|| self.unifier.fresh_var());
                                    let err = resolved_args
                                        .get(1)
                                        .cloned()
                                        .unwrap_or_else(|| self.unifier.fresh_var());
                                    self.reject_scalar_result_error(te.span, "Result", &err);
                                    Type::result(ok, err)
                                }
                                "List" => {
                                    let inner = resolved_args
                                        .first()
                                        .cloned()
                                        .unwrap_or_else(|| self.unifier.fresh_var());
                                    Type::list(inner)
                                }
                                "AsyncResult" => {
                                    let ok = resolved_args
                                        .first()
                                        .cloned()
                                        .unwrap_or_else(|| self.unifier.fresh_var());
                                    let err = resolved_args
                                        .get(1)
                                        .cloned()
                                        .unwrap_or_else(|| self.unifier.fresh_var());
                                    self.reject_scalar_result_error(te.span, "AsyncResult", &err);
                                    Type::async_result(ok, err)
                                }
                                // Decoder lives in `ono:decode` (import), not the prelude.
                                other => Type::Named {
                                    name: other.into(),
                                    module: b.home_module.clone(),
                                    args: resolved_args.clone(),
                                },
                            }
                        }
                        TypeBindingKind::Adt
                        | TypeBindingKind::AdtSubset
                        | TypeBindingKind::Abstract => {
                            let module = b.home_module.clone();
                            let expected_arity = b.generics.len();
                            if resolved_args.len() != expected_arity {
                                self.emit(Diagnostic {
                                    code: Code::E0401,
                                    span: te.span,
                                    message: format!(
                                        "type `{}` expects {} type argument(s), found {}",
                                        name.name,
                                        expected_arity,
                                        resolved_args.len()
                                    ),
                                    hint: None,
                                });
                            }
                            // R-ALIGN-7 / E0811: std `Dict`/`Set` key restrictions.
                            if name.name == "Dict" {
                                if let Some(k) = resolved_args.first() {
                                    self.check_dict_set_key(
                                        args.first().map(|t| t.span).unwrap_or(te.span),
                                        k,
                                    );
                                }
                            } else if name.name == "Set" {
                                if let Some(k) = resolved_args.first() {
                                    self.check_dict_set_key(
                                        args.first().map(|t| t.span).unwrap_or(te.span),
                                        k,
                                    );
                                }
                            }
                            Type::Named {
                                name: name.name.clone(),
                                module,
                                args: resolved_args.clone(),
                            }
                        }
                    }
                } else if self.extern_type_depth > 0 {
                    // §12.2: extern signatures may claim any Ono type; free
                    // names are opaque foreign types (trusted by the author).
                    Type::Named {
                        name: name.name.clone(),
                        module: format!("extern:{}", self.home),
                        args: resolved_args.clone(),
                    }
                } else {
                    self.emit(error::unbound(name.span, "type", &name.name));
                    Type::Named {
                        name: name.name.clone(),
                        module: self.home.clone(),
                        args: resolved_args.clone(),
                    }
                };
                // E0632 R2: storage builtins holding records.
                if matches!(name.name.as_str(), "List" | "Dict" | "Set") {
                    for (i, a) in resolved_args.iter().enumerate() {
                        if ty::contains_anonymous_record(a, &self.unifier) {
                            let span = args.get(i).map(|t| t.span).unwrap_or(te.span);
                            self.emit(error::e0632_record_rest(span));
                        }
                    }
                }
                // Also walk nested storage.
                if storage_holds_anonymous_record(&ty, &self.unifier) {
                    // Already emitted for direct args; nested under non-storage is fine
                    // unless we're in a rest context that bans records entirely.
                }
                if rest_context == RestContext::Rest
                    && ty::contains_anonymous_record(&ty, &self.unifier)
                {
                    // The named type itself isn't a record; only records are banned.
                }
                ty
            }
            TypeExprKind::Record(_fields) => {
                // R-RECORD-VALUE-ONLY: `{ … }` is never a type expression.
                // Values may still be record literals; inference uses Type::Record.
                let _ = rest_context;
                self.emit(error::e0632_record_as_type(te.span));
                Type::Never
            }
            TypeExprKind::Function { params, ret } => {
                let ps: Vec<Type> = params
                    .iter()
                    .map(|p| self.resolve_type(p, RestContext::Flow))
                    .collect();
                let r = self.resolve_type(ret, RestContext::Flow);
                Type::Function {
                    params: ps,
                    ret: Box::new(r),
                }
            }
        }
    }

    // ── declarations ──────────────────────────────────────────────────

    pub fn check_module(&mut self, module: &Module) {
        // 1. Imports
        self.bind_imports(module);

        // 2. Type declarations in source order so subsets see prior ADTs and
        // later ADTs can use subset types in payloads (R-ADT-SUBSET).
        // Parent ADTs must appear before subsets; subsets before uses in other ADTs.
        for decl in &module.decls {
            match decl {
                Decl::TypeAdt(adt) => self.declare_adt(adt),
                Decl::TypeAbstract(abs) => self.declare_abstract(abs),
                Decl::TypeSubset(s) => self.declare_subset(s),
                _ => {}
            }
        }

        // 3. Function / extern signatures (bodies later).
        for decl in &module.decls {
            match decl {
                Decl::Function(f) => self.declare_function_sig(f),
                Decl::Extern(e) => self.declare_extern(e),
                _ => {}
            }
        }

        // 4. Module-level lets (sequential) + function bodies + tests.
        for decl in &module.decls {
            match decl {
                Decl::Let(l) => self.check_module_let(l),
                Decl::Function(f) => {
                    self.check_function_body(f);
                    if f.export && f.name.name == "main" {
                        self.check_main_shape(f);
                    }
                }
                Decl::Test(t) => self.check_test(t),
                Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
            }
        }

        // 5. R3 seal: anonymous records may rest privately, not on the public surface.
        self.seal_module_exports(module);
    }

    /// Reject exported functions/lets whose types contain anonymous records.
    fn seal_module_exports(&mut self, module: &Module) {
        for decl in &module.decls {
            match decl {
                Decl::Function(f) if f.export => {
                    if let Some(vs) = self.env.lookup_values(&f.name.name) {
                        for v in vs {
                            if ty::contains_anonymous_record(&v.ty, &self.unifier) {
                                self.emit(error::e0632_record_public_api(f.name.span));
                                break;
                            }
                        }
                    }
                }
                Decl::Let(l) if l.export => {
                    if let Some(b) = self.env.lookup_value(&l.name.name) {
                        if ty::contains_anonymous_record(&b.ty, &self.unifier) {
                            self.emit(error::e0632_record_public_api(l.name.span));
                        }
                    }
                }
                _ => {}
            }
        }
    }

    fn check_dict_set_key(&mut self, span: Span, key: &Type) {
        if !comparable::is_legal_dict_set_key(key, &self.unifier, &self.home, &self.abstracts) {
            let k = self.prune(key);
            self.emit(error::illegal_dict_set_key(span, &k));
        }
    }

    fn check_main_shape(&mut self, f: &FunctionDecl) {
        // §8.5 / R-NO-DONE: exported main is () => T | () => Result<T, E> | () => AsyncResult<T, E>
        // for any success payload T (no ambient unit / Done).
        if !f.params.is_empty() {
            let params: Vec<Type> = f.params.iter().map(|_| self.unifier.fresh_var()).collect();
            let ret = self.unifier.fresh_var();
            let found = Type::Function {
                params,
                ret: Box::new(ret),
            };
            self.emit(error::bad_main_shape(f.name.span, &found));
            return;
        }
        let Some(binding) = self.env.lookup_value("main").cloned() else {
            return;
        };
        let ret = match &binding.ty {
            Type::Function { params, ret } if params.is_empty() => self.prune(ret),
            other => {
                self.emit(error::bad_main_shape(f.name.span, other));
                return;
            }
        };
        let ok = match &ret {
            Type::Named { name, args, .. } if name == "Result" && args.len() == 2 => !f.is_async,
            Type::Named { name, args, .. } if name == "AsyncResult" && args.len() == 2 => f.is_async,
            _ => !f.is_async,
        };
        if !ok {
            self.emit(error::bad_main_shape(f.name.span, &ret));
        }
    }

    fn bind_imports(&mut self, module: &Module) {
        for imp in &module.imports {
            let path = &imp.path.value;
            // `ono:list` → internal key `std/ono/list` for the signature table.
            let resolved = modules::resolve_import_path(&self.home, path);
            let binding = self
                .builtins
                .get(&resolved)
                .or_else(|| self.builtins.get(path))
                .cloned();
            match &imp.kind {
                ImportKind::Plain | ImportKind::Alias(_) => {
                    let name = match modules::import_binding_name(imp) {
                        Some(n) => n,
                        None => continue,
                    };
                    if let Some(b) = binding {
                        self.env.define_module(name, b);
                    } else if let Some(existing) = self.env.lookup_module(
                        // already installed?
                        modules::import_binding_name(imp).as_deref().unwrap_or(""),
                    ) {
                        let _ = existing;
                    } else {
                        // Check if a module was pre-installed under this name.
                        let pre = self.env.lookup_module(&name).is_some();
                        if !pre {
                            self.emit(error::module_not_found(imp.span, path));
                        }
                    }
                }
                ImportKind::Named(items) => {
                    // Stdlib: `binding` from builtins. User modules: pre-installed
                    // by `check_graph` under the plain alias (last path segment)
                    // and/or the import path string (named-only imports).
                    let mod_bind = if let Some(b) = binding {
                        b
                    } else {
                        let rest = path.split_once(':').map(|(_, r)| r).unwrap_or(path);
                        let alias = rest
                            .rsplit('/')
                            .next()
                            .unwrap_or(rest)
                            .trim_start_matches("./")
                            .trim_end_matches(".ono");
                        if let Some(b) = self.env.lookup_module(alias) {
                            b.clone()
                        } else if let Some(b) = self.env.lookup_module(path) {
                            b.clone()
                        } else {
                            self.emit(error::module_not_found(imp.span, path));
                            continue;
                        }
                    };
                    for item in items {
                        match item {
                            ImportItem::Type(n) => {
                                if let Some(tb) = mod_bind.type_exports.get(&n.name) {
                                    self.env.define_type(n.name.clone(), tb.clone());
                                } else {
                                    self.emit(error::unbound(n.span, "type", &n.name));
                                }
                            }
                            ImportItem::Ctor(n) => {
                                if let Some(cb) = mod_bind.ctor_exports.get(&n.name) {
                                    self.env.define_ctor(n.name.clone(), cb.clone());
                                    // Constructors are also values.
                                    self.define_value_at(
                                        n.name.clone(),
                                        n.span,
                                        ValueBinding {
                                            ty: match &cb.kind {
                                                CtorBindingKind::Nullary => cb.result.clone(),
                                                CtorBindingKind::Payload(p) => Type::Function {
                                                    params: vec![p.clone()],
                                                    ret: Box::new(cb.result.clone()),
                                                },
                                                CtorBindingKind::Shape(fs) => {
                                                    if let Some(proto) = &cb.protocol {
                                                        proto.positional_function_type()
                                                    } else {
                                                        Type::Function {
                                                            params: fs
                                                                .iter()
                                                                .map(|f| f.ty.clone())
                                                                .collect(),
                                                            ret: Box::new(cb.result.clone()),
                                                        }
                                                    }
                                                }
                                            },
                                            protocol: cb.protocol.clone(),
                                            generics: cb.generics.clone(),
                                            overload_index: 0,
                                        },
                                    );
                                } else if let Some(tb) = mod_bind.type_exports.get(&n.name) {
                                    // Allow importing type names without `type` keyword
                                    // only when exported as type — but named import without
                                    // `type` is ctor form per AST; if only type exists, bind type.
                                    let _ = tb;
                                    self.emit(error::unbound(n.span, "constructor", &n.name));
                                } else {
                                    self.emit(error::unbound(n.span, "constructor", &n.name));
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Install a fully-checked user module's exports under a local alias.
    pub fn install_user_module(&mut self, alias: String, binding: ModuleBinding) {
        self.env.define_module(alias, binding);
    }

    fn declare_adt(&mut self, adt: &ast::TypeAdtDecl) {
        // E0631: single ctor with unnamed payload.
        if adt.ctors.len() == 1 {
            if let CtorKind::Payload(_) = &adt.ctors[0].kind {
                self.emit(error::e0631_single_ctor_payload(
                    adt.ctors[0].span,
                    &adt.name.name,
                ));
            }
        }

        let params: Vec<String> = adt.generics.iter().map(|g| g.name.clone()).collect();

        // Forward-declare so recursive ADTs can name themselves in payloads
        // (`type VNode = El(… List<VNode> …)`).
        self.env.define_type(
            adt.name.name.clone(),
            TypeBinding {
                kind: TypeBindingKind::Adt,
                generics: params.clone(),
                home_module: self.home.clone(),
                underlying: None,
                subset: None,
            },
        );

        // Enter generic params.
        self.push_scope();
        for g in &adt.generics {
            self.env.define_type(
                g.name.clone(),
                TypeBinding {
                    kind: TypeBindingKind::Param,
                    generics: vec![],
                    home_module: self.home.clone(),
                    underlying: None,
                subset: None,
                },
            );
        }

        let mut ctor_infos = Vec::new();
        for ctor in &adt.ctors {
            let shape = match &ctor.kind {
                CtorKind::Nullary => CtorShape::Nullary,
                CtorKind::Payload(te) => {
                    // Record types banned everywhere (R-RECORD-VALUE-ONLY); resolve emits E0632.
                    CtorShape::Payload(self.resolve_type(te, RestContext::TypeDeclRest))
                }
                CtorKind::Shape(fields) => {
                    let mut fs = Vec::new();
                    for f in fields {
                        let t = self.resolve_type(&f.ty, RestContext::TypeDeclRest);
                        fs.push(ShapeField {
                            name: f.name.name.clone(),
                            ty: t,
                            private: f.private,
                        });
                    }
                    CtorShape::Shape(fs)
                }
            };
            ctor_infos.push(CtorInfo {
                name: ctor.name.name.clone(),
                kind: shape,
            });
        }
        self.pop_scope();

        let result_ty = Type::Named {
            name: adt.name.name.clone(),
            module: self.home.clone(),
            args: params.iter().map(|p| Type::Param(p.clone())).collect(),
        };

        self.adts.insert(
            (self.home.clone(), adt.name.name.clone()),
            AdtInfo {
                params: params.clone(),
                ctors: ctor_infos.clone(),
            },
        );

        // Refresh binding (same identity; ctors now fully resolved in adts table).
        self.env.define_type(
            adt.name.name.clone(),
            TypeBinding {
                kind: TypeBindingKind::Adt,
                generics: params.clone(),
                home_module: self.home.clone(),
                underlying: None,
                subset: None,
            },
        );

        for (ctor_ast, info) in adt.ctors.iter().zip(ctor_infos.iter()) {
            let (kind, protocol, value_ty) = match &info.kind {
                CtorShape::Nullary => (CtorBindingKind::Nullary, None, result_ty.clone()),
                CtorShape::Payload(p) => (
                    CtorBindingKind::Payload(p.clone()),
                    None,
                    Type::Function {
                        params: vec![p.clone()],
                        ret: Box::new(result_ty.clone()),
                    },
                ),
                CtorShape::Shape(fs) => {
                    let labels: Vec<String> = fs.iter().map(|f| f.name.clone()).collect();
                    let pts: Vec<Type> = fs.iter().map(|f| f.ty.clone()).collect();
                    let proto = CallProtocol::new(labels, pts.clone(), result_ty.clone(), true);
                    let vty = proto.positional_function_type();
                    (CtorBindingKind::Shape(fs.clone()), Some(proto), vty)
                }
            };
            self.env.define_ctor(
                ctor_ast.name.name.clone(),
                CtorBinding {
                    type_name: adt.name.name.clone(),
                    home_module: self.home.clone(),
                    generics: params.clone(),
                    kind,
                    result: result_ty.clone(),
                    protocol: protocol.clone(),
                },
            );
            // Force: ambient prelude may already install these (e.g. ArithError).
            self.env.force_define_value(
                ctor_ast.name.name.clone(),
                ValueBinding {
                    ty: value_ty,
                    protocol,
                    generics: params.clone(),
                    overload_index: 0,
                },
            );
        }
    }

    /// Unify match scrutinee with a constructor's result type.
    /// R-ADT-SUBSET / R-MATCH-RESIDUAL: subset or ctor-set scrutinee matches
    /// parent ctors when the tag is allowed.
    fn unify_pattern_scrutinee_with_ctor(
        &mut self,
        span: Span,
        scrut_ty: &Type,
        ctor_result: &Type,
        ctor_name: &str,
    ) {
        let scrut = self.prune(scrut_ty);
        let result = self.prune(ctor_result);
        // Scrutinee is subset / residual of parent ADT that owns this ctor.
        if self.is_adt_subset_of(&scrut, &result) {
            if let Some(view) = self.ctor_set_view(&scrut) {
                if view.ctors.iter().any(|c| c == ctor_name) {
                    // Unify parent type arguments (Option/Result/generic ADTs).
                    if let Type::Named { args: pargs, .. } = &result {
                        for (a, b) in view.args.iter().zip(pargs.iter()) {
                            self.unify(span, a, b);
                        }
                    }
                    return;
                }
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "constructor `{ctor_name}` is not in residual type `{scrut}`"
                    ),
                    hint: Some(format!(
                        "remaining constructors: {}",
                        view.ctors.join(", ")
                    )),
                });
                return;
            }
        }
        self.unify(span, &scrut, &result);
    }

    /// Type for a match arm's pattern after prior unguarded arms (R-MATCH-RESIDUAL).
    ///
    /// Patterns bind against residual constructors when the scrutinee is a finite
    /// ADT / ctor-set. Catch-all bindings may further unwrap Option/Result to the
    /// payload when only that ctor remains. Infinite domains keep the original type.
    fn match_arm_pattern_ty(
        &mut self,
        scrut_ty: &Type,
        prior: &[&Pattern],
        pat: &Pattern,
    ) -> Type {
        let scrut_ty = self.prune(&self.expand(scrut_ty));
        let residual = {
            let ctx = ExhaustCtx {
                home: &self.home,
                unifier: &self.unifier,
                abstracts: &self.abstracts,
                adts: &self.adts,
            };
            exhaust::residual_adt_ctors(&scrut_ty, prior, &ctx)
        };
        let Some(res) = residual else {
            return scrut_ty;
        };
        if res.remaining.is_empty() {
            return Type::Never;
        }
        // Unchanged coverage — keep the original type (named ADT / subset / Option).
        let same_set = res.remaining.len() == res.all.len()
            && res.remaining.iter().all(|c| res.all.iter().any(|a| a == c));
        if same_set {
            return scrut_ty;
        }

        // Residual is always of the **parent ADT** for declared subsets, so
        // `{ Head } of HttpMethod` not `{ Head } of CacheableHttp`.
        let (parent_module, parent_name, parent_args) =
            if let Type::Named { name, module, args } = &scrut_ty {
                if let Some(info) = self.subset_info(module, name) {
                    (info.parent_module, info.parent_name, args.clone())
                } else {
                    (res.parent_module.clone(), res.parent_name.clone(), res.args.clone())
                }
            } else if let Type::CtorSet {
                parent_module,
                parent_name,
                args,
                ..
            } = &scrut_ty
            {
                (
                    parent_module.clone(),
                    parent_name.clone(),
                    args.clone(),
                )
            } else {
                (res.parent_module.clone(), res.parent_name.clone(), res.args.clone())
            };

        let residual_ty = Type::ctor_set(
            parent_module.clone(),
            parent_name.clone(),
            res.remaining.clone(),
            parent_args.clone(),
        );

        // Catch-all only: Option/Result sole remaining payload ctor → payload type.
        if exhaust::is_catch_all(pat) && res.remaining.len() == 1 {
            let tag = res.remaining[0].as_str();
            if parent_name == "Option" && tag == "Some" {
                if let Some(p) = parent_args.first() {
                    return p.clone();
                }
            }
            if parent_name == "Result" {
                if tag == "Ok" {
                    if let Some(p) = parent_args.first() {
                        return p.clone();
                    }
                }
                if tag == "Err" {
                    if let Some(p) = parent_args.get(1) {
                        return p.clone();
                    }
                }
            }
        }
        residual_ty
    }

    /// `type S = { C… } of Parent` (R-ADT-SUBSET). Parent may be imported.
    fn declare_subset(&mut self, sub: &ast::TypeSubsetDecl) {
        // Resolve parent type (must be an ADT, possibly from another module).
        let parent_ty = self.resolve_type(&sub.parent, RestContext::TypeDeclRest);
        let parent_ty = self.prune(&self.expand(&parent_ty));
        let Type::Named {
            name: parent_name,
            module: parent_module,
            args: parent_args,
        } = parent_ty.clone()
        else {
            self.emit(Diagnostic {
                code: Code::E0401,
                span: sub.parent.span,
                message: format!(
                    "ADT subset parent must be an ADT type, found `{parent_ty}`"
                ),
                hint: Some(
                    "write `type Name = { Ctor, … } of SomeAdt` where `SomeAdt` is a multi-constructor type"
                        .into(),
                ),
            });
            return;
        };
        if !parent_args.is_empty() {
            self.emit(Diagnostic {
                code: Code::E0401,
                span: sub.parent.span,
                message: "ADT subset of a generic parent is not supported yet (R-ADT-SUBSET)".into(),
                hint: Some("use a monomorphic ADT as the parent".into()),
            });
            return;
        }

        let Some(parent_adt) = self.adts.get(&(parent_module.clone(), parent_name.clone())).cloned()
        else {
            // Parent might be abstract or unresolved.
            let kind = self
                .env
                .lookup_type(&parent_name)
                .map(|b| b.kind)
                .unwrap_or(TypeBindingKind::Abstract);
            let msg = if kind == TypeBindingKind::Abstract {
                format!("`{parent_name}` is abstract; only ADTs can be subset parents")
            } else {
                format!("unknown ADT `{parent_name}` for subset parent")
            };
            self.emit(Diagnostic {
                code: Code::E0401,
                span: sub.parent.span,
                message: msg,
                hint: None,
            });
            return;
        };

        let parent_ctor_names: Vec<&str> =
            parent_adt.ctors.iter().map(|c| c.name.as_str()).collect();
        let mut filtered = Vec::new();
        let mut seen = std::collections::HashSet::new();
        for c in &sub.ctors {
            if !seen.insert(c.name.clone()) {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span: c.span,
                    message: format!("duplicate constructor `{}` in ADT subset", c.name),
                    hint: None,
                });
                continue;
            }
            match parent_adt.ctors.iter().find(|pc| pc.name == c.name) {
                Some(info) => filtered.push(info.clone()),
                None => {
                    self.emit(Diagnostic {
                        code: Code::E0401,
                        span: c.span,
                        message: format!(
                            "`{}` is not a constructor of `{parent_name}`",
                            c.name
                        ),
                        hint: Some(format!(
                            "parent constructors: {}",
                            parent_ctor_names.join(", ")
                        )),
                    });
                }
            }
        }
        if filtered.is_empty() {
            return;
        }

        let subset_ctors: Vec<String> = filtered.iter().map(|c| c.name.clone()).collect();

        // Exhaust / match treat the subset as its own ADT with filtered ctors.
        self.adts.insert(
            (self.home.clone(), sub.name.name.clone()),
            AdtInfo {
                params: vec![],
                ctors: filtered,
            },
        );

        self.env.define_type(
            sub.name.name.clone(),
            TypeBinding {
                kind: TypeBindingKind::AdtSubset,
                generics: vec![],
                home_module: self.home.clone(),
                underlying: None,
                subset: Some(AdtSubsetInfo {
                    parent_module: parent_module.clone(),
                    parent_name: parent_name.clone(),
                    ctors: subset_ctors,
                }),
            },
        );
    }

    fn declare_abstract(&mut self, abs: &ast::TypeAbstractDecl) {
        let params: Vec<String> = abs.generics.iter().map(|g| g.name.clone()).collect();
        // Forward-declare so the RHS can name this type for self-brands
        // (`export type JsonValue = JsonValue`, `type Decoder<T> = Decoder<T>`).
        self.env.define_type(
            abs.name.name.clone(),
            TypeBinding {
                kind: TypeBindingKind::Abstract,
                generics: params.clone(),
                home_module: self.home.clone(),
                underlying: None,
                subset: None,
            },
        );

        self.push_scope();
        for g in &abs.generics {
            self.env.define_type(
                g.name.clone(),
                TypeBinding {
                    kind: TypeBindingKind::Param,
                    generics: vec![],
                    home_module: self.home.clone(),
                    underlying: None,
                subset: None,
                },
            );
        }
        // Self-brands resolve to Named(this) via the forward binding above;
        // expand_abstract / is_pure_proposition treat that cycle as opaque.
        let underlying = self.resolve_type(&abs.underlying, RestContext::Flow);
        self.pop_scope();

        // R-NO-TYPE-EQ: only self-brands are allowed as abstract equations.
        // Holders use ADTs (`UserId(val: Int)`); variants use `| A | B(...)`.
        if !is_self_brand_equation(&abs.name.name, &params, &underlying) {
            self.emit(error::e0633_type_equation(abs.span, &abs.name.name));
            // Still bind as an opaque self-brand so later refs don't cascade E0300.
            let opaque = Type::Named {
                module: self.home.clone(),
                name: abs.name.name.clone(),
                args: params.iter().map(|p| Type::Param(p.clone())).collect(),
            };
            self.abstracts.insert(
                (self.home.clone(), abs.name.name.clone()),
                AbstractInfo {
                    home_module: self.home.clone(),
                    params: params.clone(),
                    underlying: opaque.clone(),
                },
            );
            self.env.define_type(
                abs.name.name.clone(),
                TypeBinding {
                    kind: TypeBindingKind::Abstract,
                    generics: params,
                    home_module: self.home.clone(),
                    underlying: Some(opaque),
            subset: None,
                },
            );
            return;
        }

        self.abstracts.insert(
            (self.home.clone(), abs.name.name.clone()),
            AbstractInfo {
                home_module: self.home.clone(),
                params: params.clone(),
                underlying: underlying.clone(),
            },
        );
        self.env.define_type(
            abs.name.name.clone(),
            TypeBinding {
                kind: TypeBindingKind::Abstract,
                generics: params,
                home_module: self.home.clone(),
                underlying: Some(underlying),
            subset: None,
            },
        );
    }

    fn declare_function_sig(&mut self, f: &FunctionDecl) {
        self.push_scope();
        for g in &f.generics {
            self.env.define_type(
                g.name.clone(),
                TypeBinding {
                    kind: TypeBindingKind::Param,
                    generics: vec![],
                    home_module: self.home.clone(),
                    underlying: None,
                subset: None,
                },
            );
        }
        let mut labels = Vec::new();
        let mut param_types = Vec::new();
        let mut seen = HashSet::new();
        for p in &f.params {
            if !seen.insert(p.label.name.clone()) {
                self.emit(error::duplicate_label(p.label.span, &p.label.name));
            }
            labels.push(p.label.name.clone());
            param_types.push(self.resolve_type(&p.ty, RestContext::Flow));
        }
        let ret = if let Some(rt) = &f.return_type {
            self.resolve_type(rt, RestContext::Flow)
        } else {
            self.unifier.fresh_var()
        };
        // §8.1: async functions return AsyncResult<T, E>.
        let ret = if f.is_async {
            match self.prune(&ret) {
                Type::Named { name, .. } if name == "AsyncResult" => ret,
                other => {
                    if f.return_type.is_none() {
                        Type::async_result(other, self.unifier.fresh_var())
                    } else {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span: f
                                .return_type
                                .as_ref()
                                .map(|t| t.span)
                                .unwrap_or(f.name.span),
                            message: format!(
                                "async function must return `AsyncResult<_, _>`, found `{other}`"
                            ),
                            hint: Some(
                                "write `async function f(…): AsyncResult<T, E>` and produce `Result<T, E>` in the body (§8.1)"
                                    .into(),
                            ),
                        });
                        Type::async_result(other, self.unifier.fresh_var())
                    }
                }
            }
        } else {
            ret
        };
        // R-NO-PROP: declared function result must not be pure Bool / Bool-equation abstract.
        // Wrappers (Result/AsyncResult/Option) are fine even if a payload is Bool.
        {
            let span = f
                .return_type
                .as_ref()
                .map(|t| t.span)
                .unwrap_or(f.name.span);
            self.reject_proposition_return_named(span, &ret, Some(&f.name.name));
        }
        // R-NO-NULLARY-FN: no parameters ⇒ use `let` (except entry-point `main`).
        // Type-parameter-only functions (`empty<K, V>()`) are allowed — they are
        // constructors for polymorphic values, not ambient “do a thing” tokens.
        if f.params.is_empty() && f.generics.is_empty() && f.name.name != "main" {
            self.emit(error::nullary_function(f.name.span, &f.name.name));
        }
        self.pop_scope();

        let generics: Vec<String> = f.generics.iter().map(|g| g.name.clone()).collect();
        let protocol = CallProtocol::new(labels, param_types.clone(), ret.clone(), true);
        let ty = protocol.positional_function_type();
        self.record_binding(f.name.span, &f.name.name, &ty);
        let def = self.define_value_at(
            f.name.name.clone(),
            f.name.span,
            ValueBinding {
                ty,
                protocol: Some(protocol),
                generics,
                overload_index: 0,
            },
        );
        if def == DefineValueResult::DuplicateSignature {
            self.emit(Diagnostic {
                code: Code::E0300,
                span: f.name.span,
                message: format!(
                    "duplicate overload for `{}`: another declaration has the same parameter types",
                    f.name.name
                ),
                hint: Some(
                    "overloads are distinguished by type identity of parameters, not by name"
                        .into(),
                ),
            });
        }
    }

    fn declare_extern(&mut self, ext: &ast::ExternDecl) {
        self.extern_type_depth += 1;
        for f in &ext.fns {
            self.push_scope();
            for g in &f.generics {
                self.env.define_type(
                    g.name.clone(),
                    TypeBinding {
                        kind: TypeBindingKind::Param,
                        generics: vec![],
                        home_module: self.home.clone(),
                        underlying: None,
                subset: None,
                    },
                );
            }
            let mut labels = Vec::new();
            let mut param_types = Vec::new();
            for p in &f.params {
                labels.push(p.label.name.clone());
                param_types.push(self.resolve_type(&p.ty, RestContext::Flow));
            }
            let ret = self.resolve_type(&f.return_type, RestContext::Flow);
            let (name, name_span) = match &f.rename {
                Some(r) => (r.name.clone(), r.span),
                None => (f.foreign_name.name.clone(), f.foreign_name.span),
            };
            // R-NO-PROP: protocol methods may return Bool (foreign or local name).
            let protocol_name = f.foreign_name.name.as_str();
            let is_bool_protocol = |n: &str| {
                matches!(n, "toBool" | "eq" | "lt" | "le" | "gt" | "ge" | "has")
                    || n.ends_with("Eq")
                    || n.ends_with("Lt")
                    || n.ends_with("Le")
                    || n.ends_with("Gt")
                    || n.ends_with("Ge")
            };
            let exempt = is_bool_protocol(protocol_name) || is_bool_protocol(name.as_str());
            if !exempt {
                self.reject_proposition_return_named(f.return_type.span, &ret, Some(&name));
            }
            self.pop_scope();
            let protocol = CallProtocol::new(labels, param_types, ret.clone(), true);
            let ty = protocol.positional_function_type();
            let generics: Vec<String> = f.generics.iter().map(|g| g.name.clone()).collect();
            self.record_binding(name_span, &name, &ty);
            // Nullary externs are allowed (host kernels / decoder constants).
            self.define_value_at(
                name.clone(),
                name_span,
                ValueBinding {
                    ty,
                    protocol: Some(protocol),
                    generics,
                    overload_index: 0,
                },
            );
        }
        self.extern_type_depth -= 1;
    }

    fn check_module_let(&mut self, l: &ast::LetDecl) {
        if self.env.would_shadow_module(&l.name.name) {
            self.emit(Diagnostic {
                code: Code::E0300,
                span: l.name.span,
                message: format!(
                    "cannot bind `{}`: name is bound to an imported module",
                    l.name.name
                ),
                hint: None,
            });
        }
        // R3: private module-level records may rest. R2 still bans storage of
        // anonymous records. Export seal (below / seal_module_exports) keeps
        // records off the public API.
        let ty = if let Some(ann) = &l.annotation {
            let expected = self.resolve_type(ann, RestContext::Flow);
            if storage_holds_anonymous_record(&expected, &self.unifier) {
                self.emit(error::e0632_record_rest(ann.span));
            }
            self.check_expr(&l.value, &expected);
            expected
        } else {
            let found = self.synth_expr(&l.value);
            if storage_holds_anonymous_record(&found, &self.unifier) {
                self.emit(error::e0632_record_rest(l.value.span));
            }
            found
        };
        if l.export && ty::contains_anonymous_record(&ty, &self.unifier) {
            self.emit(error::e0632_record_public_api(l.name.span));
        }
        self.record_binding(l.name.span, &l.name.name, &ty);
        self.note_const_from_expr_ty(&l.name.name, &l.value, Some(&ty));
        self.define_value_at(
            l.name.name.clone(),
            l.name.span,
            ValueBinding {
                ty,
                protocol: None,
                generics: vec![],
                overload_index: 0,
            },
        );
    }

    fn check_function_body(&mut self, f: &FunctionDecl) {
        // Overload set for this name (must not use first overload for every body).
        let overloads = self
            .env
            .lookup_values(&f.name.name)
            .map(|vs| vs.to_vec())
            .unwrap_or_default();
        if overloads.is_empty() {
            return;
        }
        self.push_scope();
        for g in &f.generics {
            self.env.define_type(
                g.name.clone(),
                TypeBinding {
                    kind: TypeBindingKind::Param,
                    generics: vec![],
                    home_module: self.home.clone(),
                    underlying: None,
                subset: None,
                },
            );
        }
        // Resolve param types with generics in scope, then select matching overload.
        let decl_params: Vec<Type> = f
            .params
            .iter()
            .map(|p| self.resolve_type(&p.ty, RestContext::Flow))
            .collect();
        let binding = overloads
            .iter()
            .find(|b| {
                let Type::Function { params, .. } = &b.ty else {
                    return false;
                };
                params.len() == decl_params.len()
                    && params
                        .iter()
                        .zip(decl_params.iter())
                        .all(|(a, b)| super::env::type_shape_eq(a, b))
            })
            .cloned()
            .or_else(|| overloads.first().cloned());
        let Some(binding) = binding else {
            self.pop_scope();
            return;
        };
        if let Some(proto) = &binding.protocol {
            for (param, ty) in f.params.iter().zip(proto.param_types.iter()) {
                self.record_binding(param.label.span, &param.label.name, ty);
                self.define_value_at(
                    param.label.name.clone(),
                    param.label.span,
                    ValueBinding {
                        ty: ty.clone(),
                        protocol: None,
                        generics: vec![],
                        overload_index: 0,
                    },
                );
            }
            // `return e` expects the body payload type (Result for async, declared otherwise).
            let body_payload = if f.is_async {
                match self.prune(&proto.return_type) {
                    Type::Named { name, args, .. } if name == "AsyncResult" && args.len() == 2 => {
                        Type::result(args[0].clone(), args[1].clone())
                    }
                    other => other,
                }
            } else {
                proto.return_type.clone()
            };
            self.return_ty = Some(body_payload.clone());
            // Set prop_err from Result/AsyncResult return (§7.2).
            self.prop_err = match self.prune(&proto.return_type) {
                Type::Named { name, args, .. } if name == "Result" && args.len() == 2 => {
                    Some(args[1].clone())
                }
                Type::Named { name, args, .. } if name == "AsyncResult" && args.len() == 2 => {
                    Some(args[1].clone())
                }
                _ => None,
            };
            self.in_async = f.is_async;
            let body_ty = self.synth_block(&f.body);
            // §4.6 / §5: every path must `return` (or `panic`). Do **not** treat
            // last-item type `Never` as coverage — incomplete `if (c) { return }`
            // is typed Never (no rvalue) but the false path falls through.
            // Use always-exits analysis (same as R-FMT-EARLY-RETURN).
            let body_ty = self.prune(&body_ty);
            if !crate::ast::block_always_exits(&f.body) {
                if !matches!(body_ty, Type::Never) {
                    self.emit(error::return_issue(
                        f.body.span,
                        format!(
                            "function body must end with `return` on every path (found trailing value of type `{body_ty}`)"
                        ),
                        Some("write `return <expr>` — the last expression is not returned automatically".into()),
                    ));
                } else {
                    self.emit(error::return_issue(
                        f.body.span,
                        "function body must `return` (or `panic`) on every path".into(),
                        Some(
                            "an `if` without `else` only covers the true path — add `else { return … }` or a following `return`"
                                .into(),
                        ),
                    ));
                }
            }
            // R-NO-PROP: seal **inferred** returns after body solve
            // (`function f(of: Int) { return of == 0 }` without annotation).
            // Annotated results are already checked in `declare_function_sig`
            // (avoid duplicate E0410).
            if f.return_type.is_none() {
                let sealed = self.prune(&proto.return_type);
                self.reject_proposition_return_named(f.name.span, &sealed, Some(&f.name.name));
            }
        }
        self.return_ty = None;
        self.prop_err = None;
        self.in_async = false;
        self.pop_scope();
    }

    fn check_test(&mut self, t: &ast::TestDecl) {
        // §13.1 / R-NO-DONE: test body accepts any coherent success payload
        // (same shapes as main); every path must `return`.
        self.push_scope();
        let ret = self.unifier.fresh_var();
        self.return_ty = Some(ret);
        self.prop_err = None;
        self.in_async = t.is_async;
        let body_ty = self.synth_block(&t.body);
        let body_ty = self.prune(&body_ty);
        if !crate::ast::block_always_exits(&t.body) {
            if !matches!(body_ty, Type::Never) {
                self.emit(error::return_issue(
                    t.body.span,
                    format!(
                        "test body must end with `return` on every path (found trailing value of type `{body_ty}`)"
                    ),
                    Some("write `return <expr>` on every path".into()),
                ));
            } else {
                self.emit(error::return_issue(
                    t.body.span,
                    "test body must `return` (or `panic`) on every path".into(),
                    Some(
                        "an `if` without `else` only covers the true path — add `else { return … }` or a following `return`"
                            .into(),
                    ),
                ));
            }
        }
        self.return_ty = None;
        self.prop_err = None;
        self.in_async = false;
        self.pop_scope();
    }

    // ── expressions: synth / check ────────────────────────────────────

    pub fn check_expr(&mut self, expr: &Expr, expected: &Type) {
        // R-ADT-SUBSET: parent ctors inhabit subset types when the tag is allowed.
        if self.check_subset_ctor_intro(expr, expected) {
            self.record_type_at(expr.span, expected, None);
            return;
        }
        match &expr.kind {
            ExprKind::Lambda { params, body } => {
                // §4.6 / §7.2: lambdas are not early-exit contexts.
                let saved_return = self.return_ty.take();
                let saved_prop = self.prop_err.take();
                let saved_async = self.in_async;
                self.in_async = false;

                let expected = self.expand(expected);
                let expected = self.prune(&expected);
                match expected {
                    Type::Function {
                        params: exp_params,
                        ret,
                    } => {
                        if params.len() != exp_params.len() {
                            let expected_ty = Type::Function {
                                params: exp_params.clone(),
                                ret: ret.clone(),
                            };
                            let found_params: Vec<Type> =
                                params.iter().map(|_| self.unifier.fresh_var()).collect();
                            let found_ret = self.unifier.fresh_var();
                            self.emit(error::type_mismatch(
                                expr.span,
                                &expected_ty,
                                &Type::Function {
                                    params: found_params,
                                    ret: Box::new(found_ret),
                                },
                            ));
                            self.return_ty = saved_return;
                            self.prop_err = saved_prop;
                            self.in_async = saved_async;
                            return;
                        }
                        // R-NO-PROP: lambda elaborated as Function must not return Bool.
                        self.reject_proposition_return(expr.span, &ret);
                        self.push_scope();
                        for (p, ty) in params.iter().zip(exp_params.iter()) {
                            let pty = if let Some(ann) = &p.annotation {
                                let a = self.resolve_type(ann, RestContext::Flow);
                                self.expect(p.span, ty, &a);
                                a
                            } else {
                                ty.clone()
                            };
                            if self.env.would_shadow_module(&p.name.name) {
                                self.emit(Diagnostic {
                                    code: Code::E0300,
                                    span: p.name.span,
                                    message: format!(
                                        "cannot bind `{}`: name is bound to an imported module",
                                        p.name.name
                                    ),
                                    hint: None,
                                });
                            }
                            self.record_binding(p.name.span, &p.name.name, &pty);
                            self.define_value_at(
                                p.name.name.clone(),
                                p.name.span,
                                ValueBinding {
                                    ty: pty,
                                    protocol: None,
                                    generics: vec![],
                                    overload_index: 0,
                                },
                            );
                        }
                        self.check_expr(body, &ret);
                        self.pop_scope();
                    }
                    _ => {
                        let found = self.synth_expr(expr);
                        self.expect(expr.span, &expected, &found);
                    }
                }
                self.return_ty = saved_return;
                self.prop_err = saved_prop;
                self.in_async = saved_async;
            }
            ExprKind::Record(items) => {
                let expected = self.expand(expected);
                let expected = self.prune(&expected);
                // Empty `{}` is only legal as empty Dict (never empty record).
                if items.is_empty() {
                    if let Type::Named { name, args, .. } = &expected {
                        if name == "Dict" && args.len() == 2 {
                            if !comparable::is_legal_dict_set_key(
                                &args[0],
                                &self.unifier,
                                &self.home,
                                &self.abstracts,
                            ) {
                                self.emit(error::illegal_dict_set_key(expr.span, &args[0]));
                            }
                            self.empty_dict_lits
                                .insert((expr.span.start, expr.span.end));
                            self.record_type_at(expr.span, &expected, None);
                            return;
                        }
                    }
                    self.emit(Diagnostic {
                        code: Code::E0401,
                        span: expr.span,
                        message: "empty `{}` is not a record; only empty Dict is allowed".into(),
                        hint: Some(
                            "write `let d: Dict<K, V> = {}` or `dict.from(entries: [])`".into(),
                        ),
                    });
                    return;
                }
                if let Type::Record(exp_fields) = &expected {
                    self.check_record_literal(expr.span, items, exp_fields);
                } else if let Type::Named { name, .. } = &expected {
                    if name == "Dict" {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span: expr.span,
                            message: "dict literals use expression keys (e.g. `{ \"a\": 1 }`), not bare field names"
                                .into(),
                            hint: Some(
                                "write `{ \"a\": 1 }` or `dict.from(entries: […])`; `{ a: 1 }` is a record"
                                    .into(),
                            ),
                        });
                    } else {
                        let found = self.synth_expr(expr);
                        self.expect(expr.span, &expected, &found);
                    }
                } else {
                    let found = self.synth_expr(expr);
                    self.expect(expr.span, &expected, &found);
                }
            }
            ExprKind::DictLit(entries) => {
                let expected = self.expand(expected);
                let expected = self.prune(&expected);
                // Dict only with an explicit Dict expected type (R-DICT-LITERAL).
                if let Type::Named { name, args, .. } = &expected {
                    if name == "Dict" && args.len() == 2 {
                        let key_ty = args[0].clone();
                        let val_ty = args[1].clone();
                        if !comparable::is_legal_dict_set_key(
                            &key_ty,
                            &self.unifier,
                            &self.home,
                            &self.abstracts,
                        ) {
                            self.emit(error::illegal_dict_set_key(expr.span, &key_ty));
                        }
                        for e in entries {
                            self.check_expr(&e.key, &key_ty);
                            self.check_expr(&e.value, &val_ty);
                        }
                        self.dict_lit_as_dict
                            .insert((expr.span.start, expr.span.end));
                        self.record_type_at(expr.span, &expected, None);
                        return;
                    }
                }
                // Expected record: string-ident keys as fields.
                if let Type::Record(exp_fields) = &expected {
                    self.check_dict_lit_as_record(expr.span, entries, exp_fields);
                    self.record_type_at(expr.span, &expected, None);
                    return;
                }
                let found = self.synth_dict_lit(expr.span, entries);
                self.expect(expr.span, &expected, &found);
            }
            ExprKind::List(elems) => {
                let expected = self.expand(expected);
                let expected = self.prune(&expected);
                if let Type::Named { name, args, .. } = &expected {
                    if name == "List" && args.len() == 1 {
                        let elem_ty = &args[0];
                        if ty::contains_anonymous_record(elem_ty, &self.unifier)
                            && matches!(self.prune(elem_ty), Type::Record(_))
                        {
                            self.emit(error::e0632_record_rest(expr.span));
                        }
                        for e in elems {
                            self.check_expr(e, elem_ty);
                        }
                        return;
                    }
                }
                let found = self.synth_expr(expr);
                self.expect(expr.span, &expected, &found);
            }
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                self.check_match(scrutinee, arms, expected);
                self.record_type_at(expr.span, expected, None);
            }
            _ => {
                if self.try_fixed_width_int_literal(expr, expected) {
                    return;
                }
                let found = self.synth_expr(expr);
                if self.try_string_as_vnode_child(expr, expected, &found) {
                    return;
                }
                self.expect(expr.span, expected, &found);
            }
        }
    }

    /// R-JSX: a `String` expression in a `VNode` slot (e.g. JSX child hole)
    /// is accepted and recorded for codegen as `Text(s)`.
    fn try_string_as_vnode_child(
        &mut self,
        expr: &Expr,
        expected: &Type,
        found: &Type,
    ) -> bool {
        let expected = self.prune(&self.expand(expected));
        let found = self.prune(&self.expand(found));
        // Only `web:ui` / `std/web/ui` (legacy: `web:ui` / `std/ono/ui`) VNode — not a user ADT.
        let is_vnode = matches!(
            &expected,
            Type::Named { name, module, .. }
                if name == "VNode"
                    && (module == "std/web/ui"
                        || module.ends_with("/std/web/ui")
                        || module == "std/ono/ui"
                        || module.ends_with("/std/ono/ui"))
        );
        if !is_vnode {
            return false;
        }
        if !matches!(found, Type::String) {
            return false;
        }
        self.vnode_string_coercions
            .insert((expr.span.start, expr.span.end));
        self.record_type_at(expr.span, &expected, None);
        true
    }

    /// Accept `120` / `-1` when expected is `U8`…`I32` and the value is in range.
    /// Records a wrap for AST rewrite before emit. Returns true if handled.
    fn try_fixed_width_int_literal(&mut self, expr: &Expr, expected: &Type) -> bool {
        let expected = self.expand(expected);
        let expected = self.prune(&expected);
        let Some((ctor, min, max)) = fixed_width::fixed_width_range(&expected) else {
            return false;
        };
        let Some((value, span)) = fixed_width::int_literal_value(expr) else {
            return false;
        };
        if value < min || value > max {
            self.emit(Diagnostic {
                code: Code::E0401,
                span,
                message: format!(
                    "integer literal `{value}` is outside the range of `{ctor}` ({min}…{max})"
                ),
                hint: Some(format!(
                    "use a literal in {min}…{max}, or `{ctor}.fromInt` for non-literal values"
                )),
            });
            // Still record as expected type so later uses don't cascade.
            self.record_type_at(expr.span, &expected, None);
            return true;
        }
        // Language carrier: runtime is the number itself (no wrap map).
        self.record_type_at(expr.span, &expected, None);
        true
    }

    pub fn synth_expr(&mut self, expr: &Expr) -> Type {
        let ty = match &expr.kind {
            ExprKind::Int(_) => Type::Int,
            ExprKind::Float(_) => Type::Float,
            ExprKind::Bool(_) => Type::Bool,
            ExprKind::Str(_) => Type::String,
            ExprKind::Void => Type::Void,
            ExprKind::Var(name) => self.synth_var(expr.span, name),
            ExprKind::CtorName(name) => self.synth_ctor_name(expr.span, name),
            ExprKind::Field { base, name } => {
                // Payload-refined path (e.g. after `if (r.opt)` then `r.opt` is T).
                if let Some(ty) = self.maybe_payload_unwrap(expr) {
                    ty
                } else {
                    self.synth_field(expr.span, base, name)
                }
            }
            ExprKind::OptField { base, name } => self.synth_opt_field(expr.span, base, name),
            ExprKind::Index { base, index } => {
                if let Some(ty) = self.maybe_payload_unwrap(expr) {
                    ty
                } else {
                    self.synth_index(expr.span, base, index)
                }
            }
            ExprKind::Call { callee, args } => self.synth_call(expr.span, callee, args),
            ExprKind::Lambda { params, body } => self.synth_lambda(params, body),
            ExprKind::Block(b) => self.synth_expr_block(b),
            // Value position (let RHS, return/produce operand, call arg, …).
            // Incomplete `if` (no final else) is illegal here — R-IF-TOTAL-VALUE.
            ExprKind::If(ifx) => self.synth_if(ifx, /*as_value*/ true),
            ExprKind::Match {
                scrutinee, arms, ..
            } => self.synth_match(scrutinee, arms),
            ExprKind::Binary { op, lhs, rhs } => self.synth_binary(expr.span, *op, lhs, rhs),
            ExprKind::Unary { op, operand } => self.synth_unary(expr.span, *op, operand),
            ExprKind::Pipe { op, subject, stage } => {
                self.synth_pipe(expr.span, *op, subject, stage)
            }
            ExprKind::Propagate(inner) => self.synth_propagate(expr.span, inner),
            ExprKind::Ternary {
                cond,
                then_branch,
                else_branch,
            } => {
                // R-TOBOOL: condition uses home `toBool` (not only language Bool).
                let ct = self.synth_expr(cond);
                let ct = self.prune(&self.expand(&ct));
                self.require_to_bool(cond.span, &ct);
                self.reject_dead_condition(cond);
                let cf = self.cond_facts(cond);
                let t = self.with_path_facts(cf.on_true, |me| me.synth_expr(then_branch));
                let e = self.with_path_facts(cf.on_false, |me| me.synth_expr(else_branch));
                self.unify(else_branch.span, &t, &e);
                self.prune(&t)
            }
            ExprKind::Await(inner) => self.synth_await(expr.span, inner),
            ExprKind::Return(inner) => {
                // R-MATCH-NO-RETURN: no `return` under match (bare arms or braces).
                if self.match_depth > 0 {
                    self.emit(error::return_issue(
                        expr.span,
                        "`return` is not legal inside `match` (R-MATCH-NO-RETURN)".into(),
                        Some(
                            "match arms yield values (bare expression or `produce`); use `return match { … }` to exit the function"
                                .into(),
                        ),
                    ));
                    let _ = self.synth_expr(inner);
                    return Type::Never;
                }
                // R-RETURN-VALUE-REGION: no `return` inside value regions
                // (expression blocks / value-`if` arms). Those use `produce`;
                // `return` only leaves function/test bodies (avoids IIFE trap).
                if !self.produce_stack.is_empty() {
                    self.emit(error::return_issue(
                        expr.span,
                        "`return` is not legal inside an expression block (value region)"
                            .into(),
                        Some(
                            "use `produce <expr>` to yield the block's value; `return` only exits a `function` or `test` body"
                                .into(),
                        ),
                    ));
                    let _ = self.synth_expr(inner);
                    return Type::Never;
                }
                match self.return_ty.clone() {
                    Some(expected) if self.try_fixed_width_int_literal(inner, &expected) => {
                        return Type::Never;
                    }
                    Some(expected) => {
                        // R-ADT-SUBSET ctor intro (e.g. `return Get` as subset).
                        if self.check_subset_ctor_intro(inner, &expected) {
                            // ok
                        } else if matches!(inner.kind, ExprKind::Match { .. }) {
                            // Check mode so match arms see the expected type
                            // (residual catch-alls / ctor intro per arm).
                            self.check_expr(inner, &expected);
                        } else {
                            let t = self.synth_expr(inner);
                            // R-JSX: `return s` with return type `VNode` lifts String→Text.
                            if self.try_string_as_vnode_child(inner, &expected, &t) {
                                // ok
                            } else {
                                let e = self.prune(&expected);
                                let f = self.prune(&t);
                                if self.is_adt_subset_of(&f, &e) {
                                    // subset ≤ parent (returning subset where parent expected)
                                } else if self
                                    .unifier
                                    .unify(&e, &f, &self.home, &self.abstracts)
                                    .is_err()
                                {
                                    let e = self.prune(&e);
                                    let f = self.prune(&f);
                                    self.emit(error::return_issue(
                                        inner.span,
                                        format!("return type mismatch: expected `{e}`, found `{f}`"),
                                        None,
                                    ));
                                }
                            }
                        }
                    }
                    None => {
                        self.emit(error::return_issue(
                            expr.span,
                            "`return` is only legal in a `function` body (not inside a lambda)"
                                .into(),
                            Some("a lambda's value is its body (§4.6); use `produce` in expression blocks".into()),
                        ));
                    }
                }
                Type::Never
            }
            ExprKind::Produce(inner) => {
                let expected_fw = self.produce_stack.last().map(|f| f.expected.clone());
                if let Some(expected) = expected_fw {
                    if self.try_fixed_width_int_literal(inner, &expected) {
                        if let Some(frame) = self.produce_stack.last_mut() {
                            frame.used = true;
                        }
                        return Type::Never;
                    }
                }
                let t = self.synth_expr(inner);
                match self.produce_stack.last_mut() {
                    Some(frame) => {
                        frame.used = true;
                        let expected = frame.expected.clone();
                        // R-JSX: `produce s` when the value region expects `VNode`.
                        if self.try_string_as_vnode_child(inner, &expected, &t) {
                            // ok
                        } else if self
                            .unifier
                            .unify(&expected, &t, &self.home, &self.abstracts)
                            .is_err()
                        {
                            let e = self.prune(&expected);
                            let f = self.prune(&t);
                            self.emit(error::produce_issue(
                                inner.span,
                                format!("produce type mismatch: expected `{e}`, found `{f}`"),
                                None,
                            ));
                        }
                    }
                    None => {
                        self.emit(error::produce_issue(
                            expr.span,
                            "`produce` is only legal inside `{ … }` expression blocks"
                                .into(),
                            Some(
                                "function and test bodies must use `return`; bare match arms are expressions and do not use `produce`"
                                    .into(),
                            ),
                        ));
                    }
                }
                Type::Never
            }
            ExprKind::Panic(inner) => {
                let t = self.synth_expr(inner);
                self.expect(inner.span, &Type::String, &t);
                Type::Never
            }
            ExprKind::Inspect(inner) => {
                let _ = self.synth_expr(inner);
                Type::String
            }
            ExprKind::Record(items) => self.synth_record(expr.span, items),
            ExprKind::DictLit(entries) => self.synth_dict_lit(expr.span, entries),
            ExprKind::List(elems) => self.synth_list(expr.span, elems),
            ExprKind::Template(t) => self.synth_template(t),
        };
        // Prefer binding name on uses of bare vars; still record the expr type.
        let name = match &expr.kind {
            ExprKind::Var(n) => Some(n.clone()),
            _ => None,
        };
        self.record_type_at(expr.span, &ty, name);
        ty
    }

    fn synth_var(&mut self, span: Span, name: &str) -> Type {
        if self.env.is_module_name(name) {
            // Module names are not values; only legal as Field base.
            // Synthesizing alone is an error unless used as field head.
            self.emit(Diagnostic {
                code: Code::E0300,
                span,
                message: format!("`{name}` is a module, not a value"),
                hint: Some(format!("use `{name}.fn(…)` for a qualified call")),
            });
            return self.unifier.fresh_var();
        }
        // R-FLOW-REFINE: path-refined payload type (Option/Result/ADT unwrap).
        if let Some(ty) = flow::refined_payload(&PathKey::var(name), &self.path_facts) {
            if span.start < span.end {
                self.payload_unwraps.insert((span.start, span.end));
            }
            return ty;
        }
        if let Some(b) = self.env.lookup_value(name) {
            let ty = b.ty.clone();
            let gens = b.generics.clone();
            if gens.is_empty() {
                ty
            } else {
                ty::instantiate(&gens, &ty, &mut self.unifier)
            }
        } else {
            self.emit(error::unbound(span, "value", name));
            self.unifier.fresh_var()
        }
    }

    fn synth_ctor_name(&mut self, span: Span, name: &str) -> Type {
        if let Some(b) = self.env.lookup_value(name) {
            let ty = b.ty.clone();
            let gens = b.generics.clone();
            if gens.is_empty() {
                ty
            } else {
                ty::instantiate(&gens, &ty, &mut self.unifier)
            }
        } else if let Some(c) = self.env.lookup_ctor(name) {
            let gens = c.generics.clone();
            let ty = match &c.kind {
                CtorBindingKind::Nullary => c.result.clone(),
                CtorBindingKind::Payload(p) => Type::Function {
                    params: vec![p.clone()],
                    ret: Box::new(c.result.clone()),
                },
                CtorBindingKind::Shape(fs) => Type::Function {
                    params: fs.iter().map(|f| f.ty.clone()).collect(),
                    ret: Box::new(c.result.clone()),
                },
            };
            if gens.is_empty() {
                ty
            } else {
                ty::instantiate(&gens, &ty, &mut self.unifier)
            }
        } else {
            self.emit(error::unbound(span, "constructor", name));
            self.unifier.fresh_var()
        }
    }

    fn synth_field(&mut self, span: Span, base: &Expr, name: &ast::LowerName) -> Type {
        // Module-qualified: `list.map`
        if let ExprKind::Var(mod_name) = &base.kind {
            if let Some(mb) = self.env.lookup_module(mod_name).cloned() {
                // Record the module identifier for hover (`string` in `string.length`).
                self.record_type_at(
                    base.span,
                    &Type::module_marker(&mb.path),
                    Some(mod_name.clone()),
                );
                if let Some(overloads) = mb.export_overloads(&name.name) {
                    // Single overload → its type; multiple → only usable as a call
                    // (operator / call resolution picks by argument types).
                    let vb = &overloads[0];
                    let scheme = vb.ty.clone();
                    let gens = vb.generics.clone();
                    let labels = vb.protocol.as_ref().map(|p| p.labels.clone());
                    // Record declared scheme + labels for hover
                    // (`item: T, onto: List<T>`), not the instantiated `?11` form.
                    self.record_function_type_at(
                        name.span,
                        &scheme,
                        Some(name.name.clone()),
                        labels,
                    );
                    let ty = if gens.is_empty() || overloads.len() > 1 {
                        scheme
                    } else {
                        ty::instantiate(&gens, &scheme, &mut self.unifier)
                    };
                    return ty;
                }
                if let Some(cb) = mb.ctor_exports.get(&name.name) {
                    let gens = cb.generics.clone();
                    let labels = cb.protocol.as_ref().map(|p| p.labels.clone());
                    let scheme = match &cb.kind {
                        CtorBindingKind::Nullary => cb.result.clone(),
                        CtorBindingKind::Payload(p) => Type::Function {
                            params: vec![p.clone()],
                            ret: Box::new(cb.result.clone()),
                        },
                        CtorBindingKind::Shape(fs) => Type::Function {
                            params: fs.iter().map(|f| f.ty.clone()).collect(),
                            ret: Box::new(cb.result.clone()),
                        },
                    };
                    self.record_function_type_at(
                        name.span,
                        &scheme,
                        Some(name.name.clone()),
                        labels,
                    );
                    let ty = if gens.is_empty() {
                        scheme
                    } else {
                        ty::instantiate(&gens, &scheme, &mut self.unifier)
                    };
                    return ty;
                }
                self.emit(error::unbound(name.span, "export", &name.name));
                return self.unifier.fresh_var();
            }
        }

        let base_ty = self.synth_expr(base);
        let base_ty = self.expand(&base_ty);
        let base_ty = self.prune(&base_ty);

        // Undetermined receiver (§6.2).
        if matches!(base_ty, Type::Var(_)) {
            self.emit(error::unknown_receiver(span));
            return self.unifier.fresh_var();
        }

        // Record fields.
        if let Type::Record(fields) = &base_ty {
            if let Some((_, t)) = fields.iter().find(|(n, _)| n == &name.name) {
                return t.clone();
            }
            self.emit(error::unknown_field(name.span, &base_ty, &name.name));
            return self.unifier.fresh_var();
        }

        // Single-constructor shape ADT (local table or stdlib/import ctors).
        if let Type::Named {
            name: ty_name,
            module,
            args,
        } = &base_ty
        {
            match self.shape_field_type(ty_name, module, args, &name.name) {
                Ok(Some(ft)) => return ft,
                Err(()) => {
                    self.emit(error::e0634_private_field(name.span, ty_name, &name.name));
                    return self.unifier.fresh_var();
                }
                Ok(None) => {
                    // If we know it's a shape type but the field is missing:
                    if self.is_shape_type(ty_name, module) {
                        self.emit(error::unknown_field(name.span, &base_ty, &name.name));
                        return self.unifier.fresh_var();
                    }
                }
            }
            // Abstract over record inside home: expand already done.
        }

        // Hint for method-style mistakes on builtins.
        self.emit(error::unknown_field(name.span, &base_ty, &name.name));
        self.unifier.fresh_var()
    }

    /// `record.has` / `record.get` when the callee is the `ono:record` package.
    fn synth_record_package_call(
        &mut self,
        span: Span,
        callee: &Expr,
        args: &[Arg],
    ) -> Option<Type> {
        let ExprKind::Field { base, name } = &callee.kind else {
            return None;
        };
        let ExprKind::Var(mod_name) = &base.kind else {
            return None;
        };
        let mb = self.env.lookup_module(mod_name)?;
        // Graph key for `import "ono:record"` is `std/ono/record`.
        if mb.path != "std/ono/record" {
            return None;
        }
        let method = name.name.as_str();
        if method != "has" && method != "get" {
            return None;
        }

        let mut record_expr: Option<&Expr> = None;
        let mut key_expr: Option<&Expr> = None;
        for arg in args {
            match arg {
                Arg::Labeled { label, value } if label.name == "record" => {
                    record_expr = Some(value)
                }
                Arg::Labeled { label, value } if label.name == "key" => key_expr = Some(value),
                Arg::Bare(e) if record_expr.is_none() => record_expr = Some(e),
                Arg::Bare(e) if key_expr.is_none() => key_expr = Some(e),
                Arg::Labeled { label, .. } => {
                    self.emit(error::wrong_label(label.span, &label.name, "record method"));
                }
                Arg::Spread(e) => {
                    self.emit(Diagnostic {
                        code: Code::E0711,
                        span: e.span,
                        message: "spread is only valid for shape-constructor calls".into(),
                        hint: None,
                    });
                }
                _ => {}
            }
        }
        let (Some(rec_e), Some(key_e)) = (record_expr, key_expr) else {
            self.emit(Diagnostic {
                code: Code::E0401,
                span,
                message: format!("`record.{method}` requires labels `record` and `key`"),
                hint: None,
            });
            return Some(self.unifier.fresh_var());
        };

        let rec_ty = self.synth_expr(rec_e);
        let rec_ty = self.expand(&rec_ty);
        let rec_ty = self.prune(&rec_ty);
        let Type::Record(fields) = rec_ty else {
            self.emit(Diagnostic {
                code: Code::E0401,
                span: rec_e.span,
                message: format!(
                    "`record.{method}` requires a record, found `{}`",
                    self.prune(&rec_ty)
                ),
                hint: Some("use static `.field` access, or `Dict` for open maps".into()),
            });
            return Some(self.unifier.fresh_var());
        };

        let key_ty = self.synth_expr(key_e);
        let key_ty = self.prune(&key_ty);
        if !comparable::is_legal_record_key(&key_ty, &self.unifier, &self.home, &self.abstracts) {
            self.emit(Diagnostic {
                code: Code::E0401,
                span: key_e.span,
                message: format!(
                    "record key must be String or an integer type (Int, UInt, U8…I32), found `{key_ty}`"
                ),
                hint: Some(
                    "field names are strings at runtime; integer keys are stringified for lookup"
                        .into(),
                ),
            });
        }

        // Record protocol for arg reorder / signature help.
        let ret_ty = if method == "has" {
            Type::Bool
        } else {
            match self.record_uniform_value_type(span, &fields) {
                Some(v) => Type::option(v),
                None => Type::option(self.unifier.fresh_var()),
            }
        };
        let proto = CallProtocol::new(
            vec!["record".into(), "key".into()],
            vec![Type::Record(fields), key_ty],
            ret_ty.clone(),
            true,
        );
        self.protocols.insert(span.start, proto);
        Some(ret_ty)
    }

    /// `base[index]` → `get` on Record or Dict (R-RECORD-INDEX).
    fn synth_index(&mut self, span: Span, base: &Expr, index: &Expr) -> Type {
        let base_ty = self.synth_expr(base);
        let base_ty = self.expand(&base_ty);
        let base_ty = self.prune(&base_ty);

        // Dict<K, V>[key] → Option<V>
        if let Type::Named { name, module, args } = &base_ty {
            if name == "Dict" && args.len() == 2 {
                let key_ty = args[0].clone();
                let val_ty = args[1].clone();
                self.check_expr(index, &key_ty);
                self.index_targets.insert(
                    (span.start, span.end),
                    IndexTarget::DictGet {
                        module: module.clone(),
                    },
                );
                return Type::option(val_ty);
            }
        }

        // Record[key: String|int] → Option<V> when all fields share V
        if let Type::Record(fields) = &base_ty {
            let key_ty = self.synth_expr(index);
            let key_ty = self.prune(&key_ty);
            if !comparable::is_legal_record_key(&key_ty, &self.unifier, &self.home, &self.abstracts)
            {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span: index.span,
                    message: format!(
                        "record index key must be String or an integer type (Int, UInt, U8…I32), found `{key_ty}`"
                    ),
                    hint: Some(
                        "field names are strings at runtime; integer keys are stringified for lookup"
                            .into(),
                    ),
                });
            }
            match self.record_uniform_value_type(span, fields) {
                Some(v) => {
                    self.index_targets
                        .insert((span.start, span.end), IndexTarget::RecordGet);
                    return Type::option(v);
                }
                None => {
                    // Error already emitted when heterogeneous / empty handled.
                    return Type::option(self.unifier.fresh_var());
                }
            }
        }

        self.emit(Diagnostic {
            code: Code::E0401,
            span,
            message: format!("index `[]` requires a record or `Dict`, found `{base_ty}`"),
            hint: Some(
                "use `r.field` for static fields, `dict.get` / `record.get`, or a Dict literal"
                    .into(),
            ),
        });
        self.unifier.fresh_var()
    }

    /// All record fields must share one value type for dynamic `get` / `[]`.
    /// Empty record → `Option` of a fresh var (always `None` at runtime).
    fn record_uniform_value_type(&mut self, span: Span, fields: &[(String, Type)]) -> Option<Type> {
        if fields.is_empty() {
            return Some(self.unifier.fresh_var());
        }
        let mut acc = fields[0].1.clone();
        for (name, ft) in fields.iter().skip(1) {
            let ft = ft.clone();
            if self
                .unifier
                .unify(&acc, &ft, &self.home, &self.abstracts)
                .is_err()
            {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "dynamic record get requires uniform field types; `{name}` has `{ft}`, earlier fields have `{}`",
                        self.prune(&acc)
                    ),
                    hint: Some(
                        "use static field access (`.name`), or store the data in `Dict<K, V>`"
                            .into(),
                    ),
                });
                return None;
            }
            acc = self.prune(&acc);
        }
        Some(self.prune(&acc))
    }

    fn synth_opt_field(&mut self, span: Span, base: &Expr, name: &ast::LowerName) -> Type {
        let base_ty = self.synth_expr(base);
        let base_ty = self.prune(&base_ty);
        match base_ty {
            Type::Named { name: n, args, .. } if n == "Option" && args.len() == 1 => {
                let inner = args[0].clone();
                // Build a synthetic field access type on inner.
                let expanded = self.expand(&inner);
                let field_ty = self.field_type_of(&expanded, name);
                match self.prune(&field_ty) {
                    Type::Named {
                        name: on,
                        args: oargs,
                        ..
                    } if on == "Option" && oargs.len() == 1 => {
                        // Flatten.
                        Type::option(oargs[0].clone())
                    }
                    other => Type::option(other),
                }
            }
            other => {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "`?.` requires `Option<_>`, found `{other}` — did you mean `.`?"
                    ),
                    hint: None,
                });
                self.unifier.fresh_var()
            }
        }
    }

    fn field_type_of(&mut self, ty: &Type, name: &ast::LowerName) -> Type {
        let ty = self.prune(ty);
        if let Type::Record(fields) = &ty {
            if let Some((_, t)) = fields.iter().find(|(n, _)| n == &name.name) {
                return t.clone();
            }
            self.emit(error::unknown_field(name.span, &ty, &name.name));
            return self.unifier.fresh_var();
        }
        if let Type::Named {
            name: ty_name,
            module,
            args,
        } = &ty
        {
            if let Ok(Some(ft)) = self.shape_field_type(ty_name, module, args, &name.name) {
                return ft;
            }
        }
        self.emit(error::field_on_non_record(name.span, &ty));
        self.unifier.fresh_var()
    }

    /// Whether the current module may see a private field of `home_module`.
    fn can_see_private_fields(&self, home_module: &str) -> bool {
        self.home == home_module
    }

    /// Field type for a single-constructor shape, from local ADTs or ctor bindings.
    /// Returns `Err(())` when the field exists but is private outside its home.
    fn shape_field_type(
        &self,
        ty_name: &str,
        module: &str,
        args: &[Type],
        field: &str,
    ) -> Result<Option<Type>, ()> {
        let key = (module.to_string(), ty_name.to_string());
        if let Some(adt) = self.adts.get(&key) {
            if let Some(fields) = adt.single_shape_fields() {
                let mut map = HashMap::new();
                for (p, a) in adt.params.iter().zip(args.iter()) {
                    map.insert(p.clone(), a.clone());
                }
                if let Some(f) = fields.iter().find(|f| f.name == field) {
                    if f.private && !self.can_see_private_fields(module) {
                        return Err(());
                    }
                    return Ok(Some(ty::substitute_params(&f.ty, &map)));
                }
                return Ok(None);
            }
        }
        // Stdlib / imported shape: ctor name usually equals type name.
        if let Some(c) = self.env.lookup_ctor(ty_name) {
            if c.type_name == ty_name {
                if let CtorBindingKind::Shape(fields) = &c.kind {
                    let mut map = HashMap::new();
                    for (p, a) in c.generics.iter().zip(args.iter()) {
                        map.insert(p.clone(), a.clone());
                    }
                    if let Some(f) = fields.iter().find(|f| f.name == field) {
                        if f.private && !self.can_see_private_fields(&c.home_module) {
                            return Err(());
                        }
                        return Ok(Some(ty::substitute_params(&f.ty, &map)));
                    }
                }
            }
        }
        // Search imported modules / shared ADT table for the type's home.
        if let Some(fields) = self.module_shape_fields(module, ty_name) {
            if let Some(f) = fields.iter().find(|f| f.name == field) {
                if f.private && !self.can_see_private_fields(module) {
                    return Err(());
                }
                return Ok(Some(f.ty.clone()));
            }
        }
        Ok(None)
    }

    /// Shape fields of a single-ctor ADT (from shared ADT table or exports).
    fn module_shape_fields(&self, module_path: &str, ty_name: &str) -> Option<Vec<ShapeField>> {
        let key = (module_path.to_string(), ty_name.to_string());
        if let Some(adt) = self.adts.get(&key) {
            if let Some(fields) = adt.single_shape_fields() {
                return Some(fields.to_vec());
            }
        }
        if let Some(mb) = self.builtins.get(module_path) {
            if let Some(c) = mb.ctor_exports.get(ty_name) {
                if let CtorBindingKind::Shape(fields) = &c.kind {
                    return Some(fields.clone());
                }
            }
        }
        // User / platform modules are installed under import aliases; match by
        // canonical ModuleBinding.path (normalized filesystem key).
        if let Some(mb) = self.env.module_by_path(module_path) {
            if let Some(c) = mb.ctor_exports.get(ty_name) {
                if let CtorBindingKind::Shape(fields) = &c.kind {
                    return Some(fields.clone());
                }
            }
        }
        None
    }

    fn is_shape_type(&self, ty_name: &str, module: &str) -> bool {
        let key = (module.to_string(), ty_name.to_string());
        if self
            .adts
            .get(&key)
            .and_then(|a| a.single_shape_fields())
            .is_some()
        {
            return true;
        }
        if let Some(c) = self.env.lookup_ctor(ty_name) {
            if c.type_name == ty_name {
                if matches!(c.kind, CtorBindingKind::Shape(_)) {
                    return true;
                }
            }
        }
        self.module_shape_fields(module, ty_name).is_some()
    }

    fn synth_call(&mut self, span: Span, callee: &Expr, args: &[Arg]) -> Type {
        // Resolve callee + optional protocol.
        let (callee_ty, protocol) = self.resolve_callee(callee);

        // R-RECORD-INDEX: `record.has` / `record.get` need a record-shaped
        // `record:` arg and (for get) a uniform field value type.
        if let Some(ret) = self.synth_record_package_call(span, callee, args) {
            return ret;
        }

        if let Some(proto) = protocol {
            // Labeled call protocol.
            let proto = self.instantiate_protocol(&proto);
            self.protocols.insert(span.start, proto.clone());
            return self.check_labeled_call(span, &proto, args, "function");
        }

        // Positional call of a function value.
        let callee_ty = self.prune(&callee_ty);
        match callee_ty {
            Type::Function { params, ret } => {
                // Classify args: bare only for positional; labeled is error.
                let mut bare_vals = Vec::new();
                for arg in args {
                    match arg {
                        Arg::Bare(e) => bare_vals.push(e),
                        Arg::Labeled { label, .. } => {
                            self.emit(error::wrong_label(
                                label.span,
                                &label.name,
                                "function value",
                            ));
                        }
                        Arg::Spread(e) => {
                            self.emit(Diagnostic {
                                code: Code::E0711,
                                span: e.span,
                                message: "spread is only valid for shape-constructor calls".into(),
                                hint: None,
                            });
                        }
                    }
                }
                if bare_vals.len() != params.len() {
                    self.emit(Diagnostic {
                        code: Code::E0401,
                        span,
                        message: format!(
                            "expected {} argument(s), found {}",
                            params.len(),
                            bare_vals.len()
                        ),
                        hint: None,
                    });
                }
                for (e, p) in bare_vals.iter().zip(params.iter()) {
                    self.check_expr(e, p);
                }
                *ret
            }
            other => {
                // R-M2-51: nullary constructor call `On()` is Call with zero args;
                // semantically identical to bare `On` (the ADT value, not a function).
                if args.is_empty() {
                    if let ExprKind::CtorName(name) = &callee.kind {
                        if let Some(c) = self.env.lookup_ctor(name) {
                            if matches!(c.kind, CtorBindingKind::Nullary) {
                                return self.prune(&c.result);
                            }
                        }
                    }
                }
                // Payload ctor called with bare args may still be Function after instantiate.
                if args.len() == 1 {
                    if let Arg::Bare(e) = &args[0] {
                        // Try as if function of one arg.
                        let arg_ty = self.synth_expr(e);
                        let ret = self.unifier.fresh_var();
                        let expected = Type::Function {
                            params: vec![arg_ty],
                            ret: Box::new(ret.clone()),
                        };
                        self.expect(span, &expected, &other);
                        return ret;
                    }
                }
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!("cannot call value of type `{other}`"),
                    hint: None,
                });
                self.unifier.fresh_var()
            }
        }
    }

    fn resolve_callee(&mut self, callee: &Expr) -> (Type, Option<CallProtocol>) {
        // Bare name of declared function / ctor.
        // Note: this path does not go through `synth_expr`, so record type-at
        // for the callee span here (hover on call-site names).
        match &callee.kind {
            ExprKind::Var(name) => {
                if let Some(b) = self.env.lookup_value(name) {
                    let protocol = b.protocol.clone();
                    let gens = b.generics.clone();
                    let scheme = b.ty.clone();
                    let labels = protocol.as_ref().map(|p| p.labels.clone());
                    // Hover shows declared scheme + labels, not `?11`.
                    self.record_function_type_at(callee.span, &scheme, Some(name.clone()), labels);
                    let ty = if gens.is_empty() {
                        scheme
                    } else {
                        ty::instantiate(&gens, &scheme, &mut self.unifier)
                    };
                    let protocol = protocol.map(|p| {
                        if gens.is_empty() {
                            p
                        } else {
                            self.instantiate_protocol_with(&p, &gens)
                        }
                    });
                    return (ty, protocol);
                }
                (self.synth_expr(callee), None)
            }
            ExprKind::CtorName(name) => {
                if let Some(c) = self.env.lookup_ctor(name).cloned() {
                    let gens = c.generics.clone();
                    let protocol = c.protocol.clone();
                    let labels = protocol.as_ref().map(|p| p.labels.clone());
                    let scheme = match &c.kind {
                        CtorBindingKind::Nullary => c.result.clone(),
                        CtorBindingKind::Payload(p) => Type::Function {
                            params: vec![p.clone()],
                            ret: Box::new(c.result.clone()),
                        },
                        CtorBindingKind::Shape(fs) => {
                            if let Some(p) = &protocol {
                                p.positional_function_type()
                            } else {
                                Type::Function {
                                    params: fs.iter().map(|f| f.ty.clone()).collect(),
                                    ret: Box::new(c.result.clone()),
                                }
                            }
                        }
                    };
                    self.record_function_type_at(callee.span, &scheme, Some(name.clone()), labels);
                    let ty = if gens.is_empty() {
                        scheme
                    } else {
                        ty::instantiate(&gens, &scheme, &mut self.unifier)
                    };
                    let protocol = protocol.map(|p| {
                        if gens.is_empty() {
                            p
                        } else {
                            self.instantiate_protocol_with(&p, &gens)
                        }
                    });
                    // Payload ctors: no labeled protocol.
                    let protocol = match &c.kind {
                        CtorBindingKind::Payload(_) | CtorBindingKind::Nullary => None,
                        CtorBindingKind::Shape(_) => protocol,
                    };
                    return (ty, protocol);
                }
                (self.synth_expr(callee), None)
            }
            ExprKind::Field { base, name } => {
                if let ExprKind::Var(mod_name) = &base.kind {
                    if let Some(mb) = self.env.lookup_module(mod_name).cloned() {
                        // Module head for hover (`string` in `string.length(...)`).
                        self.record_type_at(
                            base.span,
                            &Type::module_marker(&mb.path),
                            Some(mod_name.clone()),
                        );
                        if let Some(overloads) = mb.export_overloads(&name.name) {
                            // Prefer the first overload for protocol scaffolding;
                            // call-site argument checking still unifies with params.
                            // Full type-directed pick happens in `resolve_call_overloads`
                            // when argument types are known (operators + labeled calls).
                            let vb = &overloads[0];
                            let gens = vb.generics.clone();
                            let protocol = vb.protocol.clone();
                            let scheme = vb.ty.clone();
                            let labels = protocol.as_ref().map(|p| p.labels.clone());
                            // Scheme + labels for hover: `(item: T, onto: List<T>) => …`
                            self.record_function_type_at(
                                name.span,
                                &scheme,
                                Some(name.name.clone()),
                                labels.clone(),
                            );
                            self.record_function_type_at(
                                callee.span,
                                &scheme,
                                Some(name.name.clone()),
                                labels,
                            );
                            let ty = if gens.is_empty() {
                                scheme
                            } else {
                                ty::instantiate(&gens, &scheme, &mut self.unifier)
                            };
                            let protocol = protocol.map(|p| {
                                if gens.is_empty() {
                                    p
                                } else {
                                    self.instantiate_protocol_with(&p, &gens)
                                }
                            });
                            return (ty, protocol);
                        }
                    }
                }
                // Field of a value — positional only.
                (self.synth_expr(callee), None)
            }
            _ => (self.synth_expr(callee), None),
        }
    }

    fn instantiate_protocol(&mut self, proto: &CallProtocol) -> CallProtocol {
        // Protocol types may still contain Params if not yet instantiated.
        proto.clone()
    }

    fn instantiate_protocol_with(&mut self, proto: &CallProtocol, gens: &[String]) -> CallProtocol {
        let mut map = HashMap::new();
        for g in gens {
            map.insert(g.clone(), self.unifier.fresh_var());
        }
        CallProtocol {
            labels: proto.labels.clone(),
            param_types: proto
                .param_types
                .iter()
                .map(|t| ty::substitute_params(t, &map))
                .collect(),
            return_type: ty::substitute_params(&proto.return_type, &map),
            pipe_fills_first: proto.pipe_fills_first,
        }
    }

    fn check_labeled_call(
        &mut self,
        span: Span,
        proto: &CallProtocol,
        args: &[Arg],
        decl_name: &str,
    ) -> Type {
        let mut provided: HashMap<String, &Expr> = HashMap::new();
        let mut spreads: Vec<&Expr> = Vec::new();
        let mut seen_labels: HashSet<String> = HashSet::new();

        for arg in args {
            match arg {
                Arg::Labeled { label, value } => {
                    if !seen_labels.insert(label.name.clone()) {
                        self.emit(error::duplicate_label(label.span, &label.name));
                        continue;
                    }
                    if !proto.labels.iter().any(|l| l == &label.name) {
                        self.emit(error::extra_label(label.span, &label.name, decl_name));
                        continue;
                    }
                    provided.insert(label.name.clone(), value);
                }
                Arg::Bare(e) => {
                    // Pun: bare Var whose name is a label. Also allow bare
                    // CtorName as a pun-like form for `of: Row` in decode.shape
                    // when the label was written positionally... no — labels
                    // are required. Bare non-Var is E0711 unless payload protocol.
                    if let ExprKind::Var(n) = &e.kind {
                        if !seen_labels.insert(n.clone()) {
                            self.emit(error::duplicate_label(e.span, n));
                            continue;
                        }
                        if !proto.labels.iter().any(|l| l == n) {
                            self.emit(error::extra_label(e.span, n, decl_name));
                            continue;
                        }
                        provided.insert(n.clone(), e);
                    } else if let ExprKind::CtorName(n) = &e.kind {
                        // `of: Row` is labeled; bare `Row` as pun for label `of` is
                        // not — CtorName bare only matches a label equal to the
                        // lowercased form, which never happens. Report wrong label.
                        let _ = n;
                        self.emit(error::wrong_label(e.span, "<ctor>", decl_name));
                    } else {
                        self.emit(error::wrong_label(e.span, "<expr>", decl_name));
                    }
                }
                Arg::Spread(e) => {
                    spreads.push(e);
                }
            }
        }

        // Spreads: constructor update — type as the result type.
        for s in &spreads {
            self.check_expr(s, &proto.return_type);
        }

        // Missing labels (spreads cover missing fields for shape ctors).
        let allow_missing = !spreads.is_empty();
        for (i, label) in proto.labels.iter().enumerate() {
            if let Some(val) = provided.get(label) {
                // Bidirectional check so expected `List<VNode>` element-checks
                // children (R-JSX String→Text lift via try_string_as_vnode_child).
                self.check_expr(val, &proto.param_types[i]);
                // Pin Decoder element type from a shape/ctor `of:` argument
                // (`decode.shape(of: Row, …) : Decoder<Row>`).
                if label == "of" {
                    let found = self.synth_expr(val);
                    if let Type::Named {
                        name: ret_name,
                        args: ret_args,
                        ..
                    } = self.prune(&proto.return_type)
                    {
                        if ret_name == "Decoder" && ret_args.len() == 1 {
                            if let Type::Function { ret, .. } = self.prune(&found) {
                                self.unify(val.span, &ret_args[0], &ret);
                            }
                        }
                    }
                }
            } else if !allow_missing {
                self.emit(error::missing_label(span, label, decl_name));
            }
        }

        proto.return_type.clone()
    }

    fn synth_lambda(&mut self, params: &[ast::LambdaParam], body: &Expr) -> Type {
        // §4.6 / §7.2: `return` and `?` never escape a lambda.
        let saved_return = self.return_ty.take();
        let saved_prop = self.prop_err.take();
        let saved_async = self.in_async;
        self.in_async = false;

        self.push_scope();
        let mut pts = Vec::new();
        for p in params {
            let ty = if let Some(ann) = &p.annotation {
                self.resolve_type(ann, RestContext::Flow)
            } else {
                self.unifier.fresh_var()
            };
            if self.env.would_shadow_module(&p.name.name) {
                self.emit(Diagnostic {
                    code: Code::E0300,
                    span: p.name.span,
                    message: format!(
                        "cannot bind `{}`: name is bound to an imported module",
                        p.name.name
                    ),
                    hint: None,
                });
            }
            self.record_binding(p.name.span, &p.name.name, &ty);
            self.define_value_at(
                p.name.name.clone(),
                p.name.span,
                ValueBinding {
                    ty: ty.clone(),
                    protocol: None,
                    generics: vec![],
                    overload_index: 0,
                },
            );
            pts.push(ty);
        }
        let ret = self.synth_expr(body);
        // R-NO-PROP: lambda as Function value must not return a pure proposition.
        self.reject_proposition_return(body.span, &ret);
        self.pop_scope();

        self.return_ty = saved_return;
        self.prop_err = saved_prop;
        self.in_async = saved_async;

        Type::Function {
            params: pts,
            ret: Box::new(ret),
        }
    }

    /// Function / test body: statement block. Paths use `return`/`panic`.
    /// `produce` is illegal here (`produce_stack` empty).
    fn synth_block(&mut self, block: &Block) -> Type {
        self.synth_block_inner(block, /*expression_block*/ false).0
    }

    /// Value-region expression block `{ … }` (match-arm braces, standalone
    /// value blocks, **value-`if`/`else` arms**). R-PRODUCE: a value leaves the
    /// region **only** via `produce e`. Statement-`if`/`else` braces are not
    /// value regions (see [`Self::synth_control_block`]).
    fn synth_expr_block(&mut self, block: &Block) -> Type {
        self.synth_block_inner(block, /*push_produce_frame*/ true).0
    }

    /// Control-flow block body (statement-`if`/`else` braces). Does **not**
    /// install a produce frame — `produce` targets the enclosing value region
    /// (B1 / transparent statement-if). Same item walk as a function body.
    ///
    /// Returns `(block_type, residual_path_facts)` where residual facts hold
    /// if control falls through the end of the block (stacked early-exit `if`s).
    fn synth_control_block(
        &mut self,
        block: &Block,
    ) -> (Type, HashMap<PathKey, PathFact>) {
        self.synth_block_inner(block, /*push_produce_frame*/ false)
    }

    /// Like [`Self::synth_expr_block`] but also returns fall-through residual
    /// path facts (for statement-`if` residual join).
    fn synth_expr_block_with_residual(
        &mut self,
        block: &Block,
    ) -> (Type, HashMap<PathKey, PathFact>) {
        self.synth_block_inner(block, /*push_produce_frame*/ true)
    }

    fn synth_block_inner(
        &mut self,
        block: &Block,
        push_produce_frame: bool,
    ) -> (Type, HashMap<PathKey, PathFact>) {
        // Value regions push a frame. Function bodies and statement-if braces do not.
        if push_produce_frame {
            self.produce_stack.push(ProduceFrame {
                expected: self.unifier.fresh_var(),
                used: false,
            });
        }

        self.push_scope();
        let mut last: Option<Type> = None;
        // Residual path-fact frames from early-exit / one-sided statement `if`s.
        // Active for subsequent items; merged into the block's fall-through residual.
        let mut residual_frames: usize = 0;
        let n = block.items.len();
        for (i, item) in block.items.iter().enumerate() {
            match item {
                BlockItem::Let(l) => {
                    let ty = if let Some(ann) = &l.annotation {
                        let expected = self.resolve_type(ann, RestContext::Flow);
                        self.check_let_lhs(&l.lhs, &expected);
                        self.bind_let_lhs(&l.lhs, &expected);
                        self.check_expr(&l.value, &expected);
                        expected
                    } else {
                        let found = self.synth_expr(&l.value);
                        self.bind_let_lhs(&l.lhs, &found);
                        found
                    };
                    // R-FLOW-DEAD: track `let x = <const tree>` (typed brands).
                    if let LetLhs::Name(n) = &l.lhs {
                        self.note_const_from_expr_ty(&n.name, &l.value, Some(&ty));
                    }
                    let _ = ty;
                    if i + 1 == n {
                        last = None;
                    }
                }
                BlockItem::Expr(e) => {
                    // Statement position: incomplete early-exit `if` is legal
                    // (R-IF-TOTAL-VALUE / R-FMT-EARLY-RETURN). Nested under let
                    // RHS / return / etc. still goes through `synth_expr` →
                    // value position.
                    let t = match &e.kind {
                        ExprKind::If(ifx) => {
                            let (ty, residual) =
                                self.synth_if_with_residual(ifx, /*as_value*/ false);
                            if !residual.is_empty() {
                                self.path_facts.push(residual);
                                residual_frames += 1;
                            }
                            ty
                        }
                        _ => self.synth_expr(e),
                    };
                    if i + 1 == n {
                        last = Some(t);
                    }
                }
            }
        }
        // Merge residual frames for parent (e.g. after `if` when this is a then/else arm).
        let mut block_residual = HashMap::new();
        if residual_frames > 0 {
            let start = self.path_facts.len().saturating_sub(residual_frames);
            for frame in &self.path_facts[start..] {
                flow::merge_facts(&mut block_residual, frame.clone());
            }
            for _ in 0..residual_frames {
                self.path_facts.pop();
            }
        }
        self.pop_scope();

        let ty = if push_produce_frame {
            // Value region: every path must `produce` (or `return`/`panic` where
            // legal). Incomplete `if (c) { produce e }` alone does not cover the
            // false path — same always-exits analysis as function bodies.
            let body_ty = self.prune(&last.unwrap_or(Type::Never));
            if !crate::ast::block_always_exits(block) {
                if !matches!(body_ty, Type::Never) {
                    self.emit(error::produce_issue(
                        block.span,
                        "expression block `{ … }` must use `produce` to yield a value"
                            .into(),
                        Some(
                            "write `produce <expr>` on value paths; bare last expressions are not block results. Function bodies use `return` instead"
                                .into(),
                        ),
                    ));
                } else {
                    self.emit(error::produce_issue(
                        block.span,
                        "expression block `{ … }` must `produce` on every path"
                            .into(),
                        Some(
                            "an `if` without `else` only covers the true path — add `else { produce … }` or a following `produce`"
                                .into(),
                        ),
                    ));
                }
            }
            let frame = self
                .produce_stack
                .pop()
                .expect("expression block pushed a produce frame");
            if frame.used {
                self.prune(&frame.expected)
            } else {
                // Only `return` / `panic` (or empty) paths — no block value.
                Type::Never
            }
        } else {
            // Function body or transparent statement-if body.
            last.unwrap_or(Type::Never)
        };
        // No fall-through residual when the block always exits.
        let residual = if crate::ast::block_always_exits(block) {
            HashMap::new()
        } else {
            block_residual
        };
        (ty, residual)
    }

    fn bind_let_lhs(&mut self, lhs: &LetLhs, ty: &Type) {
        match lhs {
            LetLhs::Name(n) => {
                if self.env.would_shadow_module(&n.name) {
                    self.emit(Diagnostic {
                        code: Code::E0300,
                        span: n.span,
                        message: format!(
                            "cannot bind `{}`: name is bound to an imported module",
                            n.name
                        ),
                        hint: None,
                    });
                }
                self.record_binding(n.span, &n.name, ty);
                self.define_value_at(
                    n.name.clone(),
                    n.span,
                    ValueBinding {
                        ty: ty.clone(),
                        protocol: None,
                        generics: vec![],
                        overload_index: 0,
                    },
                );
            }
            LetLhs::Record(rp) => {
                let ty = self.expand(ty);
                let ty = self.prune(&ty);
                if let Type::Record(fields) = &ty {
                    for fp in &rp.fields {
                        match fp {
                            RecordFieldPattern::Pun(n) => {
                                if let Some((_, ft)) = fields.iter().find(|(f, _)| f == &n.name) {
                                    self.record_binding(n.span, &n.name, ft);
                                    self.define_value_at(
                                        n.name.clone(),
                                        n.span,
                                        ValueBinding {
                                            ty: ft.clone(),
                                            protocol: None,
                                            generics: vec![],
                                            overload_index: 0,
                                        },
                                    );
                                } else {
                                    self.emit(error::unknown_field(n.span, &ty, &n.name));
                                }
                            }
                            RecordFieldPattern::Named { name, pattern } => {
                                if let Some((_, ft)) = fields.iter().find(|(f, _)| f == &name.name)
                                {
                                    self.bind_pattern(pattern, ft);
                                } else {
                                    self.emit(error::unknown_field(name.span, &ty, &name.name));
                                }
                            }
                        }
                    }
                } else {
                    self.emit(error::field_on_non_record(rp.span, &ty));
                }
            }
            LetLhs::Ctor(cp) => {
                // Single-ctor shape destructure.
                self.bind_ctor_pattern(cp, ty);
            }
        }
    }

    fn check_let_lhs(&mut self, lhs: &LetLhs, _ty: &Type) {
        // §4.5: only name, record, and single-constructor shape are irrefutable.
        match lhs {
            LetLhs::Name(_) => {}
            LetLhs::Record(_) => {}
            LetLhs::Ctor(cp) => {
                if !self.is_single_shape_ctor_name(&cp.ctor.name) {
                    self.emit(Diagnostic {
                        code: Code::E0401,
                        span: cp.span,
                        message: format!(
                            "refutable pattern `{}` is not legal in `let` — use `match`",
                            cp.ctor.name
                        ),
                        hint: Some(
                            "only record patterns and single-constructor shape patterns are irrefutable (§4.5)"
                                .into(),
                        ),
                    });
                }
            }
        }
    }

    fn is_single_shape_ctor_name(&self, name: &str) -> bool {
        let Some(ctor) = self.env.lookup_ctor(name) else {
            return false;
        };
        if !matches!(ctor.kind, CtorBindingKind::Shape(_)) {
            return false;
        }
        // Single-constructor type?
        if let Some(adt) = self
            .adts
            .get(&(ctor.home_module.clone(), ctor.type_name.clone()))
        {
            return adt.ctors.len() == 1;
        }
        false
    }

    fn bind_pattern(&mut self, pat: &Pattern, ty: &Type) {
        match &pat.kind {
            PatternKind::Wildcard => {}
            PatternKind::Binding(name) => {
                // PatternKind::Binding carries a bare String; the pattern span is the name.
                self.record_binding(pat.span, name, ty);
                self.define_value_at(
                    name.clone(),
                    pat.span,
                    ValueBinding {
                        ty: ty.clone(),
                        protocol: None,
                        generics: vec![],
                        overload_index: 0,
                    },
                );
            }
            PatternKind::Literal(lit) => {
                let lit_ty = match lit {
                    PatternLit::Int(_) => Type::Int,
                    PatternLit::Str(_) => Type::String,
                    PatternLit::Bool(_) => Type::Bool,
                    PatternLit::Void => Type::Void,
                };
                self.unify(pat.span, ty, &lit_ty);
            }
            PatternKind::Ctor(cp) => self.bind_ctor_pattern(cp, ty),
            PatternKind::Record(rp) => {
                let ty = self.expand(ty);
                let ty = self.prune(&ty);
                if let Type::Record(fields) = &ty {
                    for fp in &rp.fields {
                        match fp {
                            RecordFieldPattern::Pun(n) => {
                                if let Some((_, ft)) = fields.iter().find(|(f, _)| f == &n.name) {
                                    self.record_binding(n.span, &n.name, ft);
                                    self.define_value_at(
                                        n.name.clone(),
                                        n.span,
                                        ValueBinding {
                                            ty: ft.clone(),
                                            protocol: None,
                                            generics: vec![],
                                            overload_index: 0,
                                        },
                                    );
                                }
                            }
                            RecordFieldPattern::Named { name, pattern } => {
                                if let Some((_, ft)) = fields.iter().find(|(f, _)| f == &name.name)
                                {
                                    self.bind_pattern(pattern, ft);
                                }
                            }
                        }
                    }
                }
            }
            PatternKind::List(lp) => {
                let elem = match self.prune(ty) {
                    Type::Named { name, args, .. } if name == "List" && args.len() == 1 => {
                        args[0].clone()
                    }
                    _ => self.unifier.fresh_var(),
                };
                for e in &lp.elements {
                    self.bind_pattern(e, &elem);
                }
                if let Some(rest) = &lp.rest {
                    match rest {
                        ListRest::Binding(n) => {
                            let list_ty = Type::list(elem);
                            self.record_binding(n.span, &n.name, &list_ty);
                            self.define_value_at(
                                n.name.clone(),
                                n.span,
                                ValueBinding {
                                    ty: list_ty,
                                    protocol: None,
                                    generics: vec![],
                                    overload_index: 0,
                                },
                            );
                        }
                        ListRest::Wildcard(_) => {}
                    }
                }
            }
            PatternKind::As { inner, name } => {
                self.bind_pattern(inner, ty);
                self.record_binding(name.span, &name.name, ty);
                self.define_value_at(
                    name.name.clone(),
                    name.span,
                    ValueBinding {
                        ty: ty.clone(),
                        protocol: None,
                        generics: vec![],
                        overload_index: 0,
                    },
                );
            }
            PatternKind::Or(alts) => {
                // R-OR-PATTERN: each alternative binds against the scrutinee;
                // all alts must introduce the same names with unifiable types.
                // Bindings are defined once in the arm body env.
                self.bind_or_pattern(pat.span, alts, ty);
            }
        }
    }

    /// Bind an or-pattern: check each alternative in isolation, require the
    /// same binding names across alts, unify types, then install once.
    fn bind_or_pattern(&mut self, span: Span, alts: &[Pattern], ty: &Type) {
        debug_assert!(alts.len() >= 2, "Or patterns always have len >= 2");
        let _ = span;

        // Collect (name → type) maps per alternative without polluting the
        // arm body env until consistency is established. Names come from the
        // pattern AST; types from the temporary env after binding each alt.
        let mut alt_bindings: Vec<Vec<(String, Type, Span)>> = Vec::with_capacity(alts.len());
        for alt in alts {
            self.push_scope();
            self.bind_pattern(alt, ty);
            let mut name_spans: Vec<(String, Span)> = Vec::new();
            collect_pattern_binding_spans(alt, &mut name_spans);
            // Dedup while preserving first span (same name twice in one alt is
            // E0417 from define_value_at during bind_pattern).
            let mut seen = HashSet::new();
            let mut names: Vec<(String, Type, Span)> = Vec::new();
            for (name, name_span) in name_spans {
                if !seen.insert(name.clone()) {
                    continue;
                }
                let binding_ty = self
                    .env
                    .lookup_value(&name)
                    .map(|b| self.prune(&b.ty))
                    .unwrap_or_else(|| self.unifier.fresh_var());
                names.push((name, binding_ty, name_span));
            }
            names.sort_by(|a, b| a.0.cmp(&b.0));
            self.pop_scope();
            alt_bindings.push(names);
        }

        let first = &alt_bindings[0];
        let first_names: Vec<&str> = first.iter().map(|(n, _, _)| n.as_str()).collect();

        for (i, alt_names) in alt_bindings.iter().enumerate().skip(1) {
            let other: Vec<&str> = alt_names.iter().map(|(n, _, _)| n.as_str()).collect();
            if other != first_names {
                let left = if first_names.is_empty() {
                    "(none)".into()
                } else {
                    first_names.join(", ")
                };
                let right = if other.is_empty() {
                    "(none)".into()
                } else {
                    other.join(", ")
                };
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span: alts[i].span,
                    message: format!(
                        "or-pattern alternatives must bind the same names; \
                         first alternative binds `{left}`, this one binds `{right}`"
                    ),
                    hint: Some(
                        "each alternative of `p | q` must introduce the same set of \
                         bindings with the same names (R-OR-PATTERN)"
                            .into(),
                    ),
                });
                // Still install first-alt bindings so the body has something.
                break;
            }
            // Unify types for each shared name.
            for ((_, t1, _), (_, t2, s2)) in first.iter().zip(alt_names.iter()) {
                self.unify(*s2, t1, t2);
            }
        }

        // Install the first alternative's bindings into the arm body env.
        // Re-record type-at for IDE hover on the first alt's binding sites.
        for (name, binding_ty, name_span) in first {
            let binding_ty = self.prune(binding_ty);
            self.record_binding(*name_span, name, &binding_ty);
            self.define_value_at(
                name.clone(),
                *name_span,
                ValueBinding {
                    ty: binding_ty,
                    protocol: None,
                    generics: vec![],
                    overload_index: 0,
                },
            );
        }
    }

    fn bind_ctor_pattern(&mut self, cp: &ast::CtorPattern, ty: &Type) {
        let ctor = self.env.lookup_ctor(&cp.ctor.name).cloned();
        let Some(ctor) = ctor else {
            self.emit(error::unbound(cp.ctor.span, "constructor", &cp.ctor.name));
            return;
        };

        // Instantiate once so payload/field types share the same fresh vars as
        // the result type. Re-instantiating per sub-binding left binders as free
        // vars (E0311 on `Err(e) => e.message`).
        match &ctor.kind {
            CtorBindingKind::Nullary => {
                let result = if ctor.generics.is_empty() {
                    ctor.result.clone()
                } else {
                    ty::instantiate(&ctor.generics, &ctor.result, &mut self.unifier)
                };
                self.unify_pattern_scrutinee_with_ctor(cp.span, ty, &result, &cp.ctor.name);
            }
            CtorBindingKind::Payload(p) => {
                let (payload, result) = if ctor.generics.is_empty() {
                    (p.clone(), ctor.result.clone())
                } else {
                    let inst = ty::instantiate(
                        &ctor.generics,
                        &Type::Function {
                            params: vec![p.clone()],
                            ret: Box::new(ctor.result.clone()),
                        },
                        &mut self.unifier,
                    );
                    match inst {
                        Type::Function { params, ret } if !params.is_empty() => {
                            (params[0].clone(), *ret)
                        }
                        _ => (p.clone(), ctor.result.clone()),
                    }
                };
                self.unify_pattern_scrutinee_with_ctor(cp.span, ty, &result, &cp.ctor.name);
                // Pick up substitutions from unifying with the scrutinee.
                let payload = self.prune(&payload);
                if let Some(CtorPatternArg::Bare(sub)) = cp.args.first() {
                    self.bind_pattern(sub, &payload);
                }
            }
            CtorBindingKind::Shape(fields) => {
                // Build Function-like scheme: result type + field types under one
                // instantiation so field binders match the scrutinee's type args.
                let (fields, result) = if ctor.generics.is_empty() {
                    (fields.clone(), ctor.result.clone())
                } else {
                    let field_params: Vec<Type> = fields.iter().map(|f| f.ty.clone()).collect();
                    let inst = ty::instantiate(
                        &ctor.generics,
                        &Type::Function {
                            params: field_params,
                            ret: Box::new(ctor.result.clone()),
                        },
                        &mut self.unifier,
                    );
                    match inst {
                        Type::Function { params, ret } => {
                            let fs: Vec<ShapeField> = fields
                                .iter()
                                .zip(params.iter())
                                .map(|(f, t)| ShapeField {
                                    name: f.name.clone(),
                                    ty: t.clone(),
                                    private: f.private,
                                })
                                .collect();
                            (fs, *ret)
                        }
                        _ => (fields.clone(), ctor.result.clone()),
                    }
                };
                self.unify_pattern_scrutinee_with_ctor(cp.span, ty, &result, &cp.ctor.name);
                for arg in &cp.args {
                    match arg {
                        CtorPatternArg::Named { name, pattern } => {
                            if let Some(f) = fields.iter().find(|f| f.name == name.name) {
                                if f.private && !self.can_see_private_fields(&ctor.home_module) {
                                    self.emit(error::e0634_private_field(
                                        name.span,
                                        &ctor.type_name,
                                        &name.name,
                                    ));
                                } else {
                                    let ft = self.prune(&f.ty);
                                    self.bind_pattern(pattern, &ft);
                                }
                            } else {
                                self.emit(error::unknown_field(name.span, ty, &name.name));
                            }
                        }
                        CtorPatternArg::Bare(sub) => {
                            // Pun: binding name = field name.
                            if let PatternKind::Binding(n) = &sub.kind {
                                if let Some(f) = fields.iter().find(|f| f.name == *n) {
                                    if f.private && !self.can_see_private_fields(&ctor.home_module)
                                    {
                                        self.emit(error::e0634_private_field(
                                            sub.span,
                                            &ctor.type_name,
                                            n,
                                        ));
                                    } else {
                                        let ft = self.prune(&f.ty);
                                        self.bind_pattern(sub, &ft);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Whether this `if` / `else if` chain ends with a final `else { … }` block.
    fn if_has_final_else(ifx: &ast::IfExpr) -> bool {
        match &ifx.else_ {
            None => false,
            Some(ElseBranch::Block(_)) => true,
            Some(ElseBranch::If(inner)) => Self::if_has_final_else(inner),
        }
    }

    /// Type an `if` expression (value position discards residual facts).
    fn synth_if(&mut self, ifx: &ast::IfExpr, as_value: bool) -> Type {
        self.synth_if_with_residual(ifx, as_value).0
    }

    /// Type an `if` and return path facts that hold on fall-through after it.
    ///
    /// - `as_value == true` (R-IF-TOTAL-VALUE): used as a value (let RHS,
    ///   `return`/`produce` operand, call arg, bare match arm, …). The chain
    ///   **must** end with `else`; incomplete `if` is a type error (false has
    ///   no value — never bind `undefined`). Residual is always empty.
    /// - `as_value == false` (statement / R-FMT-EARLY-RETURN): block item.
    ///   `if (c) { … }` without else is allowed only when then always exits
    ///   (`return` / `produce` / `panic`); typed `Never`, false falls through
    ///   with `on_false` residual facts for subsequent statements.
    fn synth_if_with_residual(
        &mut self,
        ifx: &ast::IfExpr,
        as_value: bool,
    ) -> (Type, HashMap<PathKey, PathFact>) {
        // R-TOBOOL: condition uses home `toBool` (not only language Bool).
        let ct = self.synth_expr(&ifx.cond);
        let ct = self.prune(&self.expand(&ct));
        self.require_to_bool(ifx.cond.span, &ct);
        self.reject_dead_condition(&ifx.cond);
        let cond_facts = self.cond_facts(&ifx.cond);
        // B1: value-`if` arms are value regions (own produce frame). Statement-`if`
        // braces are transparent — `produce` targets the enclosing value region.
        let (then_ty, then_residual) = self.with_path_facts(cond_facts.on_true.clone(), |me| {
            if as_value {
                me.synth_expr_block_with_residual(&ifx.then)
            } else {
                me.synth_control_block(&ifx.then)
            }
        });

        if as_value && !Self::if_has_final_else(ifx) {
            self.emit(Diagnostic {
                code: Code::E0401,
                span: ifx.then.span,
                message: "`if` used as a value must have an `else` branch".into(),
                hint: Some(
                    "add `else { … }` with the same type as the then branch, use `cond ? then : else`, or write a statement-form early-exit `if` (result not bound)"
                        .into(),
                ),
            });
            // Still walk any `else if` tail so nested diagnostics surface.
            if let Some(ElseBranch::If(inner)) = &ifx.else_ {
                let _ = self.with_path_facts(cond_facts.on_false, |me| me.synth_if(inner, true));
            }
            return (Type::Never, HashMap::new());
        }

        match &ifx.else_ {
            None => {
                // Statement early-exit only (`as_value` is false here).
                let then_exits = crate::ast::block_always_exits(&ifx.then);
                let then_ty = self.prune(&then_ty);
                if !then_exits && !matches!(then_ty, Type::Never) {
                    self.emit(Diagnostic {
                        code: Code::E0401,
                        span: ifx.then.span,
                        message:
                            "`if` without `else` is not allowed unless the then branch always exits (`return` / `produce` / `panic`)"
                                .into(),
                        hint: Some(
                            "add `else { … }` with the same type as the then branch, or exit with `return`/`produce`/`panic` in then"
                                .into(),
                        ),
                    });
                    (then_ty, HashMap::new())
                } else if then_exits {
                    // False path falls through with complementary condition facts.
                    let residual = if as_value {
                        HashMap::new()
                    } else {
                        flow::residual_after_stmt_if(
                            true,
                            false,
                            cond_facts.on_true,
                            cond_facts.on_false,
                            HashMap::new(),
                            HashMap::new(),
                        )
                    };
                    (Type::Never, residual)
                } else {
                    (then_ty, HashMap::new())
                }
            }
            Some(ElseBranch::Block(b)) => {
                let (else_ty, else_residual) =
                    self.with_path_facts(cond_facts.on_false.clone(), |me| {
                        if as_value {
                            me.synth_expr_block_with_residual(b)
                        } else {
                            me.synth_control_block(b)
                        }
                    });
                self.unify(b.span, &then_ty, &else_ty);
                let ty = self.prune(&then_ty);
                let residual = if as_value {
                    HashMap::new()
                } else {
                    let then_exits = crate::ast::block_always_exits(&ifx.then);
                    let else_exits = crate::ast::block_always_exits(b);
                    flow::residual_after_stmt_if(
                        then_exits,
                        else_exits,
                        cond_facts.on_true,
                        cond_facts.on_false,
                        then_residual,
                        else_residual,
                    )
                };
                (ty, residual)
            }
            Some(ElseBranch::If(inner)) => {
                let (else_ty, else_residual) =
                    self.with_path_facts(cond_facts.on_false.clone(), |me| {
                        me.synth_if_with_residual(inner, as_value)
                    });
                self.unify(ifx.cond.span, &then_ty, &else_ty);
                let ty = self.prune(&then_ty);
                let residual = if as_value {
                    HashMap::new()
                } else {
                    let then_exits = crate::ast::block_always_exits(&ifx.then);
                    // Nested `else if` chain always exits only when every arm does
                    // (requires a final `else`).
                    let else_exits = crate::ast::if_both_arms_always_exit(inner);
                    flow::residual_after_stmt_if(
                        then_exits,
                        else_exits,
                        cond_facts.on_true,
                        cond_facts.on_false,
                        then_residual,
                        else_residual,
                    )
                };
                (ty, residual)
            }
        }
    }

    fn synth_match(&mut self, scrutinee: &Expr, arms: &[MatchArm]) -> Type {
        self.match_common(scrutinee, arms, None)
    }

    fn check_match(&mut self, scrutinee: &Expr, arms: &[MatchArm], expected: &Type) {
        let _ = self.match_common(scrutinee, arms, Some(expected));
    }

    /// Shared match checking. When `expected` is set, each arm body is checked
    /// against it (residual catch-alls and ctor intro see the target type).
    fn match_common(
        &mut self,
        scrutinee: &Expr,
        arms: &[MatchArm],
        expected: Option<&Type>,
    ) -> Type {
        let scrut_ty = self.synth_expr(scrutinee);
        let mut result: Option<Type> = None;

        // Redundant-arm + exhaustiveness over unguarded patterns (§4.5).
        // Collect diagnostics first so we don't hold ExhaustCtx borrows across emit.
        let mut exhaust_diags: Vec<Diagnostic> = Vec::new();
        {
            let ctx = ExhaustCtx {
                home: &self.home,
                unifier: &self.unifier,
                abstracts: &self.abstracts,
                adts: &self.adts,
            };
            let mut prior_unguarded: Vec<&Pattern> = Vec::new();
            for arm in arms {
                if arm.guard.is_none() {
                    if !exhaust::is_useful(&scrut_ty, &prior_unguarded, &arm.pattern, &ctx) {
                        exhaust_diags.push(error::redundant_match_arm(arm.pattern.span));
                    }
                    prior_unguarded.push(&arm.pattern);
                }
            }
            let unguarded = exhaust::unguarded_patterns(arms);
            match exhaust::check_exhaustive(&scrut_ty, &unguarded, &ctx) {
                ExhaustResult::Exhaustive => {}
                ExhaustResult::Missing(missing) => {
                    exhaust_diags.push(error::non_exhaustive_match(scrutinee.span, &missing));
                }
            }
        }
        for d in exhaust_diags {
            self.emit(d);
        }

        // R-MATCH-MULTI-ARM: ban matches with fewer than two *cases*
        // (or-pattern alternatives count separately).
        if match_case_count(arms) < 2 {
            self.emit(error::single_arm_match(scrutinee.span));
        }

        // R-MATCH-IDENTITY: ban `match x | None => None | Some(s) => Some(s)`.
        if !arms.is_empty() && arms.iter().all(arm_is_identity) {
            self.emit(error::identity_match(scrutinee.span));
        }

        let scrut_path =
            flow::expr_path(scrutinee, &self.path_facts, &self.const_values);
        let scrut_ty_pruned = self.prune(&self.expand(&scrut_ty));
        let scrut_const =
            flow::eval_const(scrutinee, &self.path_facts, &self.const_values);

        // R-FLOW-DEAD: impossible arm when scrutinee is a known constant (E0806).
        // Distinct from E0802 (arm covered by earlier patterns).
        if let Some(cv) = &scrut_const {
            for arm in arms {
                if flow::pattern_matches_const(&arm.pattern, cv) == Some(false) {
                    self.emit(error::impossible_match_arm(
                        arm.pattern.span,
                        &cv.display(),
                    ));
                }
            }
        }

        self.match_depth += 1;
        // R-MATCH-RESIDUAL: each arm binds against constructors still uncovered
        // by prior *unguarded* arms (guards do not eliminate constructors).
        let mut prior_unguarded_for_bind: Vec<&Pattern> = Vec::new();
        for arm in arms {
            // Singleton residual: ban catch-all — force the remaining ctor by name.
            if exhaust::is_catch_all(&arm.pattern) {
                let residual = {
                    let ctx = ExhaustCtx {
                        home: &self.home,
                        unifier: &self.unifier,
                        abstracts: &self.abstracts,
                        adts: &self.adts,
                    };
                    let scrut = self.prune(&self.expand(&scrut_ty));
                    exhaust::residual_adt_ctors(&scrut, &prior_unguarded_for_bind, &ctx)
                };
                if let Some(res) = residual {
                    if res.remaining.len() == 1 {
                        self.emit(error::singleton_residual_catchall(
                            arm.pattern.span,
                            &res.remaining[0],
                        ));
                    }
                }
            }
            self.push_scope();
            let arm_pat_ty =
                self.match_arm_pattern_ty(&scrut_ty, &prior_unguarded_for_bind, &arm.pattern);
            self.bind_pattern(&arm.pattern, &arm_pat_ty);
            // Pattern binds from const scrutinee (e.g. Some(x) when scrut is Some(5)).
            if let Some(cv) = &scrut_const {
                self.note_const_binds(flow::pattern_const_binds(&arm.pattern, cv));
            }

            let arm_facts = if let Some(path) = &scrut_path {
                flow::facts_from_match_pattern(
                    path,
                    &arm.pattern,
                    &scrut_ty_pruned,
                    &self.adts,
                    scrut_const.as_ref(),
                )
            } else {
                HashMap::new()
            };

            // Body under pattern facts; guard checked with those facts, then
            // guard-true facts refine the body further.
            let body_ty = self.with_path_facts(arm_facts, |me| {
                let guard_true = if let Some(g) = &arm.guard {
                    me.reject_dead_condition(g);
                    let gf = me.cond_facts(g);
                    me.check_expr(g, &Type::Bool);
                    gf.on_true
                } else {
                    HashMap::new()
                };
                me.with_path_facts(guard_true, |me2| {
                    if let Some(exp) = expected {
                        match &arm.body.kind {
                            ExprKind::Block(b) => {
                                // Value block: produce must match expected.
                                let t = me2.synth_expr_block(b);
                                me2.expect(arm.body.span, exp, &t);
                                me2.prune(exp)
                            }
                            _ => {
                                me2.check_expr(&arm.body, exp);
                                me2.prune(exp)
                            }
                        }
                    } else {
                        match &arm.body.kind {
                            ExprKind::Block(b) => me2.synth_expr_block(b),
                            _ => me2.synth_expr(&arm.body),
                        }
                    }
                })
            });

            match &result {
                None => result = Some(body_ty),
                Some(prev) => {
                    result = Some(self.join_match_arm_types(arm.body.span, prev, &body_ty));
                }
            }
            if arm.guard.is_none() {
                prior_unguarded_for_bind.push(&arm.pattern);
            }
            self.pop_scope();
        }
        self.match_depth -= 1;
        if let Some(exp) = expected {
            self.prune(exp)
        } else {
            result.unwrap_or(Type::Never)
        }
    }

    /// Join match-arm result types: residual ctor-sets widen to a common parent
    /// or to the larger residual; otherwise unify.
    fn join_match_arm_types(&mut self, span: Span, left: &Type, right: &Type) -> Type {
        let l = self.prune(left);
        let r = self.prune(right);
        if super::env::type_shape_eq(&l, &r) {
            return l;
        }
        // residual ≤ parent (or smaller residual ≤ larger residual / parent)
        if self.is_adt_subset_of(&l, &r) {
            return r;
        }
        if self.is_adt_subset_of(&r, &l) {
            return l;
        }
        // Two residuals of the same parent → union of tags (still a residual).
        if let (Some(vl), Some(vr)) = (self.ctor_set_view(&l), self.ctor_set_view(&r)) {
            if vl.parent_module == vr.parent_module
                && vl.parent_name == vr.parent_name
                && vl.args.len() == vr.args.len()
            {
                let mut tags = vl.ctors.clone();
                for c in &vr.ctors {
                    if !tags.iter().any(|t| t == c) {
                        tags.push(c.clone());
                    }
                }
                // Unify type args.
                let mut args = vl.args.clone();
                for (a, b) in args.iter_mut().zip(vr.args.iter()) {
                    self.unify(span, a, b);
                    *a = self.prune(a);
                }
                return Type::ctor_set(vl.parent_module, vl.parent_name, tags, args);
            }
        }
        self.unify(span, &l, &r);
        self.prune(&l)
    }

    fn synth_binary(&mut self, span: Span, op: BinaryOp, lhs: &Expr, rhs: &Expr) -> Type {
        match op {
            // Overload protocol: + - * / % == != < <= > >= (R-OP-OVERLOAD).
            BinaryOp::Add
            | BinaryOp::Sub
            | BinaryOp::Mul
            | BinaryOp::Div
            | BinaryOp::Rem
            | BinaryOp::Eq
            | BinaryOp::Ne
            | BinaryOp::Lt
            | BinaryOp::Le
            | BinaryOp::Gt
            | BinaryOp::Ge => {
                let lt = self.synth_expr(lhs);
                let rt = self.synth_expr(rhs);
                let lt = self.prune(&self.expand(&lt));
                let rt = self.prune(&self.expand(&rt));
                // R-FLOW-REFINE: proven-zero divisor is always Err(DivisionByZero).
                if matches!(op, BinaryOp::Div | BinaryOp::Rem)
                    && flow::divisor_status(rhs, &self.path_facts, &self.const_values)
                        == flow::DivisorStatus::Zero
                {
                    self.emit(error::div_by_proven_zero(span));
                }
                if let Some(ty) = self.resolve_binary_arith(span, op, lhs, rhs, &lt, &rt) {
                    return ty;
                }
                let method = arith_overload::binary_method(op).unwrap_or("?");
                let surface = match op {
                    BinaryOp::Ne => "!=",
                    BinaryOp::Eq => "==",
                    BinaryOp::Lt => "<",
                    BinaryOp::Le => "<=",
                    BinaryOp::Gt => ">",
                    BinaryOp::Ge => ">=",
                    BinaryOp::Add => "+",
                    BinaryOp::Sub => "-",
                    BinaryOp::Mul => "*",
                    BinaryOp::Div => "/",
                    BinaryOp::Rem => "%",
                    _ => method,
                };
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "no `{method}` overload for `{surface}` on `{}` and `{}`",
                        type_display_key(&lt),
                        type_display_key(&rt)
                    ),
                    hint: Some(
                        "export the operator method from Home(left) or Home(right) (R-OP-OVERLOAD)"
                            .into(),
                    ),
                });
                // Eq/order failures still often want Bool for fewer cascades.
                if matches!(
                    op,
                    BinaryOp::Eq
                        | BinaryOp::Ne
                        | BinaryOp::Lt
                        | BinaryOp::Le
                        | BinaryOp::Gt
                        | BinaryOp::Ge
                ) {
                    Type::Bool
                } else {
                    self.unifier.fresh_var()
                }
            }
            BinaryOp::And | BinaryOp::Or => {
                // R-TOBOOL: a && b ⟹ toBool(a) && toBool(b) (short-circuit preserved).
                let lt = self.synth_expr(lhs);
                let rt = self.synth_expr(rhs);
                let lt = self.prune(&self.expand(&lt));
                let rt = self.prune(&self.expand(&rt));
                self.require_to_bool(lhs.span, &lt);
                self.require_to_bool(rhs.span, &rt);
                Type::Bool
            }
            BinaryOp::Coalesce => {
                // a ?? b : a is Option<T>, b is T → T
                let lt = self.synth_expr(lhs);
                let lt = self.prune(&lt);
                match lt {
                    Type::Named { name, args, .. } if name == "Option" && args.len() == 1 => {
                        let t = args[0].clone();
                        self.check_expr(rhs, &t);
                        t
                    }
                    other => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span: lhs.span,
                            message: format!("`??` requires `Option<_>`, found `{other}`"),
                            hint: None,
                        });
                        self.synth_expr(rhs)
                    }
                }
            }
        }
    }

    fn synth_unary(&mut self, span: Span, op: UnaryOp, operand: &Expr) -> Type {
        match op {
            UnaryOp::Not => {
                // R-TOBOOL: !a ⟹ !toBool(of: a)
                let t = self.synth_expr(operand);
                let t = self.prune(&self.expand(&t));
                self.require_to_bool(operand.span, &t);
                Type::Bool
            }
            UnaryOp::Neg => {
                // Literal shapes (`-42`, `-1.5`) stay bare numbers so they
                // participate in fixed-width literal coercion and annotations.
                if matches!(&operand.kind, ExprKind::Int(_) | ExprKind::Float(_)) {
                    let t = self.synth_expr(operand);
                    let t = self.prune(&self.expand(&t));
                    return match t {
                        Type::Int => Type::Int,
                        Type::Float => Type::Float,
                        Type::Var(_) => {
                            self.expect(operand.span, &Type::Int, &t);
                            Type::Int
                        }
                        other => {
                            self.emit(error::type_mismatch(operand.span, &Type::Int, &other));
                            Type::Int
                        }
                    };
                }
                // Non-literal: resolve `neg(of: T)` by type (R-ARITH-OVERLOAD).
                let t = self.synth_expr(operand);
                let mut t = self.prune(&self.expand(&t));
                if matches!(t, Type::Var(_)) {
                    self.expect(operand.span, &Type::Int, &t);
                    t = Type::Int;
                }
                let method = arith_overload::unary_neg_method();
                let mut matches: Vec<(ArithOpTarget, Type)> = Vec::new();
                if let Some(home) = arith_overload::unary_search_home(&t, &self.home) {
                    self.collect_arith_matches(
                        method,
                        &[t.clone()],
                        &home,
                        /*invert*/ false,
                        &mut matches,
                    );
                }
                if matches.is_empty() {
                    for io in arith_overload::intrinsic_op_overloads() {
                        if io.method != method || io.right.is_some() {
                            continue;
                        }
                        if self.types_compatible(&io.left, &t) {
                            matches.push((
                                ArithOpTarget {
                                    module_path: io.home.into(),
                                    method: method.into(),
                                    overload_index: 0,
                                    local: io.home == self.home,
                                    invert: false,
                                },
                                io.ret.clone(),
                            ));
                        }
                    }
                }
                match matches.len() {
                    1 => {
                        let (target, ret) = matches.pop().unwrap();
                        if let Type::Named { name, args, .. } = self.prune(&ret) {
                            if name == "Result" && !args.is_empty() {
                                if let Some(domain) = ArithDomain::from_type(&args[0]) {
                                    self.arith_domains.insert(span.start, domain);
                                }
                            }
                        }
                        self.arith_op_targets.insert((span.start, span.end), target);
                        ret
                    }
                    0 => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span,
                            message: format!("no `neg` overload for `{}`", type_display_key(&t)),
                            hint: Some(
                                "export `function neg(of: T): …` from Home(T) (R-ARITH-OVERLOAD)"
                                    .into(),
                            ),
                        });
                        self.arith_result_at(span, Type::Int)
                    }
                    _ => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span,
                            message: format!("ambiguous `neg` for `{}`", type_display_key(&t)),
                            hint: None,
                        });
                        self.unifier.fresh_var()
                    }
                }
            }
        }
    }

    fn synth_pipe(&mut self, span: Span, op: ast::PipeOp, subject: &Expr, stage: &Expr) -> Type {
        let subject_ty = self.synth_expr(subject);
        match op {
            ast::PipeOp::Pipe => self.apply_pipe(span, &subject_ty, stage),
            ast::PipeOp::OptPipe => {
                // subject : Option<T>; stage runs under Some.
                let subject_ty = self.prune(&subject_ty);
                match subject_ty {
                    Type::Named { name, args, .. } if name == "Option" && args.len() == 1 => {
                        let inner = args[0].clone();
                        let out = self.apply_pipe(span, &inner, stage);
                        let out = self.prune(&out);
                        // Flatten if stage returns Option.
                        match out {
                            Type::Named {
                                name: n, args: a, ..
                            } if n == "Option" && a.len() == 1 => Type::option(a[0].clone()),
                            other => Type::option(other),
                        }
                    }
                    other => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span: subject.span,
                            message: format!("`|?>` requires `Option<_>`, found `{other}`"),
                            hint: None,
                        });
                        self.unifier.fresh_var()
                    }
                }
            }
        }
    }

    fn apply_pipe(&mut self, span: Span, subject_ty: &Type, stage: &Expr) -> Type {
        // Stage must be a call or a function name.
        match &stage.kind {
            ExprKind::Call { callee, args } => {
                let (callee_ty, protocol) = self.resolve_callee(callee);
                if let Some(proto) = protocol {
                    let proto = self.instantiate_protocol(&proto);
                    // Re-instantiate generics if needed — protocol already instantiated in resolve.
                    // Pipe fills first label.
                    if proto.labels.is_empty() {
                        self.emit(Diagnostic {
                            code: Code::E0711,
                            span,
                            message: "pipe stage function has no parameters".into(),
                            hint: None,
                        });
                        return self.unifier.fresh_var();
                    }
                    // Check subject against first param.
                    self.expect(span, &proto.param_types[0], subject_ty);
                    // Remaining args as labeled call without first label.
                    let rest_labels: HashSet<String> =
                        proto.labels.iter().skip(1).cloned().collect();
                    let mut provided: HashMap<String, &Expr> = HashMap::new();
                    let mut seen = HashSet::new();
                    for arg in args {
                        match arg {
                            Arg::Labeled { label, value } => {
                                if !seen.insert(label.name.clone()) {
                                    self.emit(error::duplicate_label(label.span, &label.name));
                                    continue;
                                }
                                if label.name == proto.labels[0] {
                                    self.emit(Diagnostic {
                                        code: Code::E0713,
                                        span: label.span,
                                        message: format!(
                                            "label `{}` is filled by the pipe",
                                            label.name
                                        ),
                                        hint: None,
                                    });
                                    continue;
                                }
                                if !rest_labels.contains(&label.name) {
                                    self.emit(error::extra_label(
                                        label.span,
                                        &label.name,
                                        "function",
                                    ));
                                    continue;
                                }
                                provided.insert(label.name.clone(), value);
                            }
                            Arg::Bare(e) => {
                                if let ExprKind::Var(n) = &e.kind {
                                    if !seen.insert(n.clone()) {
                                        self.emit(error::duplicate_label(e.span, n));
                                        continue;
                                    }
                                    if !rest_labels.contains(n) {
                                        self.emit(error::extra_label(e.span, n, "function"));
                                        continue;
                                    }
                                    provided.insert(n.clone(), e);
                                } else {
                                    self.emit(error::wrong_label(e.span, "<expr>", "function"));
                                }
                            }
                            Arg::Spread(e) => {
                                self.emit(Diagnostic {
                                    code: Code::E0711,
                                    span: e.span,
                                    message: "spread is not valid in a pipe stage".into(),
                                    hint: None,
                                });
                            }
                        }
                    }
                    for (i, label) in proto.labels.iter().enumerate().skip(1) {
                        if let Some(val) = provided.get(label) {
                            self.check_expr(val, &proto.param_types[i]);
                        } else {
                            self.emit(error::missing_label(span, label, "function"));
                        }
                    }
                    // Record protocol for fmt (full declaration order).
                    self.protocols.insert(stage.span.start, proto.clone());
                    return proto.return_type;
                }
                // Positional: stage is f(args…) with subject prepended.
                let callee_ty = self.prune(&callee_ty);
                match callee_ty {
                    Type::Function { params, ret } => {
                        if params.is_empty() {
                            self.emit(Diagnostic {
                                code: Code::E0401,
                                span,
                                message: "pipe stage function has no parameters".into(),
                                hint: None,
                            });
                            return *ret;
                        }
                        self.expect(span, &params[0], subject_ty);
                        let mut bare = Vec::new();
                        for arg in args {
                            if let Arg::Bare(e) = arg {
                                bare.push(e);
                            }
                        }
                        for (e, p) in bare.iter().zip(params.iter().skip(1)) {
                            self.check_expr(e, p);
                        }
                        *ret
                    }
                    other => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span,
                            message: format!("pipe stage is not a function: `{other}`"),
                            hint: None,
                        });
                        self.unifier.fresh_var()
                    }
                }
            }
            ExprKind::Var(_) | ExprKind::Field { .. } | ExprKind::CtorName(_) => {
                // Bare function name: call with subject as sole/first arg.
                let (callee_ty, protocol) = self.resolve_callee(stage);
                if let Some(proto) = protocol {
                    let proto = self.instantiate_protocol(&proto);
                    if proto.param_types.is_empty() {
                        self.emit(Diagnostic {
                            code: Code::E0711,
                            span,
                            message: "pipe stage function has no parameters".into(),
                            hint: None,
                        });
                        return self.unifier.fresh_var();
                    }
                    self.expect(span, &proto.param_types[0], subject_ty);
                    for label in proto.labels.iter().skip(1) {
                        self.emit(error::missing_label(span, label, "function"));
                    }
                    self.protocols.insert(stage.span.start, proto.clone());
                    return proto.return_type;
                }
                let callee_ty = self.prune(&callee_ty);
                match callee_ty {
                    Type::Function { params, ret } => {
                        if let Some(p0) = params.first() {
                            self.expect(span, p0, subject_ty);
                        }
                        *ret
                    }
                    other => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span,
                            message: format!("pipe stage is not a function: `{other}`"),
                            hint: None,
                        });
                        self.unifier.fresh_var()
                    }
                }
            }
            _ => {
                self.emit(Diagnostic {
                    code: Code::E0015,
                    span: stage.span,
                    message: "invalid pipeline stage".into(),
                    hint: None,
                });
                self.unifier.fresh_var()
            }
        }
    }

    fn synth_propagate(&mut self, span: Span, inner: &Expr) -> Type {
        // §7.2 / R-TRY: `try e` requires Result and a prop_err context (Result/AsyncResult return).
        if self.prop_err.is_none() {
            self.emit(error::question_outside_result(
                span,
                "`try` requires an enclosing function that returns `Result<_, E>` or `AsyncResult<_, E>`",
            ));
        }
        let t = self.synth_expr(inner);
        let t = self.prune(&t);
        match t {
            Type::Named { name, args, .. } if name == "Result" && args.len() == 2 => {
                if let Some(err) = self.prop_err.clone() {
                    if self
                        .unifier
                        .unify(&err, &args[1], &self.home, &self.abstracts)
                        .is_err()
                    {
                        let e = self.prune(&err);
                        let f = self.prune(&args[1]);
                        self.emit(error::question_outside_result(
                            span,
                            &format!(
                                "`try` error type mismatch: enclosing function expects `Err` of `{e}`, found `{f}`"
                            ),
                        ));
                    }
                }
                args[0].clone()
            }
            other => {
                self.emit(error::question_outside_result(
                    span,
                    &format!("`try` requires `Result<_, _>`, found `{other}`"),
                ));
                self.unifier.fresh_var()
            }
        }
    }

    fn synth_await(&mut self, span: Span, inner: &Expr) -> Type {
        // §8.2: await t requires AsyncResult<T, E> → Result<T, E>; only inside async.
        if !self.in_async {
            self.emit(Diagnostic {
                code: Code::E0401,
                span,
                message: "`await` is only legal inside an `async function`".into(),
                hint: Some(
                    "mark the enclosing function `async` and return `AsyncResult<_, _>` (§8.2)".into(),
                ),
            });
        }
        let t = self.synth_expr(inner);
        let t = self.prune(&t);
        match t {
            Type::Named { name, args, .. } if name == "AsyncResult" && args.len() == 2 => {
                Type::result(args[0].clone(), args[1].clone())
            }
            other => {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!("`await` requires `AsyncResult<_, _>`, found `{other}`"),
                    hint: None,
                });
                self.unifier.fresh_var()
            }
        }
    }

    fn synth_record(&mut self, span: Span, items: &[RecordItem]) -> Type {
        // Empty `{}` is never a record (only empty Dict with annotation).
        if items.is_empty() {
            self.emit(Diagnostic {
                code: Code::E0401,
                span,
                message: "empty `{}` is not a record; only empty Dict is allowed".into(),
                hint: Some("write `let d: Dict<K, V> = {}` or `dict.from(entries: [])`".into()),
            });
            return Type::Record(vec![]);
        }
        let mut fields: Vec<(String, Type)> = Vec::new();
        let mut seen = HashSet::new();
        let mut spread_ty: Option<Type> = None;
        for item in items {
            match item {
                RecordItem::Field { name, value } => {
                    if !seen.insert(name.name.clone()) {
                        self.emit(error::duplicate_label(name.span, &name.name));
                    }
                    let t = self.synth_expr(value);
                    fields.push((name.name.clone(), t));
                }
                RecordItem::Spread(e) => {
                    let t = self.synth_expr(e);
                    let t = self.prune(&self.expand(&t));
                    if let Type::Record(fs) = &t {
                        for (n, ft) in fs {
                            if !seen.contains(n) {
                                fields.push((n.clone(), ft.clone()));
                                seen.insert(n.clone());
                            }
                        }
                        spread_ty = Some(t);
                    } else {
                        self.emit(error::field_on_non_record(e.span, &t));
                    }
                }
            }
        }
        let _ = span;
        let _ = spread_ty;
        Type::Record(fields)
    }

    /// Untyped expression-key braces → **Record** (R-DICT-LITERAL).
    /// `Dict` only when checked against an expected `Dict` type.
    fn synth_dict_lit(&mut self, span: Span, entries: &[ast::DictLitEntry]) -> Type {
        if entries.is_empty() {
            self.emit(Diagnostic {
                code: Code::E0401,
                span,
                message: "empty `{}` needs a type annotation".into(),
                hint: Some("write `let d: Dict<K, V> = {}` or `dict.from(entries: [])`".into()),
            });
            return Type::Record(vec![]);
        }
        if let Some(fields) = self.try_synth_dict_lit_as_record(span, entries) {
            return Type::Record(fields);
        }
        self.emit(Diagnostic {
            code: Code::E0401,
            span,
            message: "record map keys must be compile-time literals (string, int, or bool)".into(),
            hint: Some(
                "use literal keys for a record, or annotate as `Dict<K, V>` for dynamic keys"
                    .into(),
            ),
        });
        for e in entries {
            let _ = self.synth_expr(&e.key);
            let _ = self.synth_expr(&e.value);
        }
        Type::Record(vec![])
    }

    /// Every key is a Str / Int / Bool literal → record fields (name = key spelling).
    fn try_synth_dict_lit_as_record(
        &mut self,
        span: Span,
        entries: &[ast::DictLitEntry],
    ) -> Option<Vec<(String, Type)>> {
        let _ = span;
        let mut fields: Vec<(String, Type)> = Vec::new();
        let mut seen = HashSet::new();
        for e in entries {
            let Some(name) = literal_key_field_name(&e.key) else {
                return None;
            };
            if !seen.insert(name.clone()) {
                self.emit(error::duplicate_label(e.key.span, &name));
            }
            let t = self.synth_expr(&e.value);
            fields.push((name, t));
        }
        Some(fields)
    }

    fn check_dict_lit_as_record(
        &mut self,
        span: Span,
        entries: &[ast::DictLitEntry],
        expected: &[(String, Type)],
    ) {
        let exp_map: HashMap<&str, &Type> = expected.iter().map(|(n, t)| (n.as_str(), t)).collect();
        let mut seen = HashSet::new();
        for e in entries {
            let Some(name) = literal_key_field_name(&e.key) else {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span: e.key.span,
                    message: "record map keys must be compile-time literals (string, int, or bool)"
                        .into(),
                    hint: Some("use a literal key, or annotate the whole map as `Dict<…>`".into()),
                });
                let _ = self.synth_expr(&e.value);
                continue;
            };
            seen.insert(name.clone());
            if let Some(et) = exp_map.get(name.as_str()) {
                self.check_expr(&e.value, et);
            } else {
                self.emit(error::unknown_field(
                    e.key.span,
                    &Type::Record(expected.to_vec()),
                    &name,
                ));
                let _ = self.synth_expr(&e.value);
            }
        }
        for (n, _) in expected {
            if !seen.contains(n) {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!("missing field `{n}` in record literal"),
                    hint: None,
                });
            }
        }
    }

    fn check_record_literal(
        &mut self,
        span: Span,
        items: &[RecordItem],
        expected: &[(String, Type)],
    ) {
        if expected.is_empty() {
            self.emit(Diagnostic {
                code: Code::E0401,
                span,
                message: "empty record type is not allowed".into(),
                hint: Some("use a non-empty record, or `Dict<K, V>` for an empty map".into()),
            });
            return;
        }
        let exp_map: HashMap<&str, &Type> = expected.iter().map(|(n, t)| (n.as_str(), t)).collect();
        let mut seen = HashSet::new();
        for item in items {
            match item {
                RecordItem::Field { name, value } => {
                    seen.insert(name.name.clone());
                    if let Some(et) = exp_map.get(name.name.as_str()) {
                        self.check_expr(value, et);
                    } else {
                        self.emit(error::unknown_field(
                            name.span,
                            &Type::Record(expected.to_vec()),
                            &name.name,
                        ));
                    }
                }
                RecordItem::Spread(e) => {
                    self.check_expr(e, &Type::Record(expected.to_vec()));
                    for (n, _) in expected {
                        seen.insert(n.clone());
                    }
                }
            }
        }
        for (n, _) in expected {
            if !seen.contains(n) {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!("missing field `{n}` in record literal"),
                    hint: None,
                });
            }
        }
    }

    fn synth_list(&mut self, span: Span, elems: &[Expr]) -> Type {
        if elems.is_empty() {
            // Empty list needs context; synthesize List<?T>.
            return Type::list(self.unifier.fresh_var());
        }
        let first = self.synth_expr(&elems[0]);
        for e in elems.iter().skip(1) {
            let t = self.synth_expr(e);
            self.unify(e.span, &first, &t);
        }
        if matches!(self.prune(&first), Type::Record(_)) {
            self.emit(error::e0632_record_rest(span));
        }
        Type::list(first)
    }

    fn synth_template(&mut self, t: &ast::Template) -> Type {
        // §2.3 / R-TEMPLATE-TOSTRING: untagged → String when each hole type T
        // has `toString(of: T): String` in T's home module; tagged → tag fn.
        if let Some(tag) = &t.tag {
            return self.synth_tagged_template(tag, t);
        }
        for (hole, _) in &t.rest {
            let ht = self.synth_expr(hole);
            let ht = self.prune(&self.expand(&ht));
            // Unsolved vars / Never: no value to display (or not yet known).
            if matches!(ht, Type::Var(_) | Type::Never) {
                continue;
            }
            match self.resolve_template_to_string(&ht) {
                Some(target) => {
                    self.template_to_strings.insert(hole.span.start, target);
                }
                None => self.emit(error::template_hole_type(hole.span, &ht)),
            }
        }
        Type::String
    }

    /// Record `toBool` for an operand of `!` / `&&` / `||` / `if` / `?:`, or emit an error.
    fn require_to_bool(&mut self, span: Span, ty: &Type) {
        let ty = self.prune(&self.expand(ty));
        if matches!(ty, Type::Var(_) | Type::Never) {
            // Soft-default free vars toward Bool for boolean contexts.
            if matches!(ty, Type::Var(_)) {
                self.expect(span, &Type::Bool, &ty);
                self.to_bool_targets.insert(
                    (span.start, span.end),
                    ToBoolTarget {
                        module_path: "std/ono/bool".into(),
                        local: false,
                        identity: true,
                        overload_index: 0,
                    },
                );
            }
            return;
        }
        match self.resolve_to_bool(span, &ty) {
            Some(target) => {
                self.to_bool_targets.insert((span.start, span.end), target);
            }
            None => {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "no `toBool(of: {ty}): Bool` in the home module of `{ty}`"
                    ),
                    hint: Some(
                        "export `function toBool(of: T): Bool` from the module that defines `T` (R-TOBOOL)"
                            .into(),
                    ),
                });
            }
        }
    }

    /// Resolve `toBool(of: ty): Bool` on Home(ty) via type-directed overload search.
    fn resolve_to_bool(&mut self, span: Span, ty: &Type) -> Option<ToBoolTarget> {
        let companion = to_string::companion_module(ty, &self.home)?;
        let local = companion == self.home;
        let mut matches: Vec<ToBoolTarget> = Vec::new();

        if local {
            if let Some(vs) = self.env.lookup_values("toBool") {
                let vs = vs.to_vec();
                to_bool::collect_to_bool_matches(
                    &vs,
                    ty,
                    &companion,
                    true,
                    &mut self.unifier,
                    &self.home,
                    &self.abstracts,
                    &mut matches,
                );
            }
        }

        let overloads: Option<Vec<ValueBinding>> = self
            .env
            .module_by_path(&companion)
            .and_then(|m| m.export_overloads("toBool").map(|s| s.to_vec()))
            .or_else(|| {
                self.builtins
                    .get(&companion)
                    .and_then(|m| m.export_overloads("toBool").map(|s| s.to_vec()))
            });
        if let Some(vs) = overloads {
            to_bool::collect_to_bool_matches(
                &vs,
                ty,
                &companion,
                false,
                &mut self.unifier,
                &self.home,
                &self.abstracts,
                &mut matches,
            );
        }

        match matches.len() {
            1 => return matches.pop(),
            n if n > 1 => {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span,
                    message: format!(
                        "ambiguous `toBool` for `{ty}`: multiple matching overloads"
                    ),
                    hint: Some(
                        "define only one `toBool(of: T): Bool` for this type on its home module"
                            .into(),
                    ),
                });
                return matches.pop();
            }
            _ => {}
        }

        if to_bool::known_std_to_bool_identity(&companion) && self.types_compatible(&Type::Bool, ty)
        {
            return Some(ToBoolTarget {
                module_path: companion,
                local: false,
                identity: true,
                overload_index: 0,
            });
        }

        if to_bool::known_std_to_bool_module(&companion)
            && matches!(&ty, Type::Named { name, .. } if name == "Option")
        {
            return Some(ToBoolTarget {
                module_path: companion,
                local: false,
                identity: false,
                overload_index: 0,
            });
        }
        None
    }

    /// Resolve `toString(of: hole_ty): String` on Home(hole_ty) (overload-aware).
    fn resolve_template_to_string(&mut self, hole_ty: &Type) -> Option<TemplateToString> {
        let companion = to_string::companion_module(hole_ty, &self.home)?;
        let local = companion == self.home;
        let mut matches: Vec<TemplateToString> = Vec::new();

        if local {
            if let Some(vs) = self.env.lookup_values("toString") {
                let vs = vs.to_vec();
                to_string::collect_to_string_matches(
                    &vs,
                    hole_ty,
                    &companion,
                    true,
                    &mut self.unifier,
                    &self.home,
                    &self.abstracts,
                    &mut matches,
                );
            }
        }

        let overloads: Option<Vec<ValueBinding>> = self
            .env
            .module_by_path(&companion)
            .and_then(|m| m.export_overloads("toString").map(|s| s.to_vec()))
            .or_else(|| {
                self.builtins
                    .get(&companion)
                    .and_then(|m| m.export_overloads("toString").map(|s| s.to_vec()))
            });
        if let Some(vs) = overloads {
            to_string::collect_to_string_matches(
                &vs,
                hole_ty,
                &companion,
                false,
                &mut self.unifier,
                &self.home,
                &self.abstracts,
                &mut matches,
            );
        }

        match matches.len() {
            1 => return matches.pop(),
            n if n > 1 => return matches.pop(), // ambiguous rare; pick one
            _ => {}
        }

        // Language companions without import (intrinsic matrix).
        if let Some(expected) = to_string::known_std_to_string_param(&companion) {
            if self.types_compatible(&expected, hole_ty) {
                return Some(TemplateToString {
                    module_path: companion,
                    local: false,
                    overload_index: 0,
                });
            }
        }
        None
    }

    fn types_compatible(&mut self, left: &Type, right: &Type) -> bool {
        let saved_subst = self.unifier.subst_snapshot();
        let saved_next = self.unifier.next_var_snapshot();
        let ok = self
            .unifier
            .unify(left, right, &self.home, &self.abstracts)
            .is_ok();
        self.unifier.restore_snapshot(saved_subst, saved_next);
        ok
    }

    fn synth_tagged_template(&mut self, tag: &ast::TemplateTag, t: &ast::Template) -> Type {
        // Desugars to `parts |> tag(holes: [h…])` — first param List<String>,
        // labeled `holes:` List<H>, result R.
        let t_span = t.head.span;
        let (callee_ty, protocol) = match tag {
            ast::TemplateTag::Bare(n) => {
                if let Some(b) = self.env.lookup_value(&n.name).cloned() {
                    let ty = if b.generics.is_empty() {
                        b.ty.clone()
                    } else {
                        ty::instantiate(&b.generics, &b.ty, &mut self.unifier)
                    };
                    let proto = b.protocol.as_ref().map(|p| {
                        if b.generics.is_empty() {
                            p.clone()
                        } else {
                            self.instantiate_protocol_with(p, &b.generics)
                        }
                    });
                    (ty, proto)
                } else {
                    self.emit(error::unbound(n.span, "value", &n.name));
                    return Type::String;
                }
            }
            ast::TemplateTag::Qualified { module, name } => {
                let Some(mb) = self.env.lookup_module(&module.name).cloned() else {
                    self.emit(error::unbound(module.span, "module", &module.name));
                    return Type::String;
                };
                if let Some(b) = mb.export(&name.name).cloned() {
                    let ty = if b.generics.is_empty() {
                        b.ty.clone()
                    } else {
                        ty::instantiate(&b.generics, &b.ty, &mut self.unifier)
                    };
                    let proto = b.protocol.as_ref().map(|p| {
                        if b.generics.is_empty() {
                            p.clone()
                        } else {
                            self.instantiate_protocol_with(p, &b.generics)
                        }
                    });
                    (ty, proto)
                } else {
                    self.emit(error::unbound(name.span, "value", &name.name));
                    return Type::String;
                }
            }
        };

        if let Some(proto) = protocol {
            // First label receives parts (List<String>); holes: List<H>.
            if proto.labels.is_empty() {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span: t_span,
                    message: "template tag has no parameters".into(),
                    hint: Some(
                        "tag contract: first param `List<String>`, labeled `holes: List<H>` (§2.3)"
                            .into(),
                    ),
                });
                return proto.return_type;
            }
            self.expect(t_span, &proto.param_types[0], &Type::list(Type::String));
            let holes_idx = proto.labels.iter().position(|l| l == "holes");
            let hole_elem = if let Some(i) = holes_idx {
                match self.prune(&proto.param_types[i]) {
                    Type::Named { name, args, .. } if name == "List" && args.len() == 1 => {
                        args[0].clone()
                    }
                    other => {
                        self.emit(Diagnostic {
                            code: Code::E0401,
                            span: t_span,
                            message: format!(
                                "template tag `holes` parameter must be `List<_>`, found `{other}`"
                            ),
                            hint: None,
                        });
                        self.unifier.fresh_var()
                    }
                }
            } else {
                self.emit(Diagnostic {
                    code: Code::E0712,
                    span: t_span,
                    message: "template tag is missing a `holes` parameter".into(),
                    hint: Some(
                        "declare `function tag(parts: List<String>, holes: List<H>): R` (§2.3)"
                            .into(),
                    ),
                });
                self.unifier.fresh_var()
            };
            for (hole, _) in &t.rest {
                self.check_expr(hole, &hole_elem);
            }
            // Remaining required labels (besides first and holes) are missing at sugar site.
            for (i, label) in proto.labels.iter().enumerate() {
                if i == 0 || label == "holes" {
                    continue;
                }
                self.emit(error::missing_label(t_span, label, "template tag"));
            }
            return proto.return_type;
        }

        // Positional fallback: (List<String>, List<H>) => R
        let callee_ty = self.prune(&callee_ty);
        match callee_ty {
            Type::Function { params, ret } if params.len() >= 2 => {
                self.expect(t_span, &params[0], &Type::list(Type::String));
                let hole_elem = match self.prune(&params[1]) {
                    Type::Named { name, args, .. } if name == "List" && args.len() == 1 => {
                        args[0].clone()
                    }
                    _ => self.unifier.fresh_var(),
                };
                for (hole, _) in &t.rest {
                    self.check_expr(hole, &hole_elem);
                }
                *ret
            }
            other => {
                self.emit(Diagnostic {
                    code: Code::E0401,
                    span: t_span,
                    message: format!("template tag is not a function: `{other}`"),
                    hint: None,
                });
                Type::String
            }
        }
    }
}

/// Where a type expression appears for E0632.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RestContext {
    /// Flow: records legal.
    Flow,
    /// Rest positions that still ban bare records (legacy / storage-adjacent).
    /// Module-level private lets use [`Flow`]; public escape is sealed separately.
    Rest,
    /// Inside type declarations (R1): records banned except abstract RHS.
    TypeDeclRest,
}

/// Check a single module with the given builtins and optional pre-bound modules.
///
/// `shared_adts` / `shared_abstracts` carry definitions from already-checked
/// dependency modules so exhaustiveness and abstract expansion see imported
/// ADTs/abstracts by their home-module key.
pub fn check_one(
    home: String,
    module: &Module,
    builtins: &HashMap<String, ModuleBinding>,
    prebound: &[(String, ModuleBinding)],
) -> (
    Vec<Diagnostic>,
    CallProtocols,
    ModuleBinding,
    TypeInfo,
    AdtTable,
    FixedWidthLits,
    ArithDomains,
    TemplateToStrings,
    ArithOpTargets,
    ToBoolTargets,
    IndexTargets,
    EmptyDictLits,
    DictLitAsDict,
    PayloadUnwraps,
    super::VnodeStringCoercions,
) {
    let (
        diags,
        protocols,
        exports,
        type_info,
        adts,
        _abstracts,
        fixed_width_lits,
        arith_domains,
        template_to_strings,
        arith_op_targets,
        to_bool_targets,
        index_targets,
        empty_dict_lits,
        dict_lit_as_dict,
        payload_unwraps,
        vnode_string_coercions,
    ) = check_one_with_shared(
        home,
        module,
        builtins,
        prebound,
        &AdtTable::new(),
        &AbstractTable::new(),
    );
    (
        diags,
        protocols,
        exports,
        type_info,
        adts,
        fixed_width_lits,
        arith_domains,
        template_to_strings,
        arith_op_targets,
        to_bool_targets,
        index_targets,
        empty_dict_lits,
        dict_lit_as_dict,
        payload_unwraps,
        vnode_string_coercions,
    )
}

fn check_one_with_shared(
    home: String,
    module: &Module,
    builtins: &HashMap<String, ModuleBinding>,
    prebound: &[(String, ModuleBinding)],
    shared_adts: &AdtTable,
    shared_abstracts: &AbstractTable,
) -> (
    Vec<Diagnostic>,
    CallProtocols,
    ModuleBinding,
    TypeInfo,
    AdtTable,
    AbstractTable,
    FixedWidthLits,
    ArithDomains,
    TemplateToStrings,
    ArithOpTargets,
    ToBoolTargets,
    IndexTargets,
    EmptyDictLits,
    DictLitAsDict,
    PayloadUnwraps,
    super::VnodeStringCoercions,
) {
    let mut checker = Checker::new(home.clone(), builtins);
    // Seed with dependency definitions so `match` on imported ADTs is exhaustive
    // and abstract types from deps resolve by home key.
    for (k, v) in shared_adts {
        checker.adts.insert(k.clone(), v.clone());
    }
    for (k, v) in shared_abstracts {
        checker.abstracts.insert(k.clone(), v.clone());
    }
    for (alias, binding) in prebound {
        checker.install_user_module(alias.clone(), binding.clone());
    }
    checker.check_module(module);
    // R-RELEVANT: every named binding used ≥1 (`_` / `let _` exempt).
    super::relevant::check_module_relevant(module, &mut checker.diagnostics);
    let exports = collect_exports(module, &checker);
    let type_info = checker.finalize_type_info();
    (
        checker.diagnostics,
        checker.protocols,
        exports,
        type_info,
        checker.adts,
        checker.abstracts,
        checker.fixed_width_lits,
        checker.arith_domains,
        checker.template_to_strings,
        checker.arith_op_targets,
        checker.to_bool_targets,
        checker.index_targets,
        checker.empty_dict_lits,
        checker.dict_lit_as_dict,
        checker.payload_unwraps,
        checker.vnode_string_coercions,
    )
}

/// Check all modules in a graph (topological order).
pub fn check_graph(
    graph: &ModuleGraph,
) -> (
    Vec<Diagnostic>,
    HashMap<String, CallProtocols>,
    HashMap<String, TypeInfo>,
    HashMap<String, FixedWidthLits>,
    HashMap<String, ArithDomains>,
    HashMap<String, TemplateToStrings>,
    HashMap<String, ArithOpTargets>,
    HashMap<String, ToBoolTargets>,
    HashMap<String, IndexTargets>,
    HashMap<String, EmptyDictLits>,
    HashMap<String, DictLitAsDict>,
    HashMap<String, PayloadUnwraps>,
    HashMap<String, super::VnodeStringCoercions>,
    HashMap<(String, String), Vec<super::ShapeFieldInfo>>,
    HashMap<String, Vec<super::ModuleExportInfo>>,
) {
    let mut all_diags = graph.diagnostics.clone();
    let mut all_protocols = HashMap::new();
    let mut all_type_info = HashMap::new();
    let mut all_fixed_width = HashMap::new();
    let mut all_arith_domains = HashMap::new();
    let mut all_template_to_strings = HashMap::new();
    let mut all_arith_op_targets = HashMap::new();
    let mut all_to_bool_targets = HashMap::new();
    let mut all_index_targets = HashMap::new();
    let mut all_empty_dict_lits = HashMap::new();
    let mut all_dict_lit_as_dict = HashMap::new();
    let mut all_payload_unwraps = HashMap::new();
    let mut all_vnode_string_coercions = HashMap::new();
    let mut checked_exports: HashMap<String, ModuleBinding> = HashMap::new();
    // Shared across the graph: ADT/abstract tables keyed by (home_module, name).
    // Without this, a consumer matching an imported ADT only has local ctors and
    // exhaustiveness falls through to "foreign → catch-all only".
    let mut shared_adts: AdtTable = AdtTable::new();
    let mut shared_abstracts: AbstractTable = AbstractTable::new();

    // Only check modules that are not in a cycle residual — check all in order.
    let keys: Vec<String> = if graph.order.len() == graph.modules.len() {
        graph.order.clone()
    } else {
        graph.modules.keys().cloned().collect()
    };

    for key in keys {
        let Some(loaded) = graph.modules.get(&key) else {
            continue;
        };
        if !loaded.parse_diagnostics.is_empty() {
            continue; // dirty gate
        }
        // Pre-bind imports from already-checked user modules.
        let mut prebound = Vec::new();
        for imp in &loaded.module.imports {
            let path = &imp.path.value;
            // Same resolution as graph load / topo (`ono:list` → `std/ono/list`).
            let dep_key = modules::resolve_import_path(&key, path);
            if graph.builtins.contains_key(&dep_key) {
                continue;
            }
            if let Some(exports) = checked_exports.get(&dep_key) {
                if let Some(alias) = modules::import_binding_name(imp) {
                    prebound.push((alias, exports.clone()));
                } else {
                    // Named imports have no plain alias; install under the last
                    // path segment so `bind_imports` can resolve ctors/types.
                    let rest = path.split_once(':').map(|(_, r)| r).unwrap_or(path);
                    let alias = rest
                        .rsplit('/')
                        .next()
                        .unwrap_or(rest)
                        .trim_start_matches("./")
                        .trim_end_matches(".ono")
                        .to_string();
                    prebound.push((alias, exports.clone()));
                }
            }
        }
        let (
            diags,
            protocols,
            exports,
            type_info,
            adts,
            abstracts,
            fixed_width_lits,
            arith_domains,
            template_to_strings,
            arith_op_targets,
            to_bool_targets,
            index_targets,
            empty_dict_lits,
            dict_lit_as_dict,
            payload_unwraps,
            vnode_string_coercions,
        ) = check_one_with_shared(
            key.clone(),
            &loaded.module,
            &graph.builtins,
            &prebound,
            &shared_adts,
            &shared_abstracts,
        );
        // Merge this module's definitions for dependents.
        for (k, v) in adts {
            shared_adts.insert(k, v);
        }
        for (k, v) in abstracts {
            shared_abstracts.insert(k, v);
        }
        all_diags.extend(diags);
        all_protocols.insert(key.clone(), protocols);
        all_type_info.insert(key.clone(), type_info);
        all_fixed_width.insert(key.clone(), fixed_width_lits);
        all_arith_domains.insert(key.clone(), arith_domains);
        all_template_to_strings.insert(key.clone(), template_to_strings);
        all_arith_op_targets.insert(key.clone(), arith_op_targets);
        all_to_bool_targets.insert(key.clone(), to_bool_targets);
        all_index_targets.insert(key.clone(), index_targets);
        all_empty_dict_lits.insert(key.clone(), empty_dict_lits);
        all_dict_lit_as_dict.insert(key.clone(), dict_lit_as_dict);
        all_payload_unwraps.insert(key.clone(), payload_unwraps);
        all_vnode_string_coercions.insert(key.clone(), vnode_string_coercions);
        checked_exports.insert(key, exports);
    }

    let shape_fields = super::shape_fields_from_adts(&shared_adts);
    let mut module_exports: HashMap<String, Vec<super::ModuleExportInfo>> = HashMap::new();
    for (path, mb) in &graph.builtins {
        module_exports.insert(path.clone(), super::module_exports_from_binding(mb));
    }
    for (path, mb) in &checked_exports {
        module_exports.insert(path.clone(), super::module_exports_from_binding(mb));
    }
    (
        all_diags,
        all_protocols,
        all_type_info,
        all_fixed_width,
        all_arith_domains,
        all_template_to_strings,
        all_arith_op_targets,
        all_to_bool_targets,
        all_index_targets,
        all_empty_dict_lits,
        all_dict_lit_as_dict,
        all_payload_unwraps,
        all_vnode_string_coercions,
        shape_fields,
        module_exports,
    )
}

