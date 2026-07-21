; Syntax highlighting for Ono (Zed capture names)

; ── Comments ────────────────────────────────────────────────────────────
(line_comment) @comment
(doc_comment) @comment.doc

; ── Literals ────────────────────────────────────────────────────────────
(integer) @number
(float) @number
(boolean) @boolean
(nil) @constant.builtin
(string) @string
(string_content) @string
(escape_sequence) @string.escape
(template) @string
(template_chars) @string
(template_interpolation
  "${" @punctuation.special
  "}" @punctuation.special)

; ── Keywords ────────────────────────────────────────────────────────────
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

; ── Types & constructors ────────────────────────────────────────────────
(type_identifier) @type
(type_constructor name: (type_identifier) @type)
(data_constructor name: (type_identifier) @constructor)
(data_constructor_with_args name: (type_identifier) @constructor)
(constructor_pattern name: (type_identifier) @constructor)

; ── Functions ───────────────────────────────────────────────────────────
(function_declaration name: (identifier) @function)
(extern_function foreign_name: (identifier) @function)
(extern_function name: (identifier) @function)
(call_expression function: (identifier) @function)
(call_expression function: (field_access field: (identifier) @function))
(pipe_expression right: (identifier) @function)
(pipe_expression right: (field_access field: (identifier) @function))
(pipe_expression right: (call_expression function: (identifier) @function))
(pipe_expression right: (call_expression function: (field_access field: (identifier) @function)))

; ── Parameters & properties ─────────────────────────────────────────────
(parameter name: (identifier) @variable.parameter)
(lambda_parameter name: (identifier) @variable.parameter)
(labeled_argument label: (identifier) @property)
(record_field name: (identifier) @property)
(record_type_field name: (identifier) @property)
(constructor_field name: (identifier) @property)
(field_access field: (identifier) @property)
(optional_field_access field: (identifier) @property)

; ── Modules / imports ───────────────────────────────────────────────────
(import path: (string) @string.special)
(import alias: (identifier) @variable.special)
(import_item name: (type_identifier) @type)
(import_item "type" name: (type_identifier) @type)
(extern_declaration path: (string) @string.special)
(test_declaration name: (string) @string)

; ── Variables ───────────────────────────────────────────────────────────
(identifier) @variable
(discard) @comment
(let_declaration name: (identifier) @variable)
(binding_pattern name: (identifier) @variable)
