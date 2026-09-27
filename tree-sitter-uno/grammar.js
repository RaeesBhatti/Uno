/**
 * @file Tree-sitter grammar for the Uno programming language.
 * @author Uno contributors
 * @license MIT
 *
 * Spec: uno-spec.md §2 lexical, §3 types, §4 expressions, §5 functions,
 * §11 modules, §12.2 extern, §13.1 tests.
 *
 * External scanner (`src/scanner.c`): string/comment-aware free text inside
 * `<script>` / `<style>` so `"</script>"` in a JS string does not end the tag.
 *
 * ── Newline / continuation contract (uno-spec.md §2.4, DECISIONS.md) ──
 *
 * Compiler behavior (normative):
 *   - Newlines TERMINATE constructs (expressions and declarations).
 *   - Exactly one continuation rule: a line whose first token is one of
 *       |>  |?>  .  ?.  ??  |  +  -  *  /  %  ==  !=  <  <=  >  >=  &&  ||  =>
 *     continues the previous construct. `|` continues only `type` ADTs;
 *     the rest continue expressions. Nothing else continues.
 *   - Lexer emits Newline tokens; one post-pass deletes whole runs of
 *     Newlines before a continuation token (blank/comment lines do not
 *     interrupt). Parser Keep/Skip modes enforce separators.
 *
 * Tree-sitter approximation (deliberate, not full parity):
 *   - `extras` treats ALL whitespace (including newlines) and comments as
 *     ignorable. That means continuation forms with leading `|>` / `|` /
 *     operators on the next line parse cleanly (desired for highlighting),
 *     but statement-adjacent forms the compiler rejects (e.g. two `let`s
 *     on one line without a newline) may still be accepted here.
 *   - Full §2.4 Keep-mode termination would need significant Newline tokens
 *     and mode-aware rules — out of scope for editor structure parsing.
 *   - Corpus cases under "newline continuations" pin the continuation
 *     side: multi-line pipes, leading-`|` ADTs, and match arms across lines.
 */

/// <reference types="tree-sitter-cli/dsl" />
// @ts-check

const PREC = {
  // Higher = tighter. Spec §4.3 inverted for tree-sitter.
  // Ternary is looser than ||/&&/arith, tighter than pipes (R-TERNARY).
  lambda: 1, // =>
  pipe: 2, // |> |?>
  ternary: 3, // cond ? then : else (right)
  coalesce: 4, // ??  (right)
  or: 5, // ||
  and: 6, // &&
  eq: 7, // == !=
  rel: 8, // < <= > >=
  add: 9, // + -
  mul: 10, // * / %
  unary: 11, // ! - await try
  call: 12, // f()  .  ?.
};

/**
 * @param {RuleOrLiteral} rule
 */
function commaSep1(rule) {
  return seq(rule, repeat(seq(",", rule)), optional(","));
}

/**
 * @param {RuleOrLiteral} rule
 */
function commaSep(rule) {
  return optional(commaSep1(rule));
}

module.exports = grammar({
  name: "uno",

  // Whitespace (incl. newlines) + comments are extras — see file header for
  // the §2.4 tradeoff: continuation-friendly, not Keep-mode terminating.
  extras: ($) => [/\s/, $.line_comment, $.doc_comment],

  word: ($) => $.identifier,

  // R-JSX-EMBED: script/style body text (string/comment-aware close tags).
  // Aliased to `jsx_embed_text` in rules so queries stay one name.
  externals: ($) => [
    $._jsx_script_embed_text,
    $._jsx_style_embed_text,
  ],

  // Documented GLR conflicts only. Do not add silent resolve-by-order
  // conflicts; each entry is a real surface ambiguity from the spec.
  conflicts: ($) => [
    // `{` may open a block or a record until the first field is seen (§2.5).
    [$.block, $.record],
    // `{ x }` — block with identifier vs punned record field.
    [$._primary, $.record_field],
    // `Ctor(name)` — payload binding vs punned shape field.
    [$.binding_pattern, $.constructor_pattern_field],
    // `(x)` — parenthesized expression vs lambda parameter.
    [$._primary, $.lambda_parameter],
  ],

  rules: {
    // ── File ──────────────────────────────────────────────────────────
    source_file: ($) =>
      seq(optional($.shebang), repeat(choice($.import, $._declaration))),

    // ── Comments (§2.1) ────────────────────────────────────────────────
    // Kept out of `extras` so `#!` is only accepted before module items.
    shebang: (_) => token(seq("#!", /[^\r\n]*/)),
    doc_comment: (_) => token(seq("///", /[^\n]*/)),
    line_comment: (_) => token(seq("//", /[^\n]*/)),

    // ── Identifiers (§2.2) ─────────────────────────────────────────────
    identifier: (_) => /[a-z_][a-zA-Z0-9_]*/,
    type_identifier: (_) => /[A-Z][a-zA-Z0-9_]*/,
    discard: (_) => "_",

    // ── Literals (§2.3) ────────────────────────────────────────────────
    integer: (_) =>
      token(choice(/0x[0-9a-fA-F][0-9a-fA-F_]*/, /[0-9][0-9_]*/)),

    float: (_) =>
      token(
        choice(
          /[0-9][0-9_]*\.[0-9][0-9_]*([eE][+-]?[0-9][0-9_]*)?/,
          /[0-9][0-9_]*[eE][+-]?[0-9][0-9_]*/
        )
      ),

    string: ($) =>
      seq('"', repeat(choice($.string_content, $.escape_sequence)), '"'),

    string_content: (_) => token.immediate(prec(1, /[^"\\\n]+/)),

    escape_sequence: (_) =>
      token.immediate(choice(/\\[ntr\\"\\]/, /\\u\{[0-9a-fA-F]+\}/)),

    boolean: (_) => choice("true", "false"),

    // Unit type + value (R-VOID). Keyword form in both type and expression position.
    void: (_) => "void",

    // Templates (§2.3). The literal always starts with a backtick so it never
    // conflicts with field access. Tagged forms are `expr` + template, like JS.
    template: ($) =>
      seq(
        "`",
        repeat(choice($.template_chars, $.template_interpolation)),
        "`"
      ),

    // sql`…`  /  db.query`…`  — tag is any primary/call/field chain
    tagged_template: ($) =>
      prec(
        PREC.call,
        seq(
          field("tag", $._expression),
          field("template", $.template)
        )
      ),

    template_chars: (_) =>
      token.immediate(
        prec(1, /([^`$\\]+|\\[`$\\ntr]|\\u\{[0-9a-fA-F]+\}|\$[^{])+/)
      ),

    template_interpolation: ($) =>
      seq(
        token.immediate("${"),
        field("expression", $._expression),
        "}"
      ),

    // ── Imports (§11.1) ────────────────────────────────────────────────
    import: ($) =>
      choice(
        seq(
          "import",
          field("path", $.string),
          optional(seq("as", field("alias", $.identifier)))
        ),
        seq(
          "import",
          field("items", $.import_items),
          "from",
          field("path", $.string)
        )
      ),

    import_items: ($) => seq("{", commaSep($.import_item), "}"),

    import_item: ($) =>
      choice(
        seq("type", field("name", $.type_identifier)),
        field("name", $.type_identifier)
      ),

    // ── Declarations ───────────────────────────────────────────────────
    _declaration: ($) =>
      choice(
        $.function_declaration,
        $.type_declaration,
        $.let_declaration,
        $.extern_declaration,
        $.test_declaration,
        $.law_declaration,
        $.proof_declaration
      ),

    function_declaration: ($) =>
      seq(
        optional("export"),
        optional("async"),
        "function",
        field("name", $.identifier),
        optional(field("type_parameters", $.type_parameters)),
        field("parameters", $.parameter_list),
        optional(seq(":", field("return_type", $._type_expression))),
        field("body", $.block)
      ),

    parameter_list: ($) => seq("(", commaSep($.parameter), ")"),

    parameter: ($) =>
      seq(
        field("name", $.identifier),
        optional(seq(":", field("type", $._type_expression)))
      ),

    type_parameters: ($) =>
      seq("<", commaSep1(field("name", $.type_identifier)), ">"),

    type_declaration: ($) =>
      seq(
        optional("export"),
        "type",
        optional(field("linear", "=")),
        field("name", $.type_identifier),
        optional(field("type_parameters", $.type_parameters)),
        "=",
        field("body", $._type_declaration_body)
      ),

    // ADT forms and subset forms first (more specific), then abstract / recovery types.
    _type_declaration_body: ($) =>
      choice($.adt_body, $.subset_body, $._type_expression),

    adt_body: ($) =>
      choice(
        // Leading-pipe form: | Ctor | Ctor
        seq("|", $.data_constructor, repeat(seq("|", $.data_constructor))),
        // First constructor (nullary or with args), then at least one more via |
        seq(
          $.data_constructor,
          "|",
          $.data_constructor,
          repeat(seq("|", $.data_constructor))
        ),
        // Single constructor with payload/shape args: User(name: String)
        $.data_constructor_with_args
      ),

    // R-ADT-SUBSET: `type Name = { Ctor, … } of Parent`
    // Constructor names are PascalCase (`type_identifier`). Must beat
    // `record_type` (`{ field: Type }` with camelCase field names).
    // `of` is a contextual keyword (same as import `from`).
    subset_body: ($) =>
      seq(
        "{",
        field("name", $.type_identifier),
        repeat(seq(",", field("name", $.type_identifier))),
        optional(","),
        "}",
        "of",
        field("parent", $._type_expression)
      ),

    data_constructor: ($) =>
      choice($.data_constructor_with_args, field("name", $.type_identifier)),

    data_constructor_with_args: ($) =>
      seq(
        field("name", $.type_identifier),
        "(",
        optional(
          choice(
            // Shape: name: Type, …
            commaSep1($.constructor_field),
            // Payload: single unnamed type Some(T)
            field("payload", $._type_expression)
          )
        ),
        ")"
      ),

    // R-PRIVATE-FIELD: optional `private` before the field name.
    constructor_field: ($) =>
      seq(
        optional("private"),
        field("name", $.identifier),
        ":",
        field("type", $._type_expression)
      ),

    let_declaration: ($) =>
      seq(
        optional("export"),
        "let",
        field("name", $.identifier),
        optional(seq(":", field("type", $._type_expression))),
        "=",
        field("value", $._expression)
      ),

    extern_declaration: ($) =>
      seq(
        "extern",
        field("path", $.string),
        choice(
          seq("{", repeat($.extern_function), "}"),
          seq(
            "for",
            field("target", choice("web", "posix")),
            "implements",
            "{",
            repeat($.extern_implementation),
            "}"
          ),
          seq(
            "for",
            field("target", "posix"),
            "{",
            repeat(choice(
              $.extern_posix_type,
              $.extern_posix_function_type,
              $.extern_posix_storage,
              $.extern_posix_view,
              $.extern_posix_constant,
              $.extern_posix_callback,
              $.extern_posix_function
            )),
            "}"
          )
        )
      ),

    extern_implementation: ($) =>
      seq(
        field("foreign_name", choice($.identifier, $.string)),
        optional(seq("as", field("name", $.identifier)))
      ),

    extern_posix_type: ($) =>
      seq(
        "type",
        field("foreign_name", choice($.identifier, $.type_identifier, $.string)),
        "as",
        optional(field("linear", "=")),
        field("name", $.type_identifier),
        optional(field("carrier", $.extern_posix_carrier))
      ),

    extern_posix_carrier: ($) =>
      seq(
        "(",
        field("name", $.identifier),
        ":",
        field("type", alias("Int", $.type_identifier)),
        ")"
      ),

    extern_posix_storage: ($) =>
      seq(
        "storage",
        field("foreign_name", choice($.identifier, $.type_identifier, $.string)),
        optional(field("dynamic", "array")),
        "as",
        field("linear", "="),
        field("name", $.type_identifier),
        "{",
        repeat(choice($.extern_posix_layout, $.extern_posix_storage_operation)),
        "}"
      ),

    extern_posix_layout: ($) =>
      seq(
        "layout",
        "{",
        commaSep1($.extern_posix_layout_field),
        "}"
      ),

    extern_posix_layout_field: ($) =>
      seq(
        field("foreign_name", $.string),
        ":",
        field("type", $.extern_posix_type_expression)
      ),

    extern_posix_storage_operation: ($) =>
      choice(
        seq(
          field("operation", choice("zeroed", "address", "end")),
          "as",
          field("name", $.identifier),
          field("parameters", $.extern_posix_parameter_list),
          ":",
          field("return_type", $.extern_posix_type_expression)
        ),
        seq(
          field("operation", choice("get", "set", "take")),
          choice(
            seq(field("selector", $.string), "at", "index"),
            field("selector", $.extern_posix_storage_selector)
          ),
          "as",
          field("name", $.identifier),
          field("parameters", $.extern_posix_parameter_list),
          ":",
          field("return_type", $.extern_posix_type_expression)
        )
      ),

    extern_posix_function_type: ($) =>
      seq(
        "function",
        "type",
        field("foreign_name", choice($.identifier, $.type_identifier, $.string)),
        "as",
        optional(field("linear", "=")),
        field("name", $.type_identifier),
        "{",
        repeat($.extern_posix_function_operation),
        "}"
      ),

    extern_posix_function_operation: ($) =>
      seq(
        field("operation", choice("symbol", "call", "end")),
        "as",
        field("name", $.identifier),
        field("parameters", $.extern_posix_parameter_list),
        ":",
        field("return_type", $.extern_posix_type_expression)
      ),

    extern_posix_callback: ($) =>
      seq(
        "callback",
        field("type", $.type_identifier),
        "as",
        field("name", $.identifier),
        "implements",
        field("implementation", $.identifier)
      ),

    extern_posix_storage_selector: ($) =>
      choice("value", "index", $.string, $.integer),

    extern_posix_view: ($) =>
      seq(
        "view",
        field("foreign_name", choice($.identifier, $.type_identifier, $.string)),
        "as",
        field("name", $.type_identifier),
        "{",
        repeat($.extern_posix_view_operation),
        "}"
      ),

    extern_posix_view_operation: ($) =>
      choice(
        seq(
          field("operation", choice("get", "set")),
          field("selector", choice("value", "index", $.string)),
          "as",
          field("name", $.identifier),
          field("parameters", $.extern_posix_parameter_list),
          ":",
          field("return_type", $.extern_posix_type_expression)
        ),
        seq(
          field("operation", choice("offset", "interpret")),
          "as",
          field("name", $.identifier),
          field("parameters", $.extern_posix_parameter_list),
          ":",
          field("return_type", $.extern_posix_type_expression)
        )
      ),

    extern_posix_constant: ($) =>
      seq(
        field("kind", choice("constant", "variable")),
        field("foreign_name", choice($.identifier, $.type_identifier, $.string)),
        "as",
        field("name", $.identifier),
        ":",
        field("type", $.extern_posix_type_expression)
      ),

    extern_posix_type_expression: ($) =>
      seq(optional(field("linear", "=")), field("type", $._type)),

    extern_posix_function: ($) =>
      seq(
        "function",
        field("foreign_name", choice($.identifier, $.string)),
        optional(seq("as", field("name", $.identifier))),
        field("parameters", $.extern_posix_parameter_list),
        optional(seq(
          ":",
          field("return_type", $.extern_posix_type_expression)
        )),
        optional(field("abi", $.extern_posix_where))
      ),

    extern_posix_where: ($) =>
      seq(
        "where",
        "{",
        repeat(choice(
          $.extern_posix_parameter_mapping,
          $.extern_posix_return_mapping,
          $.extern_posix_failure_mapping
        )),
        "}"
      ),

    extern_posix_parameter_mapping: ($) =>
      seq(
        field("parameter", $.identifier),
        ":",
        field("passing", choice("borrowedCString", "borrowedBytes"))
      ),

    extern_posix_return_mapping: ($) =>
      seq("return", ":", field("type", $.string)),

    extern_posix_failure_mapping: ($) =>
      seq(
        "failure",
        ":",
        field("predicate", choice("negative", "minusOne", "nonzero", "null")),
        "(",
        "errno",
        ")"
      ),

    extern_posix_parameter_list: ($) =>
      seq("(", commaSep($.extern_posix_parameter), ")"),

    extern_posix_parameter: ($) =>
      seq(
        field("name", $.identifier),
        ":",
        optional(field("borrow", "*")),
        field("type", $.extern_posix_type_expression)
      ),

    extern_function: ($) =>
      seq(
        "function",
        field("foreign_name", $.identifier),
        optional(seq("as", field("name", $.identifier))),
        optional(field("type_parameters", $.type_parameters)),
        field("parameters", $.parameter_list),
        optional(seq(":", field("return_type", $._type_expression)))
      ),

    test_declaration: ($) =>
      seq(
        optional("async"),
        "test",
        field("name", $.string),
        field("body", $.block)
      ),

    // Proof-only declarations. These spellings stay contextual: the same
    // lowercase words remain ordinary identifiers outside these productions.
    law_declaration: ($) =>
      seq(
        optional("export"),
        "law",
        field("name", $.identifier),
        field("parameters", $.parameter_list),
        ":",
        field("claim", $._expression)
      ),

    proof_declaration: ($) =>
      seq(
        "proof",
        field("target", $.proof_target),
        field("parameters", $.parameter_list),
        field("body", $.proof_block)
      ),

    proof_target: ($) =>
      choice(
        prec(
          1,
          seq(
            field("module", $.identifier),
            ".",
            field("name", $.identifier)
          )
        ),
        field("name", $.identifier)
      ),

    proof_block: ($) => seq("{", field("step", $.proof_step), "}"),

    proof_step: ($) =>
      choice(
        $.proof_match,
        $.proof_use,
        $.proof_calc,
        $.proof_by_definition,
        $.proof_by_congruence,
        $.proof_by_use
      ),

    proof_match: ($) =>
      seq(
        "match",
        field("value", $._expression),
        "{",
        commaSep1($.proof_match_arm),
        "}"
      ),

    proof_match_arm: ($) =>
      seq(
        field("pattern", $._pattern),
        "=>",
        field("body", $.proof_step)
      ),

    proof_by_definition: ($) => seq("by", "definition"),

    proof_by_congruence: ($) =>
      seq(
        "by",
        "congruence",
        "(",
        "using",
        ":",
        field("law", $.call_expression),
        ")"
      ),

    proof_by_use: ($) => seq("by", field("call", $.proof_use)),

    proof_use: ($) =>
      prec(
        PREC.call + 1,
        choice(
          alias($._proof_calc_call, $.call_expression),
          $.call_expression
        )
      ),

    // In proof-step position `calc` is also the name of a law. The literal
    // keyword token wins over the generic identifier there, so retain this
    // explicit call-shaped alternative alongside the contextual calc block.
    _proof_calc_call: ($) =>
      seq(
        field("function", alias("calc", $.identifier)),
        field("arguments", $.arguments)
      ),

    // A calc equality is a separator at this level, not an expression
    // equality. This expression ladder mirrors Uno's operators except for
    // top-level `==`; parenthesized expressions still use the normal grammar.
    proof_expression: ($) =>
      choice($.proof_lambda_expression, $._proof_expression_pipe),

    proof_lambda_expression: ($) =>
      prec.right(
        PREC.lambda,
        seq(
          $.lambda_parameters,
          "=>",
          field("body", $.proof_expression)
        )
      ),

    _proof_expression_pipe: ($) =>
      choice($.proof_pipe_expression, $._proof_expression_ternary),

    proof_pipe_expression: ($) =>
      prec.left(
        PREC.pipe,
        seq(
          field("left", $._proof_expression_pipe),
          field("operator", choice("|>", "|?>")),
          field("right", $._proof_expression_ternary)
        )
      ),

    _proof_expression_ternary: ($) =>
      choice($.proof_ternary_expression, $._proof_expression_coalesce),

    proof_ternary_expression: ($) =>
      prec.right(
        PREC.ternary,
        seq(
          field("condition", $._proof_expression_coalesce),
          "?",
          field("consequence", $.proof_expression),
          ":",
          field("alternative", $._proof_expression_ternary)
        )
      ),

    _proof_expression_coalesce: ($) =>
      choice($.proof_binary_expression, $._proof_expression_unary),

    proof_binary_expression: ($) => {
      /** @type {[string, number, "left"|"right"][]} */
      const table = [
        ["??", PREC.coalesce, "right"],
        ["||", PREC.or, "left"],
        ["&&", PREC.and, "left"],
        ["!=", PREC.eq, "left"],
        ["<", PREC.rel, "left"],
        ["<=", PREC.rel, "left"],
        [">", PREC.rel, "left"],
        [">=", PREC.rel, "left"],
        ["+", PREC.add, "left"],
        ["-", PREC.add, "left"],
        ["*", PREC.mul, "left"],
        ["/", PREC.mul, "left"],
        ["%", PREC.mul, "left"],
      ];
      return choice(
        ...table.map(([op, precedence, assoc]) => {
          const builder = assoc === "right" ? prec.right : prec.left;
          return builder(
            precedence,
            seq(
              field("left", $._proof_expression_coalesce),
              field("operator", op),
              field("right", $._proof_expression_coalesce)
            )
          );
        })
      );
    },

    _proof_expression_unary: ($) =>
      choice($.proof_unary_expression, $._proof_expression_call),

    proof_unary_expression: ($) =>
      prec.right(
        PREC.unary,
        seq(
          field("operator", choice("!", "-", "*", "await", "try")),
          field("argument", $._proof_expression_unary)
        )
      ),

    _proof_expression_call: ($) => $._expression_call,

    proof_calc: ($) =>
      seq(
        "calc",
        "{",
        field("start", $.proof_expression),
        repeat1($.proof_calc_step),
        "}"
      ),

    proof_calc_step: ($) =>
      seq(
        "==",
        field("value", $._expression),
        field(
          "reason",
          choice(
            $.proof_by_definition,
            $.proof_by_congruence,
            $.proof_by_use,
            $.proof_use
          )
        )
      ),

    // ── Types ──────────────────────────────────────────────────────────
    // R-RECORD-VALUE-ONLY: written `{ field: Type }` is illegal in Uno types
    // (typecheck E0632). `record_type` remains in the grammar so the editor
    // still builds a tree for recovery/highlights; queries paint it as error.
    _type: ($) =>
      choice($.type_constructor, $.record_type, $.function_type, $.void),

    // Linearity is a property of a use of a type, not a separate nominal
    // type. Keep this rule anonymous so existing editor queries continue to
    // see the underlying type node directly.
    _type_expression: ($) =>
      seq(optional(field("linear", "=")), $._type),

    type_constructor: ($) =>
      prec.right(
        seq(
          field("name", $.type_identifier),
          optional(field("arguments", $.type_arguments))
        )
      ),

    type_arguments: ($) => seq("<", commaSep1($._type_expression), ">"),

    record_type: ($) => seq("{", commaSep($.record_type_field), "}"),

    record_type_field: ($) =>
      seq(field("name", $.identifier), ":", field("type", $._type_expression)),

    function_type: ($) =>
      prec.right(
        seq(
          "(",
          commaSep($._type_expression),
          ")",
          "=>",
          field("return", $._type_expression)
        )
      ),

    // ── Expressions ────────────────────────────────────────────────────
    // Layered so unary/binary/call conflicts resolve by precedence.
    // Spec §4.3 tightest→loosest inverted for tree-sitter (higher = tighter).
    _expression: ($) => choice($.lambda_expression, $._expression_pipe),

    // Pipes |> |?>  (looser than ternary)
    _expression_pipe: ($) => choice($.pipe_expression, $._expression_ternary),

    pipe_expression: ($) =>
      prec.left(
        PREC.pipe,
        seq(
          field("left", $._expression_pipe),
          field("operator", choice("|>", "|?>")),
          field("right", $._expression_ternary)
        )
      ),

    // cond ? then : else  (R-TERNARY; right-assoc)
    _expression_ternary: ($) =>
      choice($.ternary_expression, $._expression_coalesce),

    ternary_expression: ($) =>
      prec.right(
        PREC.ternary,
        seq(
          field("condition", $._expression_coalesce),
          "?",
          field("consequence", $._expression),
          ":",
          field("alternative", $._expression_ternary)
        )
      ),

    // ?? right-assoc
    _expression_coalesce: ($) =>
      choice($.binary_expression, $._expression_or),

    // Binary operators via one rule with prec levels
    binary_expression: ($) => {
      /** @type {[string, number, "left"|"right"][]} */
      const table = [
        ["??", PREC.coalesce, "right"],
        ["||", PREC.or, "left"],
        ["&&", PREC.and, "left"],
        ["==", PREC.eq, "left"],
        ["!=", PREC.eq, "left"],
        ["<", PREC.rel, "left"],
        ["<=", PREC.rel, "left"],
        [">", PREC.rel, "left"],
        [">=", PREC.rel, "left"],
        ["+", PREC.add, "left"],
        ["-", PREC.add, "left"],
        ["*", PREC.mul, "left"],
        ["/", PREC.mul, "left"],
        ["%", PREC.mul, "left"],
      ];
      return choice(
        ...table.map(([op, precedence, assoc]) => {
          const builder = assoc === "right" ? prec.right : prec.left;
          return builder(
            precedence,
            seq(
              field("left", $._expression_coalesce),
              field("operator", op),
              field("right", $._expression_coalesce)
            )
          );
        })
      );
    },

    // Intermediate aliases used only so binary can sit above unary
    _expression_or: ($) => $._expression_unary,

    _expression_unary: ($) => choice($.unary_expression, $._expression_call),

    unary_expression: ($) =>
      prec.right(
        PREC.unary,
        seq(
          field("operator", choice("!", "-", "*", "await", "try")),
          field("argument", $._expression_unary)
        )
      ),

    // Prefix try also allows a full pipe operand (compiler uses min_bp 0).
    // Represented as unary_expression with operator try for highlighting.

    // Calls, field access, index, tagged templates (tightest)
    _expression_call: ($) =>
      choice(
        $.call_expression,
        $.tagged_template,
        $.field_access,
        $.optional_field_access,
        $.index_expression,
        $._primary
      ),

    // No turbofish / call-site type args — keeps `<` free for comparisons.
    // Type applications only appear in type position (`type_constructor`).
    call_expression: ($) =>
      prec(
        PREC.call,
        seq(
          field("function", $._expression_call),
          field("arguments", $.arguments)
        )
      ),

    arguments: ($) => seq("(", commaSep($._argument), ")"),

    _argument: ($) =>
      choice(
        $.labeled_argument,
        field("value", $._expression),
        seq("..", field("spread", $._expression))
      ),

    labeled_argument: ($) =>
      seq(field("label", $.identifier), ":", field("value", $._expression)),

    field_access: ($) =>
      prec(
        PREC.call,
        seq(
          field("object", $._expression_call),
          ".",
          field("field", $.identifier)
        )
      ),

    optional_field_access: ($) =>
      prec(
        PREC.call,
        seq(
          field("object", $._expression_call),
          "?.",
          field("field", $.identifier)
        )
      ),

    // `base[index]` — Dict/record dynamic get (R-RECORD-INDEX / R-DICT-LITERAL).
    index_expression: ($) =>
      prec(
        PREC.call,
        seq(
          field("object", $._expression_call),
          "[",
          field("index", $._expression),
          "]"
        )
      ),

    tagged_template: ($) =>
      prec(
        PREC.call,
        seq(field("tag", $._expression_call), field("template", $.template))
      ),

    lambda_expression: ($) =>
      prec.right(
        PREC.lambda,
        seq(
          field("parameters", $.lambda_parameters),
          "=>",
          field("body", $._expression)
        )
      ),

    lambda_parameters: ($) => seq("(", commaSep($.lambda_parameter), ")"),

    lambda_parameter: ($) =>
      seq(
        field("name", choice($.identifier, $.discard)),
        optional(seq(":", field("type", $._type_expression)))
      ),

    if_expression: ($) =>
      prec.right(
        seq(
          "if",
          "(",
          field("condition", $._expression),
          ")",
          field("consequence", $.block),
          optional(
            seq(
              "else",
              field("alternative", choice($.block, $.if_expression))
            )
          )
        )
      ),

    // Braced: `match e { arm, … }` or bar-form: `match e | arm | arm` (R-MATCH-BARS).
    // prec.right: nested bar-matches greedily absorb following `| arm` tokens
    // (same as the compiler); prefer continuing arms over ending the match.
    match_expression: ($) =>
      prec.right(
        seq(
          "match",
          field("value", $._expression),
          choice(
            seq(
              "{",
              optional(
                seq(
                  $.match_arm,
                  repeat(seq(optional(","), $.match_arm)),
                  optional(",")
                )
              ),
              "}"
            ),
            seq("|", $.match_arm, repeat(seq("|", $.match_arm)))
          )
        )
      ),

    match_arm: ($) =>
      seq(
        field("pattern", $._pattern),
        optional(seq("if", field("guard", $._expression))),
        "=>",
        field("body", $._expression)
      ),

    return_expression: ($) =>
      prec.right(seq("return", field("argument", $._expression))),

    // Expression-block / match-arm result (R-PRODUCE). Same shape as `return`.
    produce_expression: ($) =>
      prec.right(seq("produce", field("argument", $._expression))),

    panic_expression: ($) =>
      seq("panic", "(", field("argument", $._expression), ")"),

    inspect_expression: ($) =>
      seq("inspect", "(", field("argument", $._expression), ")"),

    _primary: ($) =>
      choice(
        $.parenthesized_expression,
        $.block,
        $.record,
        $.list,
        $.template,
        $.if_expression,
        $.match_expression,
        $.return_expression,
        $.produce_expression,
        $.panic_expression,
        $.inspect_expression,
        // R-JSX: elements / fragments as primaries (desugar in compiler).
        $.jsx_element,
        $.jsx_self_closing_element,
        $.jsx_fragment,
        $.integer,
        $.float,
        $.string,
        $.boolean,
        $.void,
        $.identifier,
        $.type_identifier
      ),

    // ── JSX (R-JSX / R-JSX-TEXT / R-JSX-EMBED) ──
    // Host free text + `${expr}` / nested tags (attrs still use `{expr}`).
    // script/style: dedicated nodes for language injection.

    jsx_element: ($) =>
      prec(
        PREC.call,
        choice(
          $.jsx_script_element,
          $.jsx_style_element,
          seq(
            field("open", $.jsx_opening_element),
            field("children", repeat($._jsx_child)),
            field("close", $.jsx_closing_element)
          )
        )
      ),

    jsx_self_closing_element: ($) =>
      prec(
        PREC.call,
        seq(
          "<",
          field("name", $._jsx_element_name),
          repeat(field("attribute", $.jsx_attribute)),
          "/>"
        )
      ),

    jsx_fragment: ($) =>
      prec(
        PREC.call,
        seq("<>", field("children", repeat($._jsx_child)), "</>")
      ),

    jsx_opening_element: ($) =>
      seq(
        "<",
        field("name", $._jsx_element_name),
        repeat(field("attribute", $.jsx_attribute)),
        ">"
      ),

    jsx_closing_element: ($) =>
      seq("</", field("name", $._jsx_element_name), ">"),

    // Prefer these over generic jsx_element so free text is not forced into
    // normal children. Body text uses the external scanner (string/comment-
    // aware `</script>` / `</style>`, Uno `${…}` splices).
    jsx_script_element: ($) =>
      prec(
        PREC.call + 1,
        seq(
          "<",
          field("name", alias(token(prec(2, "script")), $.identifier)),
          repeat(field("attribute", $.jsx_attribute)),
          ">",
          // Outer alias → jsx_embed_body for queries/injections.
          field("body", optional(alias($._jsx_script_body, $.jsx_embed_body))),
          "</",
          alias(token(prec(2, "script")), $.identifier),
          ">"
        )
      ),

    jsx_style_element: ($) =>
      prec(
        PREC.call + 1,
        seq(
          "<",
          field("name", alias(token(prec(2, "style")), $.identifier)),
          repeat(field("attribute", $.jsx_attribute)),
          ">",
          field("body", optional(alias($._jsx_style_body, $.jsx_embed_body))),
          "</",
          alias(token(prec(2, "style")), $.identifier),
          ">"
        )
      ),

    // Hidden rules: text tokens aliased to jsx_embed_text for queries.
    _jsx_script_body: ($) =>
      repeat1(
        choice(
          alias($._jsx_script_embed_text, $.jsx_embed_text),
          $.jsx_splice
        )
      ),

    _jsx_style_body: ($) =>
      repeat1(
        choice(
          alias($._jsx_style_embed_text, $.jsx_embed_text),
          $.jsx_splice
        )
      ),

    // R-JSX-EMBED splice: Uno expression inside `${…}`.
    jsx_splice: ($) =>
      seq("${", field("expression", $._expression), "}"),

    _jsx_element_name: ($) => choice($.identifier, $.type_identifier),

    // `class`, `data-id`, `aria-label`, …
    jsx_attribute_name: (_) =>
      token(prec(1, /[a-z_][a-zA-Z0-9_]*(-[a-zA-Z0-9_]+)*/)),

    jsx_attribute: ($) =>
      seq(
        field("name", $.jsx_attribute_name),
        optional(
          seq(
            "=",
            field(
              "value",
              choice($.string, $.jsx_expression)
            )
          )
        )
      ),

    jsx_expression: ($) =>
      seq("{", field("expression", $._expression), "}"),

    _jsx_child: ($) =>
      choice(
        $.jsx_element,
        $.jsx_self_closing_element,
        $.jsx_fragment,
        $.jsx_splice,
        // Free text (R-JSX-TEXT); approximate token — compiler is authoritative.
        // Child injection is `${…}` only; `jsx_expression` is attrs only.
        $.jsx_text
      ),

    // Host free text between tags / holes (not used inside script/style embeds).
    jsx_text: (_) => token(prec(-1, /([^<{$\n]|\$[^{]|\\\$)+/)),

    parenthesized_expression: ($) =>
      seq("(", field("expression", $._expression), ")"),

    // Blocks (§2.5, §4.2): newline-separated lets / expressions.
    // Every item is a statement; the last expression is the block value.
    block: ($) => seq("{", repeat($._block_item), "}"),

    _block_item: ($) => choice($.let_statement, $._expression),

    let_statement: ($) =>
      seq(
        "let",
        field("pattern", $._pattern),
        optional(seq(":", field("type", $._type_expression))),
        "=",
        field("value", $._expression)
      ),

    // Records / maps: { x: 1, ...rest } / { "a": 1, 2: "x" } / {} / punned { x }
    // Prefer record when first interior looks like a field (dynamic prec).
    // Expression keys (string/int/bool/paren) are `map_entry` (R-DICT-LITERAL).
    record: ($) =>
      prec.dynamic(
        1,
        seq(
          "{",
          optional(
            seq(
              $._record_item,
              repeat(seq(",", $._record_item)),
              optional(",")
            )
          ),
          "}"
        )
      ),

    _record_item: ($) =>
      choice(
        $.record_field,
        $.map_entry,
        seq("...", field("spread", $._expression))
      ),

    // Identifier fields (static record): `name: value` or pun `name`.
    record_field: ($) =>
      seq(
        field("name", $.identifier),
        optional(seq(":", field("value", $._expression)))
      ),

    // Expression keys (map / untyped record-from-literals): `"a": v`, `1: v`, …
    // Keys limited so `ident: v` stays `record_field` (no GLR fight).
    map_entry: ($) =>
      seq(
        field(
          "key",
          choice(
            $.string,
            $.integer,
            $.float,
            $.boolean,
            $.parenthesized_expression
          )
        ),
        ":",
        field("value", $._expression)
      ),

    list: ($) =>
      seq(
        "[",
        optional(
          seq(
            $._list_item,
            repeat(seq(",", $._list_item)),
            optional(",")
          )
        ),
        "]"
      ),

    _list_item: ($) =>
      choice(
        field("element", $._expression),
        seq("...", field("spread", $._expression))
      ),

    // ── Patterns (§4.5 / R-OR-PATTERN) ─────────────────────────────────
    // Precedence (higher = tighter): as > or (Rust-style). Or is outermost.
    _pattern: ($) =>
      choice(
        $.or_pattern,
        $.as_pattern,
        $.wildcard_pattern,
        $.binding_pattern,
        $.literal_pattern,
        $.constructor_pattern,
        $.record_pattern,
        $.list_pattern
      ),

    /// `p | q | …` — arm matches if any alternative matches. Left-assoc.
    or_pattern: ($) =>
      prec.left(
        0,
        seq(field("left", $._pattern), "|", field("right", $._pattern))
      ),

    wildcard_pattern: ($) => $.discard,

    binding_pattern: ($) => field("name", $.identifier),

    literal_pattern: ($) => choice($.integer, $.string, $.boolean, $.void),

    constructor_pattern: ($) =>
      prec.right(
        seq(
          field("name", $.type_identifier),
          optional(
            seq(
              "(",
              optional(
                choice(
                  commaSep1($.constructor_pattern_field),
                  field("payload", $._pattern)
                )
              ),
              ")"
            )
          )
        )
      ),

    constructor_pattern_field: ($) =>
      choice(
        // Punned shape field, or bare binding mistaken for field — both lower.
        // With colon: w: width
        seq(field("name", $.identifier), ":", field("pattern", $._pattern)),
        // Punned: radius
        field("name", $.identifier)
      ),

    record_pattern: ($) => seq("{", commaSep($.record_pattern_field), "}"),

    record_pattern_field: ($) =>
      choice(
        seq(field("name", $.identifier), ":", field("pattern", $._pattern)),
        field("name", $.identifier)
      ),

    list_pattern: ($) =>
      seq(
        "[",
        optional(
          seq(
            $._list_pattern_item,
            repeat(seq(",", $._list_pattern_item)),
            optional(",")
          )
        ),
        "]"
      ),

    _list_pattern_item: ($) =>
      choice(
        $._pattern,
        seq("...", field("rest", choice($.identifier, $.discard)))
      ),

    /// `p as name` — binds tighter than or-pattern.
    as_pattern: ($) =>
      prec.right(
        1,
        seq(field("pattern", $._pattern), "as", field("name", $.identifier))
      ),
  },
});
