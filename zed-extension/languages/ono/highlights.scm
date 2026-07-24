; Syntax highlighting for Ono (Zed / nvim compatible)
;
; Keep type / constructor / function scopes disjoint so themes can color them
; differently:
;   @type          — type positions (annotations, type decls, generics)
;   @constant   — ADT constructors in values and patterns (PascalCase calls)
;   @function      — function decls and camelCase / field calls
; Do not paint every type_identifier as @type (that collapses constructors).

; ── Comments ────────────────────────────────────────────────────────────
(line_comment) @comment
(doc_comment) @comment.doc

; ── Literals ────────────────────────────────────────────────────────────
(integer) @number
(float) @number
(boolean) @boolean
(void) @keyword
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
  "produce"
  "async"
  "await"
  "try"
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
  "produce"
  "async"
  "await"
  "try"
] @keyword.control

[
  "panic"
  "assert"
  "inspect"
] @keyword.exception

; Visibility on shape fields (`private items: List<T>`). R-PRIVATE-FIELD.
"private" @keyword
"private" @keyword.modifier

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
  "?."
  "?"
  "=>"
  "="
  "..."
  ".."
  "|"
] @operator

; Ternary `cond ? then : else` — `?` above; `:` is also a delimiter elsewhere.
(ternary_expression "?" @operator)
(ternary_expression
  ":" @operator)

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

; ── Variables (camelCase ids only; PascalCase is type_identifier) ───────
(identifier) @variable
(discard) @comment.unused

; ── Types — only in type positions ──────────────────────────────────────
(type_declaration name: (type_identifier) @type)
(type_constructor name: (type_identifier) @type)
(type_parameters name: (type_identifier) @type)
(type_arguments (type_constructor name: (type_identifier) @type))
(type_arguments (type_constructor name: (type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|Task|Decoder|JsonValue)$")))
(parameter type: (type_constructor name: (type_identifier) @type))
(parameter type: (type_constructor name: (type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|Task|Decoder|JsonValue)$")))
(lambda_parameter type: (type_constructor name: (type_identifier) @type))
(function_declaration return_type: (type_constructor name: (type_identifier) @type))
(function_declaration return_type: (type_constructor name: (type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|Task|Decoder|JsonValue)$")))
(extern_function return_type: (type_constructor name: (type_identifier) @type))
(let_declaration type: (type_constructor name: (type_identifier) @type))
(let_statement type: (type_constructor name: (type_identifier) @type))
(function_type return: (type_constructor name: (type_identifier) @type))
(record_type_field type: (type_constructor name: (type_identifier) @type))
(constructor_field type: (type_constructor name: (type_identifier) @type))
(import_item name: (type_identifier) @type)
(import_item "type" name: (type_identifier) @type)

; Nested type apps: Result<Int, ParseError> — paint whole tree via type_constructor
(type_constructor) @type
((type_constructor name: (type_identifier) @type.builtin)
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|Task|Decoder|JsonValue)$"))

; Abstract / alias equation RHS often a type_constructor already covered.
; Generic params on functions: function f<T>
(type_parameters (type_identifier) @type)

; ── Constructors — values & patterns only (not type annotations) ────────
(data_constructor name: (type_identifier) @constant)
(data_constructor_with_args name: (type_identifier) @constant)
(constructor_pattern name: (type_identifier) @constant)

; Constructor applications: Ok(0), BadRequest(message: "…"), Some(n)
(call_expression function: (type_identifier) @constant)

; Bare nullary constructors in expression slots: None, Get, Close, …
(let_declaration value: (type_identifier) @constant)
(let_statement value: (type_identifier) @constant)
(match_arm body: (type_identifier) @constant)
(labeled_argument value: (type_identifier) @constant)
(arguments (type_identifier) @constant)
(list (type_identifier) @constant)
(record_field value: (type_identifier) @constant)
(binary_expression left: (type_identifier) @constant)
(binary_expression right: (type_identifier) @constant)
(ternary_expression condition: (type_identifier) @constant)
(ternary_expression consequence: (type_identifier) @constant)
(ternary_expression alternative: (type_identifier) @constant)
(pipe_expression left: (type_identifier) @constant)
(pipe_expression right: (type_identifier) @constant)
(return_expression argument: (type_identifier) @constant)
(produce_expression argument: (type_identifier) @constant)
(parenthesized_expression expression: (type_identifier) @constant)

(unary_expression argument: (type_identifier) @constant)
(field_access object: (type_identifier) @constant)
(optional_field_access object: (type_identifier) @constant)
(block (type_identifier) @constant)
(if_expression condition: (type_identifier) @constant)
(assert_expression argument: (type_identifier) @constant)
(panic_expression argument: (type_identifier) @constant)
(inspect_expression argument: (type_identifier) @constant)
(lambda_expression body: (type_identifier) @constant)

; ── Functions — decls + camelCase / module.field calls ──────────────────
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

; Module path of `list.append` / `xs |> list.map` — not plain record access.
; @variable.special (not @namespace): One Light paints namespace==variable.
(call_expression
  function: (field_access object: (identifier) @variable.special))
(call_expression
  function: (optional_field_access object: (identifier) @variable.special))
(pipe_expression
  right: (field_access object: (identifier) @variable.special))
(pipe_expression
  right: (call_expression
    function: (field_access object: (identifier) @variable.special)))
(tagged_template
  tag: (field_access object: (identifier) @variable.special))

; ── Parameters & properties ─────────────────────────────────────────────
(parameter name: (identifier) @variable.parameter)
(lambda_parameter name: (identifier) @variable.parameter)
(labeled_argument label: (identifier) @property)
(record_field name: (identifier) @property)
(record_type_field name: (identifier) @property)
(constructor_field name: (identifier) @property)
(record_pattern_field
  name: (identifier) @property
  pattern: (_))
(constructor_pattern_field
  name: (identifier) @property
  pattern: (_))
(field_access field: (identifier) @property)
(optional_field_access field: (identifier) @property)

; Call/pipe field names win over generic property
(call_expression function: (field_access field: (identifier) @function))
(pipe_expression right: (field_access field: (identifier) @function))
(pipe_expression
  right: (call_expression function: (field_access field: (identifier) @function)))

; ── Modules / imports ───────────────────────────────────────────────────
(import path: (string) @string.special)
; Import alias is a module binder (same paint as list. in list.append)
(import alias: (identifier) @variable.special)
(extern_declaration path: (string) @string.special)
(test_declaration name: (string) @string)

; ── Bindings ────────────────────────────────────────────────────────────
(let_declaration name: (identifier) @variable)
(binding_pattern name: (identifier) @variable)
(as_pattern name: (identifier) @variable)
(list_pattern rest: (identifier) @variable)
