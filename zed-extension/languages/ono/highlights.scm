; Syntax highlighting for Ono (Zed / nvim compatible)
;
; Capture order: broad bases first, then specific overrides so themes that
; prefer the last matching capture still see function/constructor/param
; styles instead of plain variable/type.

; ── Comments ────────────────────────────────────────────────────────────
(line_comment) @comment
(doc_comment) @comment.doc

; ── Literals ────────────────────────────────────────────────────────────
(integer) @number
(float) @number
(boolean) @boolean
(string) @string
(string_content) @string
(escape_sequence) @string.escape
(template) @string
(template_chars) @string
(template_interpolation
  "${" @punctuation.special
  "}" @punctuation.special)

; ── Keywords (base + refined) ───────────────────────────────────────────
[
  "let"
  "function"
  "type"
  "export"
  "import"
  "from"
  "as"
  "if"
  "else"
  "match"
  "return"
  "async"
  "await"
  "extern"
  "test"
  "panic"
  "assert"
  "inspect"
] @keyword

[
  "import"
  "export"
  "from"
  "as"
] @keyword.import

[
  "function"
  "type"
  "extern"
  "test"
  "let"
] @keyword.function

[
  "if"
  "else"
  "match"
  "return"
  "async"
  "await"
] @keyword.control

[
  "panic"
  "assert"
  "inspect"
] @keyword.exception

; ── Operators ───────────────────────────────────────────────────────────
[
  "!"
  "-"
  "+"
  "*"
  "/"
  "%"
  "=="
  "!="
  "<"
  "<="
  ">"
  ">="
  "&&"
  "||"
  "??"
  "|>"
  "|?>"
  "?"
  "?."
  "=>"
  "="
  "..."
  ".."
  "|"
] @operator

; ── Punctuation ─────────────────────────────────────────────────────────
[
  "("
  ")"
  "["
  "]"
  "{"
  "}"
] @punctuation.bracket

[
  ","
  ":"
  "."
] @punctuation.delimiter

; ── Base names (overridden below) ───────────────────────────────────────
(identifier) @variable
(type_identifier) @type
(discard) @comment.unused

; Builtin type names (still types; themes may restyle)
((type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|Task|Decoder|JsonValue|Done)$"))

; ── Types (explicit type positions) ─────────────────────────────────────
(type_declaration name: (type_identifier) @type)
(type_constructor name: (type_identifier) @type)
(type_parameters name: (type_identifier) @type)
(parameter type: (_) @type)
(lambda_parameter type: (_) @type)
(function_declaration return_type: (_) @type)
(extern_function return_type: (_) @type)
(let_declaration type: (_) @type)
(let_statement type: (_) @type)
(function_type return: (_) @type)

; ── Constructors (defs, patterns, expressions) ──────────────────────────
(data_constructor name: (type_identifier) @constructor)
(data_constructor_with_args name: (type_identifier) @constructor)
(constructor_pattern name: (type_identifier) @constructor)

; Constructor calls: Some(x), Response(status: …), Ok(1)
(call_expression function: (type_identifier) @constructor)

; Bare nullary constructors in expression slots: None, Get, Red, …
(let_declaration value: (type_identifier) @constructor)
(let_statement value: (type_identifier) @constructor)
(match_arm body: (type_identifier) @constructor)
(labeled_argument value: (type_identifier) @constructor)
(arguments (type_identifier) @constructor)
(list (type_identifier) @constructor)
(record_field value: (type_identifier) @constructor)
(binary_expression
  left: (type_identifier) @constructor)
(binary_expression
  right: (type_identifier) @constructor)
(pipe_expression
  left: (type_identifier) @constructor)
(pipe_expression
  right: (type_identifier) @constructor)
(return_expression
  argument: (type_identifier) @constructor)
(parenthesized_expression
  expression: (type_identifier) @constructor)
(propagation_expression
  argument: (type_identifier) @constructor)
(unary_expression
  argument: (type_identifier) @constructor)
(field_access
  object: (type_identifier) @constructor)
(optional_field_access
  object: (type_identifier) @constructor)
(block
  (type_identifier) @constructor)
(if_expression
  condition: (type_identifier) @constructor)
(assert_expression
  argument: (type_identifier) @constructor)
(panic_expression
  argument: (type_identifier) @constructor)
(inspect_expression
  argument: (type_identifier) @constructor)
(lambda_expression
  body: (type_identifier) @constructor)

; ── Functions ───────────────────────────────────────────────────────────
(function_declaration name: (identifier) @function)
(extern_function foreign_name: (identifier) @function)
(extern_function name: (identifier) @function)
(call_expression function: (identifier) @function)
(call_expression function: (field_access field: (identifier) @function))
(pipe_expression right: (identifier) @function)
(pipe_expression right: (field_access field: (identifier) @function))
(pipe_expression right: (call_expression function: (identifier) @function))
(pipe_expression
  right: (call_expression function: (field_access field: (identifier) @function)))
(tagged_template tag: (identifier) @function)
(tagged_template tag: (field_access field: (identifier) @function))

; ── Parameters & properties ─────────────────────────────────────────────
(parameter name: (identifier) @variable.parameter)
(lambda_parameter name: (identifier) @variable.parameter)
(labeled_argument label: (identifier) @property)
(record_field name: (identifier) @property)
(record_type_field name: (identifier) @property)
(constructor_field name: (identifier) @property)
; Shape fields in patterns: `name: pat` only (not bare payload bindings like Some(n))
(record_pattern_field
  name: (identifier) @property
  pattern: (_))
(constructor_pattern_field
  name: (identifier) @property
  pattern: (_))
(field_access field: (identifier) @property)
(optional_field_access field: (identifier) @property)

; Call/pipe field names win over generic property (re-assert after property)
(call_expression function: (field_access field: (identifier) @function))
(pipe_expression right: (field_access field: (identifier) @function))
(pipe_expression
  right: (call_expression function: (field_access field: (identifier) @function)))

; ── Modules / imports ───────────────────────────────────────────────────
(import path: (string) @string.special)
(import alias: (identifier) @module)
(import_item name: (type_identifier) @type)
(import_item "type" name: (type_identifier) @type)
(extern_declaration path: (string) @string.special)
(test_declaration name: (string) @string)

; ── Bindings (names stay variables; params already overridden) ──────────
(let_declaration name: (identifier) @variable)
(binding_pattern name: (identifier) @variable)
(as_pattern name: (identifier) @variable)
(list_pattern
  rest: (identifier) @variable)
