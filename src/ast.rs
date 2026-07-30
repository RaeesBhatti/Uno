//! The Ono AST — one spanned schema shared by the parser (M2), formatter
//! (M3), type checker (M4–M5), and codegen (M6). Frozen in M1 so later
//! milestones have no schema churn; each node cites the spec section that
//! defines its surface form. Where the spec is silent the shape follows a
//! recorded ruling in DECISIONS.md.
//!
//! Name encoding convention: three leaf nodes — [`ExprKind::Var`],
//! [`ExprKind::CtorName`], [`PatternKind::Binding`] — carry a bare `String`
//! rather than a [`LowerName`]/[`UpperName`]. A bare `String` is used where
//! the enclosing node's span IS the name's span, so no second inner span
//! exists to disagree with it — with one exception from paren-group erasure
//! (R-M2-38): a parenthesized name such as `(name)` keeps the inner
//! `ExprKind` (e.g. `Var`) but the node's span covers the parentheses; the
//! group span is also recorded in the parser's `paren_group_spans` set.
//! Consumers that need the bare name's precise span (M4 name diagnostics)
//! must derive it (the identifier is unambiguous within the group: trim to
//! the name). The M2 parser enforces the §2.2 casing at these construction
//! sites just as it does for `LowerName`/`UpperName`.

use crate::diag::Span;

/// A spanned camelCase name. Casing is syntax (§2.2) and the lexer already
/// emits distinct `LowerIdent`/`UpperIdent` tokens, so the schema carries the
/// casing in the type: a field of this type can only hold a value/label/
/// module-alias name (law 1 — a mixed-up casing is unrepresentable). The
/// parser (M2) is the enforcing constructor site.
#[derive(Debug, Clone, PartialEq)]
pub struct LowerName {
    pub name: String,
    pub span: Span,
}

/// A spanned PascalCase name — types, constructors, generic parameters
/// (§2.2). Counterpart of [`LowerName`].
#[derive(Debug, Clone, PartialEq)]
pub struct UpperName {
    pub name: String,
    pub span: Span,
}

/// A quoted string literal with its span (import paths §11.1, extern module
/// names §12.2, test names §13.1).
#[derive(Debug, Clone, PartialEq)]
pub struct StringLit {
    pub value: String,
    pub span: Span,
}

/// §2.1 — one `///` line. The parser (M2) MOVES doc trivia onto the
/// declaration it precedes; the lexer's trivia table never retains attached
/// doc comments, so there is exactly one copy (ownership rule, DECISIONS.md).
#[derive(Debug, Clone, PartialEq)]
pub struct DocLine {
    pub text: String,
    pub span: Span,
}

// ═══════════════════════ module & declarations ═══════════════════════

/// §11.1 — one file = one module.
#[derive(Debug, Clone, PartialEq)]
pub struct Module {
    pub imports: Vec<Import>,
    pub decls: Vec<Decl>,
}

/// §11.1 — import forms.
#[derive(Debug, Clone, PartialEq)]
pub struct Import {
    pub span: Span,
    pub path: StringLit,
    pub kind: ImportKind,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ImportKind {
    /// `import "ono:list"` — binds `list` for qualified calls (§11.1).
    Plain,
    /// `import "ono:option" as opt` (§11.1) — binds a module name.
    Alias(LowerName),
    /// `import { type Account, Circle } from "file:./geo/shapes.ono"` (§11.1) — types
    /// marked `type`, constructors plain; never functions.
    Named(Vec<ImportItem>),
}

/// §11.1 — one item of a named import.
#[derive(Debug, Clone, PartialEq)]
pub enum ImportItem {
    Type(UpperName),
    Ctor(UpperName),
}

/// Module-level declarations. `export` and doc comments live on Function,
/// TypeAdt, TypeAbstract, and Let — §11.1: "export marks functions, types,
/// and module-level let bindings"; §2.1: doc attaches to the declaration
/// that follows. Extern blocks and tests take doc but not export.
#[derive(Debug, Clone, PartialEq)]
pub enum Decl {
    Function(FunctionDecl),
    TypeAdt(TypeAdtDecl),
    TypeAbstract(TypeAbstractDecl),
    /// Constructor subset of an existing ADT: `type C = { Get, Head } of HttpMethod`.
    /// May be declared outside the parent's home module (R-ADT-SUBSET).
    TypeSubset(TypeSubsetDecl),
    Let(LetDecl),
    Extern(ExternDecl),
    Test(TestDecl),
}

/// §5 — a declared function. Its parameter list denotes an anonymous record
/// type (§5.1); the labels are that record's fields.
#[derive(Debug, Clone, PartialEq)]
pub struct FunctionDecl {
    pub span: Span,
    pub export: bool,
    pub doc: Vec<DocLine>,
    /// §8.1 — `async function f(...): Task<T, E>`.
    pub is_async: bool,
    pub name: LowerName,
    /// §3.6 — `<T, U>`.
    pub generics: Vec<UpperName>,
    pub params: Vec<Param>,
    /// Optional: return types are inferable (§3.6, §7.2 — DECISIONS.md).
    pub return_type: Option<TypeExpr>,
    pub body: Block,
}

/// §5.1 — one labeled parameter. Annotations on declared functions are
/// required (DECISIONS.md), so `ty` is not optional here (contrast
/// `LambdaParam`).
#[derive(Debug, Clone, PartialEq)]
pub struct Param {
    pub span: Span,
    /// The label is API (§5.1).
    pub label: LowerName,
    pub ty: TypeExpr,
}

/// §3.3 — an ADT: `type Shape = Circle(radius: Float) | Rect(...)`.
#[derive(Debug, Clone, PartialEq)]
pub struct TypeAdtDecl {
    pub span: Span,
    pub export: bool,
    pub doc: Vec<DocLine>,
    pub name: UpperName,
    /// §3.6 — `<...>` is declared on `type` declarations too.
    pub generics: Vec<UpperName>,
    pub ctors: Vec<Ctor>,
}

/// §3.3 — one constructor.
#[derive(Debug, Clone, PartialEq)]
pub struct Ctor {
    pub span: Span,
    pub name: UpperName,
    pub kind: CtorKind,
}

#[derive(Debug, Clone, PartialEq)]
pub enum CtorKind {
    /// Shape form — one or more NAMED parameters: `Rect(w: Float, h: Float)`
    /// (§3.3). For single-constructor types these are the type's fields.
    Shape(Vec<CtorField>),
    /// Payload form — exactly one UNNAMED parameter: `Some(T)` (§3.3; legal
    /// only in multi-constructor types — checked in M4, and E0631 rejects the
    /// single-constructor unnamed payload).
    Payload(TypeExpr),
    /// Nullary — `Free`, `None` (§3.3).
    Nullary,
}

/// §3.3 — a named constructor parameter, `w: Float` or `private items: List<T>`.
#[derive(Debug, Clone, PartialEq)]
pub struct CtorField {
    pub span: Span,
    /// When true, only the defining module may construct with this field,
    /// read it via `.`, or bind it in a pattern (R-PRIVATE-FIELD).
    pub private: bool,
    pub name: LowerName,
    pub ty: TypeExpr,
}

/// Self-brand abstract type: `type Bytes = Bytes` or `type Decoder<T> = Decoder<T>`.
/// Equations to *other* types (`type UserId = Int`) are rejected (E0633 / R-NO-TYPE-EQ).
/// Holders use ADTs: `type UserId = UserId(val: Int)`.
#[derive(Debug, Clone, PartialEq)]
pub struct TypeAbstractDecl {
    pub span: Span,
    pub export: bool,
    pub doc: Vec<DocLine>,
    pub name: UpperName,
    pub generics: Vec<UpperName>,
    pub underlying: TypeExpr,
}

/// ADT constructor subset: `type CacheableHttp = { Get, Head } of HttpMethod`.
/// Shares representation with the parent ADT; subtyping is tag-set inclusion.
#[derive(Debug, Clone, PartialEq)]
pub struct TypeSubsetDecl {
    pub span: Span,
    pub export: bool,
    pub doc: Vec<DocLine>,
    pub name: UpperName,
    /// Visible constructor names from the parent ADT (non-empty).
    pub ctors: Vec<UpperName>,
    /// Parent ADT type expression (typically a bare name; args allowed for generics).
    pub parent: TypeExpr,
}

/// §4.1/§11.1 — a module-level `let`. The LHS is a single plain NAME, not a
/// pattern: destructuring is block-level only (DECISIONS.md ruling — keeps
/// export semantics trivial and makes export-of-a-destructure
/// unrepresentable). §3.4 shows an annotated module-level let
/// (`export let decoder: Decoder<UserId> = …`), so the annotation is here.
#[derive(Debug, Clone, PartialEq)]
pub struct LetDecl {
    pub span: Span,
    pub export: bool,
    pub doc: Vec<DocLine>,
    pub name: LowerName,
    pub annotation: Option<TypeExpr>,
    pub value: Expr,
}

/// §12.2 — an extern block: `extern "./dom-shim.js" { … }`.
#[derive(Debug, Clone, PartialEq)]
pub struct ExternDecl {
    pub span: Span,
    pub doc: Vec<DocLine>,
    /// The foreign module specifier.
    pub module: StringLit,
    pub fns: Vec<ExternFn>,
}

/// §12.2 — one extern signature, e.g. `function setText as shimSetText(...): Int`.
/// The return type is REQUIRED: an extern declaration is a trusted assertion
/// and must be written in full (DECISIONS.md).
#[derive(Debug, Clone, PartialEq)]
pub struct ExternFn {
    pub span: Span,
    pub doc: Vec<DocLine>,
    /// The foreign module's export name. `LowerName` is a recorded ruling
    /// (DECISIONS.md): foreign export names must be Ono-lexable camelCase;
    /// oddly-named exports (`DateTime`, `parse_iso`) are bound through the
    /// same one-line JS re-export shim §12.2 prescribes for default exports.
    pub foreign_name: LowerName,
    /// `as` rename — the Ono-side binding (§12.2).
    pub rename: Option<LowerName>,
    /// Type parameters (`function map<T, U>(…)`). Polymorphic externs are
    /// allowed so portable stdlib can live in `.ono` with a thin host shim
    /// (R-STD-ONO); runtime JS is untyped so params erase at emit.
    pub generics: Vec<UpperName>,
    pub params: Vec<Param>,
    pub return_type: TypeExpr,
}

/// §13.1 — `test "name" { … }`; body returns any success payload (same shapes
/// as main). `async` marks a Task-returning body.
/// Parsed and type-checked but never run (scope cut, DECISIONS.md).
#[derive(Debug, Clone, PartialEq)]
pub struct TestDecl {
    pub span: Span,
    pub doc: Vec<DocLine>,
    pub is_async: bool,
    pub name: StringLit,
    pub body: Block,
}

// ═══════════════════════════ type expressions ═══════════════════════════

#[derive(Debug, Clone, PartialEq)]
pub struct TypeExpr {
    pub span: Span,
    pub kind: TypeExprKind,
}

#[derive(Debug, Clone, PartialEq)]
pub enum TypeExprKind {
    /// `User`, `List<T>`, a generic parameter `T` (§3.3–§3.6).
    Named {
        name: UpperName,
        args: Vec<TypeExpr>,
    },
    /// Unit type keyword `void` (R-VOID) — empty success / no payload.
    Void,
    /// `{ x: Float, y: Float }` (§3.2). Legal in flow positions only — the
    /// rest-position ban (E0632) is a check, not a grammar restriction.
    Record(Vec<TypeFieldExpr>),
    /// `(String, Int) => String` — function types are positional and
    /// nameless (§5.2).
    Function {
        params: Vec<TypeExpr>,
        ret: Box<TypeExpr>,
    },
}

/// §3.2 — one record-type field.
#[derive(Debug, Clone, PartialEq)]
pub struct TypeFieldExpr {
    pub span: Span,
    pub name: LowerName,
    pub ty: TypeExpr,
}

// ══════════════════════════════ expressions ══════════════════════════════

#[derive(Debug, Clone, PartialEq)]
pub struct Expr {
    pub span: Span,
    pub kind: ExprKind,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ExprKind {
    /// §2.3/§3.1 — literals. Int is already range-checked by the lexer.
    Int(i64),
    Float(f64),
    Bool(bool),
    Str(String),
    /// Unit value `void` (R-VOID) — sole inhabitant of type `void`.
    Void,
    /// §2.3 — template literal.
    Template(Template),
    /// camelCase value reference (§4.1). A module name also appears here as
    /// the head of a dotted chain — §6.1: the head is classified by SCOPE
    /// (module → qualified call, else value), which is M4 resolution work.
    Var(String),
    /// PascalCase constructor reference (§3.3 — constructors are functions
    /// and may be used as values, §5.2). Also the callee of `Ok(x)`.
    CtorName(String),
    /// The ONE neutral postfix field-access node for all dotted surface
    /// syntax (§6.1): `user.name` and `list.map` are the same surface form;
    /// the M4 resolver classifies the head. No separate "qualified name"
    /// node exists.
    Field {
        base: Box<Expr>,
        name: LowerName,
    },
    /// §6.3 — `x?.f`, lifted field access with flattening.
    OptField {
        base: Box<Expr>,
        name: LowerName,
    },
    /// Dynamic index `base[index]` — desugars to `get` on Record / Dict
    /// (R-RECORD-INDEX). Result is typically `Option<_>`.
    Index {
        base: Box<Expr>,
        index: Box<Expr>,
    },
    /// §3.2 — record literal `{ x: 1.0, ...p }`. Fields and spreads only —
    /// no puns in record literals (DECISIONS.md; puns are call-site syntax).
    Record(Vec<RecordItem>),
    /// Dict literal `{ "a": 1, 2: true }` — **expression** keys (R-DICT-LITERAL).
    /// Distinct from records (`{ a: 1 }` uses identifier field names).
    /// Desugars to `dict.from(entries: [Entry(key:, value:), …])`.
    DictLit(Vec<DictLitEntry>),
    /// §2.3/§3.5 — list literal `[1, 2, 3]`.
    List(Vec<Expr>),
    /// §5.1 — a call. Arguments are the `Arg` enum: exactly one
    /// representation per surface form. Constructor spread
    /// `User(..u, active: false)` (§3.3) is an ordinary call whose argument
    /// list contains `Arg::Spread` — no separate constructor-call node.
    Call {
        callee: Box<Expr>,
        args: Vec<Arg>,
    },
    /// §4.6 — lambda. Parameters are positional; annotations optional
    /// (bidirectional checking usually supplies them, §3.6/§6.2).
    Lambda {
        params: Vec<LambdaParam>,
        body: Box<Expr>,
    },
    /// §4.2 — a block expression.
    Block(Block),
    /// §4.2 — `if`; an expression.
    If(IfExpr),
    /// §4.5 — `match` (braced `{ … }` or bar-form `| arm | arm`, R-MATCH-BARS).
    Match {
        scrutinee: Box<Expr>,
        arms: Vec<MatchArm>,
        style: MatchStyle,
    },
    /// §4.3 — binary operators (a closed set; no user operators, §16).
    Binary {
        op: BinaryOp,
        lhs: Box<Expr>,
        rhs: Box<Expr>,
    },
    /// §4.3 level 2 — prefix `!` and `-`.
    Unary {
        op: UnaryOp,
        operand: Box<Expr>,
    },
    /// §4.4 — `x |> f(…)` / `x |?> f(…)`; the piped value is the one
    /// sanctioned unlabeled flow. Left-associative, mixable (§4.3 level 10).
    Pipe {
        op: PipeOp,
        subject: Box<Expr>,
        stage: Box<Expr>,
    },
    /// §7.2 / R-TRY — prefix `try e`; unwraps `Result` or early-returns `Err`.
    /// Operand is a full expression (includes pipes), matching former postfix `?`.
    Propagate(Box<Expr>),
    /// Conditional expression `cond ? then : else` (R-TERNARY). Right-associative.
    /// `?` is only used for ternary now (R-TRY).
    Ternary {
        cond: Box<Expr>,
        then_branch: Box<Expr>,
        else_branch: Box<Expr>,
    },
    /// §8.2 — `await t`, prefix at level 2.
    Await(Box<Expr>),
    /// §4.6 — `return e`; early exit from the nearest enclosing `function`,
    /// type `Never`.
    Return(Box<Expr>),
    /// `produce e` — yield the value of the nearest `{ … }` expression block
    /// (R-PRODUCE). Type `Never`. Illegal outside expression blocks (function
    /// bodies use `return`; bare match arms are plain expressions).
    Produce(Box<Expr>),
    /// §7.4 — keyword expression-form, type `Never`.
    Panic(Box<Expr>),
    /// §10.3 — keyword expression-form; renders any value, returns String.
    Inspect(Box<Expr>),
}

/// §2.3 — a template in the alternating representation
/// `head (hole text)*`, which makes the desugaring invariant
/// `parts.len() == holes.len() + 1` structurally unbreakable (PLAN.md —
/// parallel parts/holes Vecs could disagree). `rest` is empty for a
/// hole-free template (`TemplateComplete`).
#[derive(Debug, Clone, PartialEq)]
pub struct Template {
    /// `None` = the built-in default tag (§2.3).
    pub tag: Option<TemplateTag>,
    pub head: TemplateText,
    pub rest: Vec<(Expr, TemplateText)>,
}

/// §2.3 — one literal template part (cooked text).
#[derive(Debug, Clone, PartialEq)]
pub struct TemplateText {
    pub value: String,
    pub span: Span,
}

/// §2.3 — a tag is a same-file function name or a module-qualified one,
/// adjacent to the backtick (adjacency is checked by the M2 parser via token
/// spans). Only these two shapes exist, so anything else is unrepresentable.
#[derive(Debug, Clone, PartialEq)]
pub enum TemplateTag {
    Bare(LowerName),
    Qualified { module: LowerName, name: LowerName },
}

/// §3.2 — one element of a record literal.
#[derive(Debug, Clone, PartialEq)]
pub enum RecordItem {
    /// `x: 1.0`.
    Field { name: LowerName, value: Expr },
    /// `...point` — spread update (§3.2).
    Spread(Expr),
}

/// One entry of a dict literal `{ key: value, … }` (expression key).
#[derive(Debug, Clone, PartialEq)]
pub struct DictLitEntry {
    pub key: Expr,
    pub value: Expr,
}

/// §5.1 — one written argument. Exactly ONE representation per surface form;
/// no boolean pun flag beside a (label, expr) pair — that would permit
/// pun=true with a non-matching expr (CLAUDE.md law 1).
#[derive(Debug, Clone, PartialEq)]
pub enum Arg {
    /// `url: "/api/users"` — a labeled field of the call's record (§5.1).
    Labeled { label: LowerName, value: Expr },
    /// A bare argument, NEUTRAL in the AST: §5.1 puns (`addEvens(first,
    /// second)`), payload-form constructor application (`Ok(names)`, §3.3),
    /// and positional calls of function-typed values (`f(1, 2)`, §5.2) are
    /// surface-identical; only the M4 checker (which sees the callee's
    /// declaration) classifies them — and owns E0711 for positional args to
    /// declared functions, so the form must parse.
    Bare(Expr),
    /// `..u` — constructor spread element (§3.3).
    Spread(Expr),
}

/// §4.6 — one positional lambda parameter, annotation optional (§6.2).
#[derive(Debug, Clone, PartialEq)]
pub struct LambdaParam {
    pub span: Span,
    pub name: LowerName,
    pub annotation: Option<TypeExpr>,
}

/// §4.2 — `if (c) { … } else { … }`; `else` takes a block or another `if`
/// (else-if chains), and nothing else — `else 5` is unrepresentable
/// (DECISIONS.md).
#[derive(Debug, Clone, PartialEq)]
pub struct IfExpr {
    pub cond: Box<Expr>,
    pub then: Block,
    pub else_: Option<ElseBranch>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ElseBranch {
    Block(Block),
    If(Box<IfExpr>),
}

/// §4.5 — surface form of a `match` body (R-MATCH-BARS).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum MatchStyle {
    /// `match scrutinee { arm, … }`
    #[default]
    Braced,
    /// `match scrutinee | arm | arm | …` (leading `|` before each arm).
    Bars,
}

/// §4.5 — one match arm. The guard is ARM-level (`Pro(seats) if seats > 10`),
/// not part of the pattern grammar; guarded arms never count toward
/// exhaustiveness.
#[derive(Debug, Clone, PartialEq)]
pub struct MatchArm {
    pub span: Span,
    pub pattern: Pattern,
    pub guard: Option<Expr>,
    pub body: Expr,
}

/// §4.3 — the closed binary-operator set.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BinaryOp {
    Add,
    Sub,
    Mul,
    Div,
    Rem,
    Lt,
    Le,
    Gt,
    Ge,
    Eq,
    Ne,
    And,
    Or,
    /// `??` — right-associative (§4.3 level 9, §6.3).
    Coalesce,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnaryOp {
    /// `!` — Bool only (§4.3).
    Not,
    /// prefix `-` (never line-leading: `-` is a continuation token, §2.4).
    Neg,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PipeOp {
    /// `|>` (§4.4).
    Pipe,
    /// `|?>` — runs its stage only under `Some`, with the flattening law
    /// (§4.4).
    OptPipe,
}

// ═══════════════════════════════ blocks ═══════════════════════════════

/// §4.2 — a block evaluates to its final expression.
#[derive(Debug, Clone, PartialEq)]
pub struct Block {
    pub span: Span,
    pub items: Vec<BlockItem>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum BlockItem {
    /// A block-level `let` statement — distinct from the module-level
    /// `Decl::Let` (which binds a plain name only).
    Let(BlockLet),
    Expr(Expr),
}

/// §4.5/§9.2 — `let lhs[: T] = value` inside a block.
#[derive(Debug, Clone, PartialEq)]
pub struct BlockLet {
    pub span: Span,
    pub lhs: LetLhs,
    /// Optional annotation (`let pending: Option<Timer> = …`).
    pub annotation: Option<TypeExpr>,
    pub value: Expr,
}

/// §4.5 — the LHS of a block-level `let`: a name or one of the two pattern
/// CLASSES the spec admits "because they are irrefutable" (record patterns
/// and single-constructor shape patterns). Only the top-level class
/// restriction is structural — a literal or wildcard at top level is
/// unrepresentable, but `Record`/`Ctor` carry arbitrary subpatterns, so
/// `let { x: 42 } = p` IS representable and refutable. Recursive
/// irrefutability of subpatterns is a CHECK, not a shape, owned by M4
/// alongside the single-constructor check (DECISIONS.md).
#[derive(Debug, Clone, PartialEq)]
pub enum LetLhs {
    Name(LowerName),
    /// `let { x, y } = moved` (§3.2).
    Record(RecordPattern),
    /// `let User(name) = u` (§4.5) — the checker verifies in M4 that the
    /// constructor's type has exactly one constructor.
    Ctor(CtorPattern),
}

// ══════════════════════════════ patterns ══════════════════════════════

/// §4.5 — the pattern grammar.
#[derive(Debug, Clone, PartialEq)]
pub struct Pattern {
    pub span: Span,
    pub kind: PatternKind,
}

#[derive(Debug, Clone, PartialEq)]
pub enum PatternKind {
    /// `_` (§4.5).
    Wildcard,
    /// A fresh camelCase binding — always a binding, never a constructor
    /// (§2.2 makes this unambiguous).
    Binding(String),
    /// Literal patterns — Int, String, Bool and NOT Float (§4.5): the
    /// ban is unrepresentable in the schema; the M2 parser reports a Float
    /// literal in pattern position with §4.5's hint (ranges with guards).
    Literal(PatternLit),
    /// Constructor pattern — payload (`Some(p)`), shape
    /// (`Rect(w: width, h: _)`, puns allowed, any SUBSET matched), and
    /// nullary (`Free`, empty args; `Free()` is not a legal surface form).
    Ctor(CtorPattern),
    /// `{ name, active: a }` — record pattern, subset ok (§4.5).
    Record(RecordPattern),
    /// `[]`, `[x]`, `[x, ...rest]` (§4.5).
    List(ListPattern),
    /// `p as name` — bind the whole value while matching `p` (§4.5).
    As {
        inner: Box<Pattern>,
        name: LowerName,
    },
    /// `p | q | …` — or-pattern; arm matches if any alternative matches
    /// (R-OR-PATTERN / §4.5). Always `len >= 2`. Alternatives must bind the
    /// same names with unifiable types (Rust-style). Lowest precedence among
    /// pattern forms (`as` binds tighter).
    Or(Vec<Pattern>),
}

/// §4.5 — literal patterns; Float's absence is the point.
#[derive(Debug, Clone, PartialEq)]
pub enum PatternLit {
    Int(i64),
    Str(String),
    Bool(bool),
    /// Unit pattern `void` (R-VOID).
    Void,
}

/// §4.5 — a constructor pattern. `Ctor(x)` with a single bare lowercase
/// subpattern is surface-ambiguous between a shape-field pun and a payload
/// subpattern — only the M4 checker (which sees the constructor's
/// declaration) classifies bare arguments, mirroring `Arg::Bare` on the
/// expression side (DECISIONS.md).
#[derive(Debug, Clone, PartialEq)]
pub struct CtorPattern {
    pub span: Span,
    pub ctor: UpperName,
    pub args: Vec<CtorPatternArg>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum CtorPatternArg {
    /// `w: width`, `h: _` — shape form, `name: subpattern` (§4.5).
    Named { name: LowerName, pattern: Pattern },
    /// Neutral bare subpattern: a shape pun (`Circle(radius)`) or a payload
    /// subpattern (`Some(p)`, `Some(42)`); classified in M4.
    Bare(Pattern),
}

/// §4.5/§3.2 — a record pattern; punned binding or `field: subpattern`, any
/// subset of fields. The two-variant enum replaces a boolean pun flag (which
/// would permit pun=true with a non-matching subpattern — law 1).
#[derive(Debug, Clone, PartialEq)]
pub struct RecordPattern {
    pub span: Span,
    pub fields: Vec<RecordFieldPattern>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum RecordFieldPattern {
    /// `{ name }` — punned binding.
    Pun(LowerName),
    /// `{ active: a }` — field with subpattern.
    Named { name: LowerName, pattern: Pattern },
}

/// §4.5 — list patterns: exact (`[]`, `[x]`) or head/rest; the rest takes a
/// binding or `_`, last position only (enforced by the shape: there is no
/// "rest in the middle" representation).
#[derive(Debug, Clone, PartialEq)]
pub struct ListPattern {
    pub elements: Vec<Pattern>,
    pub rest: Option<ListRest>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ListRest {
    /// `[x, ...rest]`.
    Binding(LowerName),
    /// `[x, ..._]`.
    Wildcard(Span),
}

// ═══════════════════ R-FMT-EARLY-RETURN (format normalize) ═══════════════
//
// Law: In **statement position**, if both sides of `if`/`else` (or a full
// `else if` chain) **always exit** (`return` / `produce` / `panic`, or control
// forms whose every path does), drop `else` and sequence the else body after a
// then-only `if`.
//
// Statement forms that participate:
//   - bare `if (c) { … } else { … }`
//   - `produce if (c) { … } else { … }` — the outer `produce` is only packaging
//     around an always-exiting if; unwrap it and flatten like a bare `if`
//     (`produce if { produce A } else { produce B }` → `if { produce A }` then
//     `produce B`). Expression-position `if` (e.g. under `let`) is unchanged.
//
// Analysis (shared with the formatter printer):
//   - `expr_always_exits` / `block_always_exits` — every path hits exit
//   - `if (c) { return x }` / `if (c) { produce x }` **without** else does
//     **not** always exit the enclosing block by itself (fall-through)
//   - `if_both_arms_always_exit` — predicate for the rewrite
//   - **`produce` is treated like `return`** for this analysis (R-FMT-EARLY-RETURN)
//
// Companion type rule: `if` without `else` is allowed when then is `Never` or
// the then-block always exits (`return` / `produce` / `panic`).

/// True when every evaluation path through `expr` hits `return`, `produce`, or `panic`.
pub(crate) fn expr_always_exits(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Return(_) | ExprKind::Produce(_) | ExprKind::Panic(_) => true,
        ExprKind::Block(b) => block_always_exits(b),
        ExprKind::If(i) => if_both_arms_always_exit(i),
        ExprKind::Ternary {
            then_branch,
            else_branch,
            ..
        } => expr_always_exits(then_branch) && expr_always_exits(else_branch),
        ExprKind::Match { arms, .. } => {
            !arms.is_empty() && arms.iter().all(|a| expr_always_exits(&a.body))
        }
        _ => false,
    }
}

/// True when every path through the block hits `return`/`produce`/`panic` (no
/// fall-through off the end). Non-final `if (c) { return }` / `produce` does
/// **not** count as always-exit by itself.
pub(crate) fn block_always_exits(block: &Block) -> bool {
    if block.items.is_empty() {
        return false;
    }
    for (i, item) in block.items.iter().enumerate() {
        let is_last = i + 1 == block.items.len();
        match item {
            BlockItem::Let(_) => {
                if is_last {
                    return false;
                }
            }
            BlockItem::Expr(e) => {
                // Only an always-exiting expr closes all paths; otherwise keep scanning.
                if expr_always_exits(e) {
                    return true;
                }
                if is_last {
                    return false;
                }
            }
        }
    }
    false
}

/// `if` / `else if` / `else` where **every** arm always exits (requires a final
/// `else` — bare `if (c) { return }` is not enough).
pub(crate) fn if_both_arms_always_exit(i: &IfExpr) -> bool {
    if !block_always_exits(&i.then) {
        return false;
    }
    match &i.else_ {
        None => false, // false branch falls through
        Some(ElseBranch::Block(b)) => block_always_exits(b),
        Some(ElseBranch::If(inner)) => if_both_arms_always_exit(inner),
    }
}

/// Statement-position early-exit `if`: no `else`, then always exits via
/// `return` / `produce` / `panic`. False path falls through — formatter
/// inserts a blank line before the next sibling statement.
pub(crate) fn is_early_exit_incomplete_if(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::If(i) => i.else_.is_none() && block_always_exits(&i.then),
        // Packaging `produce if (c) { … }` (no else) — same control shape.
        ExprKind::Produce(inner) => is_early_exit_incomplete_if(inner),
        _ => false,
    }
}

/// Block item that is an early-exit incomplete `if` (see
/// [`is_early_exit_incomplete_if`]).
pub(crate) fn block_item_is_early_exit_incomplete_if(item: &BlockItem) -> bool {
    match item {
        BlockItem::Expr(e) => is_early_exit_incomplete_if(e),
        BlockItem::Let(_) => false,
    }
}

/// Statement-position exit as the whole block item: bare `return` / `produce` /
/// `panic` (not nested under `if` / `match`). Formatter may insert a blank
/// above these (R-FMT-EXIT-BLANK).
pub(crate) fn is_exit_stmt_expr(expr: &Expr) -> bool {
    matches!(
        expr.kind,
        ExprKind::Return(_) | ExprKind::Produce(_) | ExprKind::Panic(_)
    )
}

/// Block item that is a bare exit statement (see [`is_exit_stmt_expr`]).
pub(crate) fn block_item_is_exit_stmt(item: &BlockItem) -> bool {
    match item {
        BlockItem::Expr(e) => is_exit_stmt_expr(e),
        BlockItem::Let(_) => false,
    }
}

/// How many contiguous items sit immediately above `items[exit_i]` without an
/// intervening early-exit incomplete `if` (which already owns a blank after it).
///
/// Used by R-FMT-EXIT-BLANK: blank above bare exit only when this count is
/// **greater than one** (two or more statements in the run above the exit).
pub(crate) fn statements_above_exit_without_blank(items: &[BlockItem], exit_i: usize) -> usize {
    if exit_i == 0 || exit_i > items.len() {
        return 0;
    }
    let mut count = 0;
    let mut j = exit_i;
    while j > 0 {
        j -= 1;
        // Early-exit incomplete `if` already gets a blank after it; the run of
        // "statements above return without a blank" starts after that gap.
        if block_item_is_early_exit_incomplete_if(&items[j]) {
            break;
        }
        count += 1;
    }
    count
}

/// Whether the formatter should invent a blank above `items[exit_i]` when that
/// item is a bare exit (R-FMT-EXIT-BLANK).
pub(crate) fn should_blank_before_exit_stmt(items: &[BlockItem], exit_i: usize) -> bool {
    if exit_i >= items.len() || !block_item_is_exit_stmt(&items[exit_i]) {
        return false;
    }
    // More than one statement in the contiguous run above the exit.
    statements_above_exit_without_blank(items, exit_i) > 1
}

/// Rewrite module bodies so statement-position early-return `if`s match the
/// printed shape (span-erased AST gate).
pub(crate) fn elide_return_else_in_module(module: &mut Module) {
    for decl in &mut module.decls {
        match decl {
            Decl::Function(f) => elide_early_return_in_block(&mut f.body),
            Decl::Test(t) => elide_early_return_in_block(&mut t.body),
            Decl::Let(l) => elide_early_return_in_expr(&mut l.value),
            Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }
}

/// R-FMT-RESULT-TRY: normalize identity-`Err` Result matches to try-form for
/// the span-erased AST gate (same expansion the printer emits).
pub(crate) fn elide_result_try_in_module(module: &mut Module) {
    for decl in &mut module.decls {
        match decl {
            Decl::Function(f) => elide_result_try_in_block(&mut f.body),
            Decl::Test(t) => elide_result_try_in_block(&mut t.body),
            Decl::Let(l) => elide_result_try_in_expr(&mut l.value),
            Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }
}

fn elide_result_try_in_block(block: &mut Block) {
    let mut out: Vec<BlockItem> = Vec::with_capacity(block.items.len());
    for item in std::mem::take(&mut block.items) {
        match item {
            BlockItem::Let(mut l) => {
                elide_result_try_in_expr(&mut l.value);
                out.push(BlockItem::Let(l));
            }
            BlockItem::Expr(mut e) => {
                if let Some(expanded) = expand_return_result_try(&e) {
                    // Recurse into expanded items (Ok body may nest matches).
                    for mut it in expanded {
                        match &mut it {
                            BlockItem::Let(l) => elide_result_try_in_expr(&mut l.value),
                            BlockItem::Expr(ex) => elide_result_try_in_expr(ex),
                        }
                        out.push(it);
                    }
                    continue;
                }
                elide_result_try_in_expr(&mut e);
                out.push(BlockItem::Expr(e));
            }
        }
    }
    block.items = out;
}

fn elide_result_try_in_expr(expr: &mut Expr) {
    match &mut expr.kind {
        ExprKind::Block(b) => elide_result_try_in_block(b),
        ExprKind::If(i) => {
            elide_result_try_in_block(&mut i.then);
            match &mut i.else_ {
                Some(ElseBranch::Block(b)) => elide_result_try_in_block(b),
                Some(ElseBranch::If(n)) => elide_result_try_in_expr_if(n),
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            elide_result_try_in_expr(scrutinee);
            for arm in arms {
                elide_result_try_in_expr(&mut arm.body);
                if let Some(g) = &mut arm.guard {
                    elide_result_try_in_expr(g);
                }
            }
        }
        ExprKind::Lambda { body, .. } => elide_result_try_in_expr(body),
        ExprKind::Call { callee, args } => {
            elide_result_try_in_expr(callee);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        elide_result_try_in_expr(value)
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            elide_result_try_in_expr(lhs);
            elide_result_try_in_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            elide_result_try_in_expr(cond);
            elide_result_try_in_expr(then_branch);
            elide_result_try_in_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => elide_result_try_in_expr(operand),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            elide_result_try_in_expr(base)
        }
        ExprKind::Index { base, index } => {
            elide_result_try_in_expr(base);
            elide_result_try_in_expr(index);
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        elide_result_try_in_expr(value)
                    }
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                elide_result_try_in_expr(&mut e.key);
                elide_result_try_in_expr(&mut e.value);
            }
        }
        ExprKind::List(elems) => {
            for e in elems {
                elide_result_try_in_expr(e);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                elide_result_try_in_expr(hole);
            }
        }
        _ => {}
    }
}

fn elide_result_try_in_expr_if(i: &mut IfExpr) {
    elide_result_try_in_block(&mut i.then);
    match &mut i.else_ {
        Some(ElseBranch::Block(b)) => elide_result_try_in_block(b),
        Some(ElseBranch::If(n)) => elide_result_try_in_expr_if(n),
        None => {}
    }
}

/// Rewrite pure dual-`produce` conditionals to ternary for the span-erased AST
/// gate (R-FMT-COND-ARM). Covers match-arm bodies and expression-position value
/// `if` (let RHS, return operand, …). Printer may emit ternary (fits) or keep
/// multi-line `if` / form-3 (over budget); both normalize to ternary here.
pub(crate) fn elide_pure_cond_arm_to_ternary_in_module(module: &mut Module) {
    for decl in &mut module.decls {
        match decl {
            Decl::Function(f) => elide_pure_cond_arm_in_block(&mut f.body),
            Decl::Test(t) => elide_pure_cond_arm_in_block(&mut t.body),
            Decl::Let(l) => elide_pure_cond_arm_in_expr(&mut l.value),
            Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }
}

/// True when `expr` is legal as a ternary branch (no multi-step / produce /
/// control-block body). Nested ternaries are allowed.
pub(crate) fn is_ternary_branch_expr(expr: &Expr) -> bool {
    !matches!(
        expr.kind,
        ExprKind::Block(_)
            | ExprKind::If(_)
            | ExprKind::Match { .. }
            | ExprKind::Produce(_)
            | ExprKind::Return(_)
            | ExprKind::Panic(_)
    )
}

/// If `block` is exactly one `produce e` item, return `e`.
pub(crate) fn single_produce_payload(block: &Block) -> Option<&Expr> {
    match block.items.as_slice() {
        [BlockItem::Expr(e)] => match &e.kind {
            ExprKind::Produce(inner) => Some(inner),
            _ => None,
        },
        _ => None,
    }
}

/// Pure conditional branches for R-FMT-COND-ARM: `(cond, then, else)` payloads
/// without `produce` wrappers. Accepts ternary, dual-`produce` if/else, outer
/// `produce if` packaging, single-item wrappers, and form-3 early-return blocks.
pub(crate) fn pure_cond_arm_branches(expr: &Expr) -> Option<(&Expr, &Expr, &Expr)> {
    match &expr.kind {
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } if is_ternary_branch_expr(then_branch) && is_ternary_branch_expr(else_branch) => {
            Some((cond, then_branch, else_branch))
        }
        ExprKind::If(i) => pure_if_produce_branches(i),
        ExprKind::Produce(inner) => pure_cond_arm_branches(inner),
        ExprKind::Block(b) => pure_cond_arm_branches_in_block(b),
        _ => None,
    }
}

fn pure_if_produce_branches(i: &IfExpr) -> Option<(&Expr, &Expr, &Expr)> {
    let then_p = single_produce_payload(&i.then)?;
    let ElseBranch::Block(eb) = i.else_.as_ref()? else {
        return None;
    };
    let else_p = single_produce_payload(eb)?;
    if is_ternary_branch_expr(then_p) && is_ternary_branch_expr(else_p) {
        Some((&i.cond, then_p, else_p))
    } else {
        None
    }
}

fn pure_cond_arm_branches_in_block(b: &Block) -> Option<(&Expr, &Expr, &Expr)> {
    match b.items.as_slice() {
        [BlockItem::Expr(e)] => pure_cond_arm_branches(e),
        // Form 3 after else-elision: `if (c) { produce T }` then `produce E`.
        [BlockItem::Expr(if_e), BlockItem::Expr(prod_e)] => {
            let ExprKind::If(i) = &if_e.kind else {
                return None;
            };
            if i.else_.is_some() {
                return None;
            }
            let then_p = single_produce_payload(&i.then)?;
            let ExprKind::Produce(else_p) = &prod_e.kind else {
                return None;
            };
            if is_ternary_branch_expr(then_p) && is_ternary_branch_expr(else_p) {
                Some((&i.cond, then_p, else_p))
            } else {
                None
            }
        }
        _ => None,
    }
}

/// Bare (or single-wrapper) always-exit `if` for match-arm form-3 rewrite.
/// Multi-item blocks are left to ordinary block emission.
pub(crate) fn bare_match_arm_early_return_if(expr: &Expr) -> Option<&IfExpr> {
    match &expr.kind {
        ExprKind::If(i) if if_both_arms_always_exit(i) => Some(i),
        ExprKind::Produce(inner) => match &inner.kind {
            ExprKind::If(i) if if_both_arms_always_exit(i) => Some(i),
            _ => None,
        },
        ExprKind::Block(b) => match b.items.as_slice() {
            [BlockItem::Expr(e)] => bare_match_arm_early_return_if(e),
            _ => None,
        },
        _ => None,
    }
}

/// R-FMT-PIPE-CHAIN: nested unary labeled calls rewrite to pipelines.
///
/// `int.toString(of: string.length(of: html))`  →  `html |> string.length |> int.toString`
///
/// A link is a `Call` with exactly one labeled argument (no bare/spread) whose
/// callee is a pipe-stage shape (`Var` / field chain / `CtorName`). Chains of
/// **two or more** stages normalize to left-associative `|>` so the format
/// span-erased gate accepts the rewrite.
pub(crate) fn elide_unary_of_chain_to_pipe_in_module(module: &mut Module) {
    for decl in &mut module.decls {
        match decl {
            Decl::Function(f) => elide_unary_of_chain_in_block(&mut f.body),
            Decl::Test(t) => elide_unary_of_chain_in_block(&mut t.body),
            Decl::Let(l) => elide_unary_of_chain_in_expr(&mut l.value),
            Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }
}

/// If `expr` is a nested unary labeled call chain of length ≥ 2, return
/// `(subject, stages)` where stages are callees in application order
/// (innermost first).
pub(crate) fn unary_pipe_chain_parts(expr: &Expr) -> Option<(&Expr, Vec<&Expr>)> {
    let ExprKind::Call { callee, args } = &expr.kind else {
        return None;
    };
    unary_pipe_chain_from_call(callee, args)
}

/// Same as [`unary_pipe_chain_parts`] from a top-level call's callee/args.
pub(crate) fn unary_pipe_chain_from_call<'a>(
    callee: &'a Expr,
    args: &'a [Arg],
) -> Option<(&'a Expr, Vec<&'a Expr>)> {
    let mut stages: Vec<&Expr> = Vec::new();
    if !is_pipe_stage_callee(callee) {
        return None;
    }
    let [Arg::Labeled { value, .. }] = args else {
        return None;
    };
    stages.push(callee);
    let mut cur = value;
    loop {
        let ExprKind::Call {
            callee: c,
            args: a,
        } = &cur.kind
        else {
            break;
        };
        if !is_pipe_stage_callee(c) {
            break;
        }
        let [Arg::Labeled { value: v, .. }] = a.as_slice() else {
            break;
        };
        stages.push(c);
        cur = v;
    }
    if stages.len() < 2 {
        return None;
    }
    stages.reverse(); // innermost stage first
    Some((cur, stages))
}

fn is_pipe_stage_callee(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Var(_) | ExprKind::CtorName(_) => true,
        ExprKind::Field { base, .. } => is_pipe_stage_field_base(base),
        _ => false,
    }
}

fn is_pipe_stage_field_base(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Var(_) => true,
        ExprKind::Field { base, .. } => is_pipe_stage_field_base(base),
        _ => false,
    }
}

fn elide_unary_of_chain_in_block(block: &mut Block) {
    for item in &mut block.items {
        match item {
            BlockItem::Let(l) => elide_unary_of_chain_in_expr(&mut l.value),
            BlockItem::Expr(e) => elide_unary_of_chain_in_expr(e),
        }
    }
}

fn elide_unary_of_chain_in_expr(expr: &mut Expr) {
    // Rewrite outermost unary chains first so inner nested calls are peeled in
    // one pass (rewriting children first would collapse inner links and leave
    // the outer call as a single-arg call over a pipe).
    if unary_pipe_chain_parts(expr).is_some() {
        let span = expr.span;
        let mut stages: Vec<Expr> = Vec::new();
        let mut cur = std::mem::replace(
            expr,
            Expr {
                span: dummy_span(),
                kind: ExprKind::Void,
            },
        );
        loop {
            match cur.kind {
                ExprKind::Call { callee, mut args } if is_pipe_stage_callee(&callee) => {
                    if args.len() != 1 {
                        *expr = Expr {
                            span,
                            kind: ExprKind::Call { callee, args },
                        };
                        // continue walking children below
                        break;
                    }
                    match args.pop() {
                        Some(Arg::Labeled { value, .. }) => {
                            stages.push(*callee);
                            cur = value;
                        }
                        other => {
                            if let Some(a) = other {
                                args.push(a);
                            }
                            *expr = Expr {
                                span,
                                kind: ExprKind::Call { callee, args },
                            };
                            break;
                        }
                    }
                }
                _ => {
                    // Build pipeline; walk children of subject/stages after.
                    stages.reverse();
                    if stages.len() >= 2 {
                        let mut acc = cur;
                        for stage in stages {
                            acc = Expr {
                                span,
                                kind: ExprKind::Pipe {
                                    op: PipeOp::Pipe,
                                    subject: Box::new(acc),
                                    stage: Box::new(stage),
                                },
                            };
                        }
                        *expr = acc;
                    } else {
                        *expr = cur;
                    }
                    // Walk the rewritten tree (subject / stages / nested).
                    elide_unary_of_chain_walk_children(expr);
                    return;
                }
            }
        }
        // Fall through if peel aborted mid-way with a restored Call.
    }
    elide_unary_of_chain_walk_children(expr);
}

fn elide_unary_of_chain_walk_children(expr: &mut Expr) {
    match &mut expr.kind {
        ExprKind::Block(b) => elide_unary_of_chain_in_block(b),
        ExprKind::If(i) => {
            elide_unary_of_chain_in_expr(&mut i.cond);
            elide_unary_of_chain_in_block(&mut i.then);
            match &mut i.else_ {
                Some(ElseBranch::Block(b)) => elide_unary_of_chain_in_block(b),
                Some(ElseBranch::If(n)) => elide_unary_of_chain_in_expr_if(n),
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            elide_unary_of_chain_in_expr(scrutinee);
            for arm in arms {
                elide_unary_of_chain_in_expr(&mut arm.body);
                if let Some(g) = &mut arm.guard {
                    elide_unary_of_chain_in_expr(g);
                }
            }
        }
        ExprKind::Lambda { body, .. } => elide_unary_of_chain_in_expr(body),
        ExprKind::Call { callee, args } => {
            elide_unary_of_chain_in_expr(callee);
            for a in args.iter_mut() {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        elide_unary_of_chain_in_expr(value);
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            elide_unary_of_chain_in_expr(lhs);
            elide_unary_of_chain_in_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            elide_unary_of_chain_in_expr(cond);
            elide_unary_of_chain_in_expr(then_branch);
            elide_unary_of_chain_in_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => elide_unary_of_chain_in_expr(operand),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            elide_unary_of_chain_in_expr(base);
        }
        ExprKind::Index { base, index } => {
            elide_unary_of_chain_in_expr(base);
            elide_unary_of_chain_in_expr(index);
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        elide_unary_of_chain_in_expr(value);
                    }
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                elide_unary_of_chain_in_expr(&mut e.key);
                elide_unary_of_chain_in_expr(&mut e.value);
            }
        }
        ExprKind::List(xs) => {
            for x in xs {
                elide_unary_of_chain_in_expr(x);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                elide_unary_of_chain_in_expr(hole);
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

fn elide_unary_of_chain_in_expr_if(i: &mut IfExpr) {
    elide_unary_of_chain_in_expr(&mut i.cond);
    elide_unary_of_chain_in_block(&mut i.then);
    match &mut i.else_ {
        Some(ElseBranch::Block(b)) => elide_unary_of_chain_in_block(b),
        Some(ElseBranch::If(n)) => elide_unary_of_chain_in_expr_if(n),
        None => {}
    }
}

// ── R-FMT-DICT-FROM: `dict.from(entries: [Entry…])` ↔ dict literal ────────

/// R-FMT-DICT-FROM: expand form rewrites to `{ key: value, … }` sugar.
///
/// `dict.from(entries: [Entry(key: k, value: v), …])`  →  `{ k: v, … }`
///
/// Only list-literal `entries` whose every element is a labeled `Entry`
/// constructor. Comments / non-Entry elements / non-list args inhibit.
pub(crate) fn elide_dict_from_to_lit_in_module(module: &mut Module) {
    for decl in &mut module.decls {
        match decl {
            Decl::Function(f) => elide_dict_from_in_block(&mut f.body),
            Decl::Test(t) => elide_dict_from_in_block(&mut t.body),
            Decl::Let(l) => elide_dict_from_in_expr(&mut l.value),
            Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }
}

/// If `expr` is `dict.from(entries: [Entry(key:, value:), …])`, return the
/// key/value pairs in list order.
pub(crate) fn dict_from_lit_entries(expr: &Expr) -> Option<Vec<(&Expr, &Expr)>> {
    let ExprKind::Call { callee, args } = &expr.kind else {
        return None;
    };
    dict_from_lit_entries_from_call(callee, args)
}

/// Same as [`dict_from_lit_entries`] from a top-level call's callee/args.
pub(crate) fn dict_from_lit_entries_from_call<'a>(
    callee: &'a Expr,
    args: &'a [Arg],
) -> Option<Vec<(&'a Expr, &'a Expr)>> {
    if !is_dict_from_callee(callee) {
        return None;
    }
    let [Arg::Labeled { label, value }] = args else {
        return None;
    };
    if label.name != "entries" {
        return None;
    }
    let ExprKind::List(items) = &value.kind else {
        return None;
    };
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let (k, v) = entry_key_value(item)?;
        out.push((k, v));
    }
    Some(out)
}

fn is_dict_from_callee(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Field { base, name } => {
            name.name == "from" && matches!(&base.kind, ExprKind::Var(_))
        }
        _ => false,
    }
}

/// `Entry(key: k, value: v)` — labels required; order free.
fn entry_key_value(expr: &Expr) -> Option<(&Expr, &Expr)> {
    let ExprKind::Call { callee, args } = &expr.kind else {
        return None;
    };
    let ExprKind::CtorName(name) = &callee.kind else {
        return None;
    };
    if name != "Entry" {
        return None;
    }
    let mut key: Option<&Expr> = None;
    let mut value: Option<&Expr> = None;
    for a in args {
        match a {
            Arg::Labeled { label, value: v } if label.name == "key" => {
                if key.is_some() {
                    return None;
                }
                key = Some(v);
            }
            Arg::Labeled { label, value: v } if label.name == "value" => {
                if value.is_some() {
                    return None;
                }
                value = Some(v);
            }
            _ => return None,
        }
    }
    Some((key?, value?))
}

fn elide_dict_from_in_block(block: &mut Block) {
    for item in &mut block.items {
        match item {
            BlockItem::Let(l) => elide_dict_from_in_expr(&mut l.value),
            BlockItem::Expr(e) => elide_dict_from_in_expr(e),
        }
    }
}

fn elide_dict_from_in_expr(expr: &mut Expr) {
    if dict_from_lit_entries(expr).is_some() {
        // Peek succeeded — rebuild owned map sugar by taking the call apart.
        // Empty `{}` is a **Record** in the surface AST (R-DICT-LITERAL /
        // is_record_open); non-empty expression-key maps are **DictLit**.
        let span = expr.span;
        let taken = std::mem::replace(
            expr,
            Expr {
                span: dummy_span(),
                kind: ExprKind::Void,
            },
        );
        let entries = take_dict_from_entries(taken).unwrap_or_default();
        *expr = if entries.is_empty() {
            Expr {
                span,
                kind: ExprKind::Record(vec![]),
            }
        } else {
            Expr {
                span,
                kind: ExprKind::DictLit(entries),
            }
        };
        elide_dict_from_walk_children(expr);
        return;
    }
    elide_dict_from_walk_children(expr);
}

/// Own the key/value exprs out of a peeked `dict.from` call.
fn take_dict_from_entries(expr: Expr) -> Option<Vec<DictLitEntry>> {
    let ExprKind::Call { args, .. } = expr.kind else {
        return None;
    };
    let mut entries_arg: Option<Expr> = None;
    for a in args {
        match a {
            Arg::Labeled { label, value } if label.name == "entries" => {
                entries_arg = Some(value);
            }
            _ => return None,
        }
    }
    let list_expr = entries_arg?;
    let ExprKind::List(items) = list_expr.kind else {
        return None;
    };
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let ExprKind::Call { args, .. } = item.kind else {
            return None;
        };
        let mut key: Option<Expr> = None;
        let mut value: Option<Expr> = None;
        for a in args {
            match a {
                Arg::Labeled { label, value: v } if label.name == "key" => {
                    if key.is_some() {
                        return None;
                    }
                    key = Some(v);
                }
                Arg::Labeled { label, value: v } if label.name == "value" => {
                    if value.is_some() {
                        return None;
                    }
                    value = Some(v);
                }
                _ => return None,
            }
        }
        out.push(DictLitEntry {
            key: key?,
            value: value?,
        });
    }
    Some(out)
}

fn elide_dict_from_walk_children(expr: &mut Expr) {
    match &mut expr.kind {
        ExprKind::Block(b) => elide_dict_from_in_block(b),
        ExprKind::If(i) => {
            elide_dict_from_in_expr(&mut i.cond);
            elide_dict_from_in_block(&mut i.then);
            match &mut i.else_ {
                Some(ElseBranch::Block(b)) => elide_dict_from_in_block(b),
                Some(ElseBranch::If(n)) => elide_dict_from_in_expr_if(n),
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            elide_dict_from_in_expr(scrutinee);
            for arm in arms {
                elide_dict_from_in_expr(&mut arm.body);
                if let Some(g) = &mut arm.guard {
                    elide_dict_from_in_expr(g);
                }
            }
        }
        ExprKind::Lambda { body, .. } => elide_dict_from_in_expr(body),
        ExprKind::Call { callee, args } => {
            elide_dict_from_in_expr(callee);
            for a in args.iter_mut() {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        elide_dict_from_in_expr(value);
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            elide_dict_from_in_expr(lhs);
            elide_dict_from_in_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            elide_dict_from_in_expr(cond);
            elide_dict_from_in_expr(then_branch);
            elide_dict_from_in_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => elide_dict_from_in_expr(operand),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            elide_dict_from_in_expr(base);
        }
        ExprKind::Index { base, index } => {
            elide_dict_from_in_expr(base);
            elide_dict_from_in_expr(index);
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        elide_dict_from_in_expr(value);
                    }
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                elide_dict_from_in_expr(&mut e.key);
                elide_dict_from_in_expr(&mut e.value);
            }
        }
        ExprKind::List(xs) => {
            for x in xs {
                elide_dict_from_in_expr(x);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                elide_dict_from_in_expr(hole);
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

fn elide_dict_from_in_expr_if(i: &mut IfExpr) {
    elide_dict_from_in_expr(&mut i.cond);
    elide_dict_from_in_block(&mut i.then);
    match &mut i.else_ {
        Some(ElseBranch::Block(b)) => elide_dict_from_in_block(b),
        Some(ElseBranch::If(n)) => elide_dict_from_in_expr_if(n),
        None => {}
    }
}

/// Rewrite `label: name` call args to bare `name` when `name` is a variable
/// equal to the label (R-ARG-PUN). Matches formatter output for the span-erased
/// AST gate.
pub(crate) fn elide_arg_puns_in_module(module: &mut Module) {
    for decl in &mut module.decls {
        match decl {
            Decl::Function(f) => elide_arg_puns_in_block(&mut f.body),
            Decl::Test(t) => elide_arg_puns_in_block(&mut t.body),
            Decl::Let(l) => elide_arg_puns_in_expr(&mut l.value),
            Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }
}

fn elide_arg_puns_in_block(block: &mut Block) {
    for item in &mut block.items {
        match item {
            BlockItem::Let(l) => elide_arg_puns_in_expr(&mut l.value),
            BlockItem::Expr(e) => elide_arg_puns_in_expr(e),
        }
    }
}

fn elide_arg_puns_in_expr(expr: &mut Expr) {
    match &mut expr.kind {
        ExprKind::Block(b) => elide_arg_puns_in_block(b),
        ExprKind::If(i) => {
            elide_arg_puns_in_expr(&mut i.cond);
            elide_arg_puns_in_block(&mut i.then);
            match &mut i.else_ {
                Some(ElseBranch::Block(b)) => elide_arg_puns_in_block(b),
                Some(ElseBranch::If(n)) => elide_arg_puns_in_expr_if_nested(n),
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            elide_arg_puns_in_expr(scrutinee);
            for arm in arms {
                elide_arg_puns_in_expr(&mut arm.body);
                if let Some(g) = &mut arm.guard {
                    elide_arg_puns_in_expr(g);
                }
            }
        }
        ExprKind::Lambda { body, .. } => elide_arg_puns_in_expr(body),
        ExprKind::Call { callee, args } => {
            elide_arg_puns_in_expr(callee);
            for a in args.iter_mut() {
                match a {
                    Arg::Labeled { label, value } => {
                        elide_arg_puns_in_expr(value);
                        if matches!(&value.kind, ExprKind::Var(n) if n == &label.name) {
                            let v = std::mem::replace(
                                value,
                                Expr {
                                    span: dummy_span(),
                                    kind: ExprKind::Bool(false),
                                },
                            );
                            *a = Arg::Bare(v);
                        }
                    }
                    Arg::Bare(value) | Arg::Spread(value) => elide_arg_puns_in_expr(value),
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            elide_arg_puns_in_expr(lhs);
            elide_arg_puns_in_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            elide_arg_puns_in_expr(cond);
            elide_arg_puns_in_expr(then_branch);
            elide_arg_puns_in_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => elide_arg_puns_in_expr(operand),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            elide_arg_puns_in_expr(base)
        }
        ExprKind::Index { base, index } => {
            elide_arg_puns_in_expr(base);
            elide_arg_puns_in_expr(index);
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        elide_arg_puns_in_expr(value)
                    }
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                elide_arg_puns_in_expr(&mut e.key);
                elide_arg_puns_in_expr(&mut e.value);
            }
        }
        ExprKind::List(xs) => {
            for x in xs {
                elide_arg_puns_in_expr(x);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                elide_arg_puns_in_expr(hole);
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

fn elide_arg_puns_in_expr_if_nested(i: &mut IfExpr) {
    elide_arg_puns_in_expr(&mut i.cond);
    elide_arg_puns_in_block(&mut i.then);
    match &mut i.else_ {
        Some(ElseBranch::Block(b)) => elide_arg_puns_in_block(b),
        Some(ElseBranch::If(n)) => elide_arg_puns_in_expr_if_nested(n),
        None => {}
    }
}

/// A `match` over `Result` with an identity `Err(e) => Err(e)` arm and an
/// `Ok(bind) => body` arm (R-FMT-RESULT-TRY). `try` propagates the error; the
/// Ok body becomes statements after `let bind = try scrutinee`.
#[derive(Debug)]
pub(crate) struct ResultTryRewrite<'a> {
    pub scrutinee: &'a Expr,
    pub ok_bind: &'a str,
    pub ok_body: &'a Expr,
}

/// Detect `match scrut { Ok(x) => body, Err(e) => Err(e) }` (either arm order,
/// braced or bars). Guards ban the rewrite.
pub(crate) fn result_match_identity_err(expr: &Expr) -> Option<ResultTryRewrite<'_>> {
    let ExprKind::Match {
        scrutinee, arms, ..
    } = &expr.kind
    else {
        return None;
    };
    if arms.len() != 2 {
        return None;
    }
    if arms.iter().any(|a| a.guard.is_some()) {
        return None;
    }
    let mut ok: Option<(&str, &Expr)> = None;
    let mut err_ok = false;
    for arm in arms {
        if let Some(name) = single_ctor_binding(&arm.pattern, "Ok") {
            if ok.is_some() {
                return None;
            }
            ok = Some((name, &arm.body));
        } else if single_ctor_binding(&arm.pattern, "Err").is_some() {
            if !is_identity_err_body(&arm.pattern, &arm.body) {
                return None;
            }
            if err_ok {
                return None;
            }
            err_ok = true;
        } else {
            return None;
        }
    }
    let (ok_bind, ok_body) = ok?;
    if !err_ok {
        return None;
    }
    Some(ResultTryRewrite {
        scrutinee,
        ok_bind,
        ok_body,
    })
}

/// `return match …` with identity-Err Result shape (statement rewrite target).
pub(crate) fn return_result_match_try(expr: &Expr) -> Option<ResultTryRewrite<'_>> {
    match &expr.kind {
        ExprKind::Return(inner) => result_match_identity_err(inner),
        _ => None,
    }
}

fn single_ctor_binding<'a>(pat: &'a Pattern, ctor: &str) -> Option<&'a str> {
    match &pat.kind {
        PatternKind::Ctor(cp) if cp.ctor.name == ctor && cp.args.len() == 1 => {
            match &cp.args[0] {
                CtorPatternArg::Bare(inner) => match &inner.kind {
                    PatternKind::Binding(name) => Some(name.as_str()),
                    _ => None,
                },
                CtorPatternArg::Named { pattern, .. } => match &pattern.kind {
                    PatternKind::Binding(name) => Some(name.as_str()),
                    _ => None,
                },
            }
        }
        _ => None,
    }
}

/// `Err(e) => Err(e)` or `Err(e) => { produce Err(e) }` (same binding).
fn is_identity_err_body(pat: &Pattern, body: &Expr) -> bool {
    let Some(err_name) = single_ctor_binding(pat, "Err") else {
        return false;
    };
    let body = unwrap_single_produce_block(body);
    is_err_wrap_of_var(body, err_name)
}

fn unwrap_single_produce_block(expr: &Expr) -> &Expr {
    match &expr.kind {
        ExprKind::Block(b) => match b.items.as_slice() {
            [BlockItem::Expr(e)] => match &e.kind {
                ExprKind::Produce(inner) => inner,
                _ => e,
            },
            _ => expr,
        },
        ExprKind::Produce(inner) => inner,
        _ => expr,
    }
}

fn is_err_wrap_of_var(expr: &Expr, name: &str) -> bool {
    match &expr.kind {
        ExprKind::Call { callee, args } => {
            let ExprKind::CtorName(c) = &callee.kind else {
                return false;
            };
            if c != "Err" || args.len() != 1 {
                return false;
            }
            match &args[0] {
                Arg::Bare(v) | Arg::Labeled { value: v, .. } => match &v.kind {
                    ExprKind::Var(n) => n == name,
                    _ => false,
                },
                Arg::Spread(_) => false,
            }
        }
        _ => false,
    }
}

/// Expand `return match Result …` with identity Err into try-form block items
/// (for printer + span-erased AST gate).
pub(crate) fn expand_return_result_try(ret_expr: &Expr) -> Option<Vec<BlockItem>> {
    let rw = return_result_match_try(ret_expr)?;
    Some(expand_result_try_items(rw, /*as_return*/ true))
}

fn expand_result_try_items(rw: ResultTryRewrite<'_>, as_return: bool) -> Vec<BlockItem> {
    let ds = dummy_span();
    let mut items = Vec::new();
    // `let ok_bind = try scrutinee`
    let try_expr = Expr {
        span: ds,
        kind: ExprKind::Propagate(Box::new(rw.scrutinee.clone())),
    };
    items.push(BlockItem::Let(BlockLet {
        span: ds,
        lhs: LetLhs::Name(LowerName {
            name: rw.ok_bind.to_string(),
            span: ds,
        }),
        annotation: None,
        value: try_expr,
    }));
    // Ok arm body → statements
    append_ok_body_items(&mut items, rw.ok_body, as_return);
    items
}

fn append_ok_body_items(out: &mut Vec<BlockItem>, body: &Expr, as_return: bool) {
    let ds = dummy_span();
    match &body.kind {
        ExprKind::Block(b) => {
            let n = b.items.len();
            for (i, item) in b.items.iter().enumerate() {
                let is_last = i + 1 == n;
                match item {
                    BlockItem::Let(l) => out.push(BlockItem::Let(l.clone())),
                    BlockItem::Expr(e) => {
                        if is_last && as_return {
                            match &e.kind {
                                ExprKind::Produce(inner) => {
                                    out.push(BlockItem::Expr(Expr {
                                        span: ds,
                                        kind: ExprKind::Return(inner.clone()),
                                    }));
                                }
                                ExprKind::Return(_) => out.push(BlockItem::Expr(e.clone())),
                                _ => {
                                    // bare final expr under return match → return it
                                    out.push(BlockItem::Expr(Expr {
                                        span: ds,
                                        kind: ExprKind::Return(Box::new(e.clone())),
                                    }));
                                }
                            }
                        } else {
                            // Intermediate produce is unusual; keep as-is.
                            out.push(BlockItem::Expr(e.clone()));
                        }
                    }
                }
            }
        }
        _ => {
            // Single expression Ok arm
            if as_return {
                out.push(BlockItem::Expr(Expr {
                    span: ds,
                    kind: ExprKind::Return(Box::new(body.clone())),
                }));
            } else {
                out.push(BlockItem::Expr(body.clone()));
            }
        }
    }
}

/// Statement-position `if` eligible for early-return else-elision: bare `if`
/// or `produce if` (outer produce is packaging only).
pub(crate) fn early_return_stmt_if(expr: &Expr) -> Option<&IfExpr> {
    match &expr.kind {
        ExprKind::If(i) if if_both_arms_always_exit(i) => Some(i),
        ExprKind::Produce(inner) => match &inner.kind {
            ExprKind::If(i) if if_both_arms_always_exit(i) => Some(i),
            _ => None,
        },
        _ => None,
    }
}

/// Match-arm body that is an always-exit value-`if` (bare, `produce if`, or a
/// single-item block wrapping either). R-FMT-COND-ARM form-3 elides `else`.
pub(crate) fn match_arm_always_exit_if(expr: &Expr) -> Option<&IfExpr> {
    match &expr.kind {
        ExprKind::If(i) if if_both_arms_always_exit(i) => Some(i),
        ExprKind::Produce(inner) => match_arm_always_exit_if(inner),
        ExprKind::Block(b) => match b.items.as_slice() {
            [BlockItem::Expr(e)] => match_arm_always_exit_if(e),
            _ => None,
        },
        _ => None,
    }
}

fn early_return_stmt_if_mut(expr: &mut Expr) -> Option<&mut IfExpr> {
    // Two-step so we only take `&mut IfExpr` when the predicate holds.
    if early_return_stmt_if(expr).is_none() {
        return None;
    }
    match &mut expr.kind {
        ExprKind::If(i) => Some(i),
        ExprKind::Produce(inner) => match &mut inner.kind {
            ExprKind::If(i) => Some(i),
            _ => None,
        },
        _ => None,
    }
}

fn elide_early_return_in_block(block: &mut Block) {
    let mut out: Vec<BlockItem> = Vec::with_capacity(block.items.len());
    for item in std::mem::take(&mut block.items) {
        match item {
            BlockItem::Let(mut l) => {
                elide_early_return_in_expr(&mut l.value);
                out.push(BlockItem::Let(l));
            }
            BlockItem::Expr(mut e) => {
                // Bare `if` / `produce if` with both arms exiting → drop else.
                if let Some(i) = early_return_stmt_if_mut(&mut e) {
                    flatten_early_return_if(&mut out, i);
                    continue;
                }
                elide_early_return_in_expr(&mut e);
                out.push(BlockItem::Expr(e));
            }
        }
    }
    block.items = out;
}

fn dummy_span() -> Span {
    Span {
        file: crate::diag::FileId(0),
        start: 0,
        end: 0,
    }
}

/// Match-arm always-exit `if`/`else` → form-3 block for the span-erased AST gate.
/// Returns true when `body` was rewritten.
fn rewrite_match_arm_always_exit_if_to_form3(body: &mut Expr) -> bool {
    // Peel single-item block / outer `produce` packaging.
    loop {
        match &mut body.kind {
            ExprKind::Block(b) if b.items.len() == 1 => {
                let Some(BlockItem::Expr(inner)) = b.items.pop() else {
                    break;
                };
                *body = inner;
            }
            ExprKind::Produce(inner)
                if matches!(inner.kind, ExprKind::If(ref i) if if_both_arms_always_exit(i)) =>
            {
                let owned = std::mem::replace(
                    inner,
                    Box::new(Expr {
                        span: dummy_span(),
                        kind: ExprKind::Bool(false),
                    }),
                );
                *body = *owned;
            }
            _ => break,
        }
    }
    if early_return_stmt_if(body).is_none() {
        return false;
    }
    let Some(i) = early_return_stmt_if_mut(body) else {
        return false;
    };
    let mut items = Vec::new();
    flatten_early_return_if(&mut items, i);
    *body = Expr {
        span: dummy_span(),
        kind: ExprKind::Block(Block {
            span: dummy_span(),
            items,
        }),
    };
    true
}

/// `if (c) { A } else { B }` → `if (c) { A }` then items of `B` (recurses on
/// `else if`).
fn flatten_early_return_if(out: &mut Vec<BlockItem>, i: &mut IfExpr) {
    elide_early_return_in_block(&mut i.then);
    let then = std::mem::replace(
        &mut i.then,
        Block {
            span: dummy_span(),
            items: vec![],
        },
    );
    let cond = std::mem::replace(
        &mut i.cond,
        Box::new(Expr {
            span: dummy_span(),
            kind: ExprKind::Bool(false),
        }),
    );
    let if_span = Span {
        file: cond.span.file,
        start: cond.span.start,
        end: then.span.end,
    };
    out.push(BlockItem::Expr(Expr {
        span: if_span,
        kind: ExprKind::If(IfExpr {
            cond,
            then,
            else_: None,
        }),
    }));
    match i.else_.take() {
        Some(ElseBranch::Block(mut b)) => {
            elide_early_return_in_block(&mut b);
            out.extend(b.items);
        }
        Some(ElseBranch::If(mut inner)) => {
            flatten_early_return_if(out, inner.as_mut());
        }
        None => {}
    }
}

/// Walk nested expressions; only **statement** blocks flatten (via block walk).
fn elide_early_return_in_expr(expr: &mut Expr) {
    match &mut expr.kind {
        ExprKind::Block(b) => elide_early_return_in_block(b),
        ExprKind::If(i) => {
            // Expression-position `if` keeps its `else` link; only rewrite inside arms.
            elide_early_return_in_block(&mut i.then);
            match &mut i.else_ {
                Some(ElseBranch::Block(b)) => elide_early_return_in_block(b),
                Some(ElseBranch::If(n)) => elide_early_return_in_expr_if(n),
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            elide_early_return_in_expr(scrutinee);
            for arm in arms {
                // R-FMT-COND-ARM form-3: match-arm always-exit if/else → braced
                // early-return shape (aligns with printer).
                if rewrite_match_arm_always_exit_if_to_form3(&mut arm.body) {
                    // Recurse into the new block (and nested always-exit ifs).
                    elide_early_return_in_expr(&mut arm.body);
                } else {
                    elide_early_return_in_expr(&mut arm.body);
                }
                if let Some(g) = &mut arm.guard {
                    elide_early_return_in_expr(g);
                }
            }
        }
        ExprKind::Lambda { body, .. } => elide_early_return_in_expr(body),
        ExprKind::Call { callee, args } => {
            elide_early_return_in_expr(callee);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        elide_early_return_in_expr(value)
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            elide_early_return_in_expr(lhs);
            elide_early_return_in_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            elide_early_return_in_expr(cond);
            elide_early_return_in_expr(then_branch);
            elide_early_return_in_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => elide_early_return_in_expr(operand),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            elide_early_return_in_expr(base)
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        elide_early_return_in_expr(value)
                    }
                }
            }
        }
        ExprKind::List(elems) => {
            for e in elems {
                elide_early_return_in_expr(e);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                elide_early_return_in_expr(hole);
            }
        }
        _ => {}
    }
}

fn elide_early_return_in_expr_if(i: &mut IfExpr) {
    elide_early_return_in_block(&mut i.then);
    match &mut i.else_ {
        Some(ElseBranch::Block(b)) => elide_early_return_in_block(b),
        Some(ElseBranch::If(n)) => elide_early_return_in_expr_if(n),
        None => {}
    }
}

fn elide_pure_cond_arm_in_block(block: &mut Block) {
    for item in &mut block.items {
        match item {
            BlockItem::Let(l) => elide_pure_cond_arm_in_expr(&mut l.value),
            BlockItem::Expr(e) => elide_pure_cond_arm_in_expr(e),
        }
    }
}

fn elide_pure_cond_arm_in_expr(expr: &mut Expr) {
    // Recurse first so nested pure forms collapse before parent decisions.
    match &mut expr.kind {
        ExprKind::Block(b) => elide_pure_cond_arm_in_block(b),
        ExprKind::If(i) => {
            elide_pure_cond_arm_in_expr(&mut i.cond);
            elide_pure_cond_arm_in_block(&mut i.then);
            match &mut i.else_ {
                Some(ElseBranch::Block(b)) => elide_pure_cond_arm_in_block(b),
                Some(ElseBranch::If(n)) => elide_pure_cond_arm_in_expr_if_nested_pure(n),
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            elide_pure_cond_arm_in_expr(scrutinee);
            for arm in arms {
                elide_pure_cond_arm_in_expr(&mut arm.body);
                if let Some(g) = &mut arm.guard {
                    elide_pure_cond_arm_in_expr(g);
                }
            }
        }
        ExprKind::Lambda { body, .. } => elide_pure_cond_arm_in_expr(body),
        ExprKind::Call { callee, args } => {
            elide_pure_cond_arm_in_expr(callee);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        elide_pure_cond_arm_in_expr(value)
                    }
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            elide_pure_cond_arm_in_expr(lhs);
            elide_pure_cond_arm_in_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            elide_pure_cond_arm_in_expr(cond);
            elide_pure_cond_arm_in_expr(then_branch);
            elide_pure_cond_arm_in_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => elide_pure_cond_arm_in_expr(operand),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            elide_pure_cond_arm_in_expr(base)
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        elide_pure_cond_arm_in_expr(value)
                    }
                }
            }
        }
        ExprKind::List(elems) => {
            for e in elems {
                elide_pure_cond_arm_in_expr(e);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &mut t.rest {
                elide_pure_cond_arm_in_expr(hole);
            }
        }
        _ => {}
    }

    if let Some(ternary) = take_pure_cond_as_ternary(expr) {
        *expr = ternary;
    }
}

fn elide_pure_cond_arm_in_expr_if_nested_pure(i: &mut IfExpr) {
    elide_pure_cond_arm_in_expr(&mut i.cond);
    elide_pure_cond_arm_in_block(&mut i.then);
    match &mut i.else_ {
        Some(ElseBranch::Block(b)) => elide_pure_cond_arm_in_block(b),
        Some(ElseBranch::If(n)) => elide_pure_cond_arm_in_expr_if_nested_pure(n),
        None => {}
    }
}

/// If `expr` is a pure conditional (if/else produce, form-3 block, produce-if,
/// or already-ternary is left alone), return an owned ternary expression.
fn take_pure_cond_as_ternary(expr: &mut Expr) -> Option<Expr> {
    // Already ternary: nothing to rewrite at this node.
    if matches!(expr.kind, ExprKind::Ternary { .. }) {
        return None;
    }
    // Use shared classifier first (borrows).
    if pure_cond_arm_branches(expr).is_none() {
        return None;
    }
    match &mut expr.kind {
        ExprKind::If(i) => take_pure_if_as_ternary(i),
        ExprKind::Produce(inner) => take_pure_cond_as_ternary(inner),
        ExprKind::Block(b) => take_pure_block_as_ternary(b),
        _ => None,
    }
}

fn take_pure_if_as_ternary(i: &mut IfExpr) -> Option<Expr> {
    let then_p = single_produce_payload(&i.then)?;
    let ElseBranch::Block(eb) = i.else_.as_ref()? else {
        return None;
    };
    let else_p = single_produce_payload(eb)?;
    if !is_ternary_branch_expr(then_p) || !is_ternary_branch_expr(else_p) {
        return None;
    }
    let cond = std::mem::replace(
        &mut i.cond,
        Box::new(Expr {
            span: dummy_span(),
            kind: ExprKind::Bool(false),
        }),
    );
    let then_block = std::mem::replace(
        &mut i.then,
        Block {
            span: dummy_span(),
            items: vec![],
        },
    );
    let else_branch = i.else_.take()?;
    let ElseBranch::Block(else_block) = else_branch else {
        return None;
    };
    let then_inner = take_single_produce_owned(then_block)?;
    let else_inner = take_single_produce_owned(else_block)?;
    Some(Expr {
        span: dummy_span(),
        kind: ExprKind::Ternary {
            cond,
            then_branch: Box::new(then_inner),
            else_branch: Box::new(else_inner),
        },
    })
}

fn take_pure_block_as_ternary(b: &mut Block) -> Option<Expr> {
    match b.items.as_mut_slice() {
        [BlockItem::Expr(e)] => take_pure_cond_as_ternary(e),
        [BlockItem::Expr(if_e), BlockItem::Expr(prod_e)] => {
            let ExprKind::If(i) = &mut if_e.kind else {
                return None;
            };
            if i.else_.is_some() {
                return None;
            }
            let then_p = single_produce_payload(&i.then)?;
            let ExprKind::Produce(_) = &prod_e.kind else {
                return None;
            };
            if !is_ternary_branch_expr(then_p) {
                return None;
            }
            // Validate else payload purity before taking.
            let else_inner_ref = match &prod_e.kind {
                ExprKind::Produce(inner) if is_ternary_branch_expr(inner) => inner,
                _ => return None,
            };
            let _ = else_inner_ref;
            let cond = std::mem::replace(
                &mut i.cond,
                Box::new(Expr {
                    span: dummy_span(),
                    kind: ExprKind::Bool(false),
                }),
            );
            let then_block = std::mem::replace(
                &mut i.then,
                Block {
                    span: dummy_span(),
                    items: vec![],
                },
            );
            let then_inner = take_single_produce_owned(then_block)?;
            let else_inner = match std::mem::replace(&mut prod_e.kind, ExprKind::Bool(false)) {
                ExprKind::Produce(inner) => *inner,
                _ => return None,
            };
            Some(Expr {
                span: dummy_span(),
                kind: ExprKind::Ternary {
                    cond,
                    then_branch: Box::new(then_inner),
                    else_branch: Box::new(else_inner),
                },
            })
        }
        _ => None,
    }
}

fn take_single_produce_owned(block: Block) -> Option<Expr> {
    match block.items.as_slice() {
        [BlockItem::Expr(e)] => match &e.kind {
            ExprKind::Produce(_) => {}
            _ => return None,
        },
        _ => return None,
    }
    match block.items.into_iter().next() {
        Some(BlockItem::Expr(e)) => match e.kind {
            ExprKind::Produce(inner) => Some(*inner),
            _ => None,
        },
        _ => None,
    }
}

// ═══════════════════════════ span utilities ═══════════════════════════

/// Clear every nested span in a module while preserving all non-span data and
/// vector order. Crate-private comparator substrate for the formatter.
pub(crate) fn strip_spans(module: &mut Module) {
    for imp in &mut module.imports {
        strip_span(&mut imp.span);
        strip_string_lit(&mut imp.path);
        match &mut imp.kind {
            ImportKind::Plain => {}
            ImportKind::Alias(n) => strip_lower(n),
            ImportKind::Named(items) => {
                for item in items {
                    match item {
                        ImportItem::Type(n) | ImportItem::Ctor(n) => strip_upper(n),
                    }
                }
            }
        }
    }
    for decl in &mut module.decls {
        strip_decl(decl);
    }
}

fn strip_span(span: &mut Span) {
    span.start = 0;
    span.end = 0;
    // file id retained — equality of structure does not depend on it when both
    // sides come from the same file comparison path; zero the file too so
    // reconstructed candidates compare equal.
    span.file = crate::diag::FileId(0);
}

fn strip_lower(n: &mut LowerName) {
    strip_span(&mut n.span);
}

fn strip_upper(n: &mut UpperName) {
    strip_span(&mut n.span);
}

fn strip_string_lit(s: &mut StringLit) {
    strip_span(&mut s.span);
}

fn strip_doc(docs: &mut [DocLine]) {
    for d in docs {
        strip_span(&mut d.span);
    }
}

fn strip_decl(decl: &mut Decl) {
    match decl {
        Decl::Function(f) => {
            strip_span(&mut f.span);
            strip_doc(&mut f.doc);
            strip_lower(&mut f.name);
            for g in &mut f.generics {
                strip_upper(g);
            }
            for p in &mut f.params {
                strip_span(&mut p.span);
                strip_lower(&mut p.label);
                strip_type(&mut p.ty);
            }
            if let Some(rt) = &mut f.return_type {
                strip_type(rt);
            }
            strip_block(&mut f.body);
        }
        Decl::TypeAdt(t) => {
            strip_span(&mut t.span);
            strip_doc(&mut t.doc);
            strip_upper(&mut t.name);
            for g in &mut t.generics {
                strip_upper(g);
            }
            for c in &mut t.ctors {
                strip_ctor(c);
            }
        }
        Decl::TypeAbstract(t) => {
            strip_span(&mut t.span);
            strip_doc(&mut t.doc);
            strip_upper(&mut t.name);
            for g in &mut t.generics {
                strip_upper(g);
            }
            strip_type(&mut t.underlying);
        }
        Decl::TypeSubset(t) => {
            strip_span(&mut t.span);
            strip_doc(&mut t.doc);
            strip_upper(&mut t.name);
            for c in &mut t.ctors {
                strip_upper(c);
            }
            strip_type(&mut t.parent);
        }
        Decl::Let(l) => {
            strip_span(&mut l.span);
            strip_doc(&mut l.doc);
            strip_lower(&mut l.name);
            if let Some(a) = &mut l.annotation {
                strip_type(a);
            }
            strip_expr(&mut l.value);
        }
        Decl::Extern(e) => {
            strip_span(&mut e.span);
            strip_doc(&mut e.doc);
            strip_string_lit(&mut e.module);
            for f in &mut e.fns {
                strip_span(&mut f.span);
                strip_doc(&mut f.doc);
                strip_lower(&mut f.foreign_name);
                if let Some(r) = &mut f.rename {
                    strip_lower(r);
                }
                for g in &mut f.generics {
                    strip_upper(g);
                }
                for p in &mut f.params {
                    strip_span(&mut p.span);
                    strip_lower(&mut p.label);
                    strip_type(&mut p.ty);
                }
                strip_type(&mut f.return_type);
            }
        }
        Decl::Test(t) => {
            strip_span(&mut t.span);
            strip_doc(&mut t.doc);
            strip_string_lit(&mut t.name);
            strip_block(&mut t.body);
        }
    }
}

fn strip_ctor(c: &mut Ctor) {
    strip_span(&mut c.span);
    strip_upper(&mut c.name);
    match &mut c.kind {
        CtorKind::Shape(fields) => {
            for f in fields {
                strip_span(&mut f.span);
                strip_lower(&mut f.name);
                strip_type(&mut f.ty);
            }
        }
        CtorKind::Payload(t) => strip_type(t),
        CtorKind::Nullary => {}
    }
}

fn strip_type(t: &mut TypeExpr) {
    strip_span(&mut t.span);
    match &mut t.kind {
        TypeExprKind::Named { name, args } => {
            strip_upper(name);
            for a in args {
                strip_type(a);
            }
        }
        TypeExprKind::Void => {}
        TypeExprKind::Record(fields) => {
            for f in fields {
                strip_span(&mut f.span);
                strip_lower(&mut f.name);
                strip_type(&mut f.ty);
            }
        }
        TypeExprKind::Function { params, ret } => {
            for p in params {
                strip_type(p);
            }
            strip_type(ret);
        }
    }
}

fn strip_expr(e: &mut Expr) {
    strip_span(&mut e.span);
    match &mut e.kind {
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Bool(_)
        | ExprKind::Str(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => {}
        ExprKind::Template(t) => {
            if let Some(tag) = &mut t.tag {
                match tag {
                    TemplateTag::Bare(n) => strip_lower(n),
                    TemplateTag::Qualified { module, name } => {
                        strip_lower(module);
                        strip_lower(name);
                    }
                }
            }
            strip_span(&mut t.head.span);
            for (hole, text) in &mut t.rest {
                strip_expr(hole);
                strip_span(&mut text.span);
            }
        }
        ExprKind::Field { base, name } | ExprKind::OptField { base, name } => {
            strip_expr(base);
            strip_lower(name);
        }
        ExprKind::Index { base, index } => {
            strip_expr(base);
            strip_expr(index);
        }
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    RecordItem::Field { name, value } => {
                        strip_lower(name);
                        strip_expr(value);
                    }
                    RecordItem::Spread(v) => strip_expr(v),
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                strip_expr(&mut e.key);
                strip_expr(&mut e.value);
            }
        }
        ExprKind::List(els) => {
            for el in els {
                strip_expr(el);
            }
        }
        ExprKind::Call { callee, args } => {
            strip_expr(callee);
            for a in args {
                match a {
                    Arg::Labeled { label, value } => {
                        strip_lower(label);
                        strip_expr(value);
                    }
                    Arg::Bare(v) | Arg::Spread(v) => strip_expr(v),
                }
            }
        }
        ExprKind::Lambda { params, body } => {
            for p in params {
                strip_span(&mut p.span);
                strip_lower(&mut p.name);
                if let Some(a) = &mut p.annotation {
                    strip_type(a);
                }
            }
            strip_expr(body);
        }
        ExprKind::Block(b) => strip_block(b),
        ExprKind::If(i) => strip_if(i),
        ExprKind::Match {
            scrutinee,
            arms,
            style,
        } => {
            strip_expr(scrutinee);
            for arm in arms {
                strip_span(&mut arm.span);
                strip_pattern(&mut arm.pattern);
                if let Some(g) = &mut arm.guard {
                    strip_expr(g);
                }
                strip_expr(&mut arm.body);
            }
            // Surface form only: bar vs braces are equivalent for reparse
            // compare (formatter may rewrite over-budget bars to braces).
            *style = MatchStyle::Braced;
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            strip_expr(lhs);
            strip_expr(rhs);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            strip_expr(cond);
            strip_expr(then_branch);
            strip_expr(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => strip_expr(operand),
    }
}

fn strip_if(i: &mut IfExpr) {
    strip_expr(&mut i.cond);
    strip_block(&mut i.then);
    if let Some(e) = &mut i.else_ {
        match e {
            ElseBranch::Block(b) => strip_block(b),
            ElseBranch::If(inner) => strip_if(inner),
        }
    }
}

fn strip_block(b: &mut Block) {
    strip_span(&mut b.span);
    for item in &mut b.items {
        match item {
            BlockItem::Let(l) => {
                strip_span(&mut l.span);
                match &mut l.lhs {
                    LetLhs::Name(n) => strip_lower(n),
                    LetLhs::Record(r) => strip_record_pattern(r),
                    LetLhs::Ctor(c) => strip_ctor_pattern(c),
                }
                if let Some(a) = &mut l.annotation {
                    strip_type(a);
                }
                strip_expr(&mut l.value);
            }
            BlockItem::Expr(e) => strip_expr(e),
        }
    }
}

fn strip_pattern(p: &mut Pattern) {
    strip_span(&mut p.span);
    match &mut p.kind {
        PatternKind::Wildcard | PatternKind::Binding(_) | PatternKind::Literal(_) => {}
        PatternKind::Ctor(c) => strip_ctor_pattern(c),
        PatternKind::Record(r) => strip_record_pattern(r),
        PatternKind::List(l) => {
            for e in &mut l.elements {
                strip_pattern(e);
            }
            if let Some(r) = &mut l.rest {
                match r {
                    ListRest::Binding(n) => strip_lower(n),
                    ListRest::Wildcard(s) => strip_span(s),
                }
            }
        }
        PatternKind::As { inner, name } => {
            strip_pattern(inner);
            strip_lower(name);
        }
        PatternKind::Or(alts) => {
            for a in alts {
                strip_pattern(a);
            }
        }
    }
}

fn strip_ctor_pattern(c: &mut CtorPattern) {
    strip_span(&mut c.span);
    strip_upper(&mut c.ctor);
    for a in &mut c.args {
        match a {
            CtorPatternArg::Named { name, pattern } => {
                strip_lower(name);
                strip_pattern(pattern);
            }
            CtorPatternArg::Bare(p) => strip_pattern(p),
        }
    }
}

fn strip_record_pattern(r: &mut RecordPattern) {
    strip_span(&mut r.span);
    for f in &mut r.fields {
        match f {
            RecordFieldPattern::Pun(n) => strip_lower(n),
            RecordFieldPattern::Named { name, pattern } => {
                strip_lower(name);
                strip_pattern(pattern);
            }
        }
    }
}
