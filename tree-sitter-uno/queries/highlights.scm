; Syntax highlighting for Uno (Zed / nvim compatible)
;
; Keep type / constructor / function scopes disjoint so themes can color them
; differently:
;   @type          — type positions (annotations, type decls, generics)
;   @constant   — ADT constructors in values and patterns (PascalCase calls)
;   @function      — function decls and camelCase / field calls
; Do not paint every type_identifier as @type (that collapses constructors).

; ── Comments ────────────────────────────────────────────────────────────
(shebang) @comment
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
  "for"
  "web"
  "posix"
  "implements"
  "constant"
  "variable"
  "storage"
  "view"
  "callback"
  "symbol"
  "call"
  "address"
  "zeroed"
  "get"
  "set"
  "take"
  "end"
  "array"
  "index"
  "value"
  "where"
  "test"
  "panic"
  "inspect"
] @keyword

[
  "borrowedCString"
  "borrowedBytes"
] @keyword.modifier

[
  "negative"
  "minusOne"
  "nonzero"
  "null"
] @function.builtin

"errno" @variable.builtin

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

; Index `base[index]` brackets (R-RECORD-INDEX).
(index_expression
  "[" @punctuation.bracket
  "]" @punctuation.bracket)

; Map entry colon (expression keys in `{ "a": 1 }` / `{ 1: "x" }`).
(map_entry
  ":" @punctuation.delimiter)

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
; R-ADT-SUBSET: `{ Get, Head } of HttpMethod`
(subset_body
  name: (type_identifier) @constant)
(subset_body
  "of" @keyword)
(subset_body
  parent: (type_constructor name: (type_identifier) @type))
(subset_body
  parent: (type_constructor name: (type_identifier) @type.builtin
    (#match? @type.builtin
      "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|AsyncResult|Decoder|JsonValue|U8|U16|U32|I32|ArithError|Ordering|Filter)$")))
(type_constructor name: (type_identifier) @type)
(type_parameters name: (type_identifier) @type)
(type_arguments (type_constructor name: (type_identifier) @type))
(type_arguments (type_constructor name: (type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|AsyncResult|Decoder|JsonValue|U8|U16|U32|I32|ArithError|Ordering|Filter)$")))
(parameter type: (type_constructor name: (type_identifier) @type))
(parameter type: (type_constructor name: (type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|AsyncResult|Decoder|JsonValue|U8|U16|U32|I32|ArithError|Ordering|Filter)$")))
(lambda_parameter type: (type_constructor name: (type_identifier) @type))
(function_declaration return_type: (type_constructor name: (type_identifier) @type))
(function_declaration return_type: (type_constructor name: (type_identifier) @type.builtin
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|AsyncResult|Decoder|JsonValue|U8|U16|U32|I32|ArithError|Ordering|Filter)$")))
(extern_function return_type: (type_constructor name: (type_identifier) @type))
(extern_posix_type_expression type: (type_constructor name: (type_identifier) @type))
(let_declaration type: (type_constructor name: (type_identifier) @type))
(let_statement type: (type_constructor name: (type_identifier) @type))
(function_type return: (type_constructor name: (type_identifier) @type))
; record_type_field: not highlighted as a legal type (R-RECORD-VALUE-ONLY below)
(constructor_field type: (type_constructor name: (type_identifier) @type))
(import_item name: (type_identifier) @type)
(import_item "type" name: (type_identifier) @type)

; Nested type apps: Result<Int, ParseError> — paint whole tree via type_constructor
(type_constructor) @type
((type_constructor name: (type_identifier) @type.builtin)
  (#match? @type.builtin
    "^(Bool|Int|UInt|Float|String|Bytes|Never|List|Dict|Set|Option|Result|AsyncResult|Decoder|JsonValue|U8|U16|U32|I32|ArithError|Ordering|Filter)$"))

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
(index_expression object: (type_identifier) @constant)
(index_expression index: (type_identifier) @constant)
(map_entry value: (type_identifier) @constant)
(block (type_identifier) @constant)
(if_expression condition: (type_identifier) @constant)
(panic_expression argument: (type_identifier) @constant)
(inspect_expression argument: (type_identifier) @constant)
(lambda_expression body: (type_identifier) @constant)

; ── Functions — decls + camelCase / module.field calls ──────────────────
(function_declaration name: (identifier) @function)
(extern_function foreign_name: (identifier) @function)
(extern_function name: (identifier) @function)
(extern_posix_function foreign_name: (identifier) @function)
(extern_posix_function name: (identifier) @function)
(extern_implementation foreign_name: (identifier) @function)
(extern_implementation name: (identifier) @function)
(extern_posix_type foreign_name: [(identifier) (type_identifier)] @type)
(extern_posix_type name: (type_identifier) @type)
(extern_posix_function_type name: (type_identifier) @type)
(extern_posix_storage name: (type_identifier) @type)
(extern_posix_view name: (type_identifier) @type)
(extern_posix_function_operation name: (identifier) @function)
(extern_posix_storage_operation name: (identifier) @function)
(extern_posix_view_operation name: (identifier) @function)
(extern_posix_callback type: (type_identifier) @type)
(extern_posix_callback name: (identifier) @constant)
(extern_posix_callback implementation: (identifier) @function)
(extern_posix_constant foreign_name: [(identifier) (type_identifier)] @constant)
(extern_posix_constant name: (identifier) @constant)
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
(constructor_field name: (identifier) @property)
(record_pattern_field
  name: (identifier) @property
  pattern: (_))
(constructor_pattern_field
  name: (identifier) @property
  pattern: (_))
(field_access field: (identifier) @property)
(optional_field_access field: (identifier) @property)

; Map keys that are string/number literals keep literal scopes; paren keys too.
(map_entry key: (string) @string)
(map_entry key: (integer) @number)
(map_entry key: (float) @number)
(map_entry key: (boolean) @boolean)

; ── Illegal written record types (R-RECORD-VALUE-ONLY / E0632) ──────────
; Still parsed for recovery; paint as error so the editor matches the law:
; `{ … }` is a value, never a type. Prefer named shapes for signatures.
(record_type) @comment.error
(record_type
  "{" @comment.error
  "}" @comment.error)
(record_type_field name: (identifier) @comment.error)
(record_type_field type: (_) @comment.error)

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

; Proof syntax words stay contextual: only capture them in proof productions.
(law_declaration
  "law" @keyword.function
  name: (identifier) @function)
(proof_declaration
  "proof" @keyword.function)
(proof_target module: (identifier) @variable.special)
(proof_target name: (identifier) @function)
(proof_calc "calc" @keyword.control)
(proof_by_definition
  "by" @keyword.control
  "definition" @keyword)
(proof_by_congruence
  "by" @keyword.control
  "congruence" @function.builtin
  "using" @property)
(proof_by_use "by" @keyword.control)

; ── Bindings ────────────────────────────────────────────────────────────
(let_declaration name: (identifier) @variable)
(binding_pattern name: (identifier) @variable)
(as_pattern name: (identifier) @variable)
(list_pattern rest: (identifier) @variable)

; ── JSX (R-JSX / R-JSX-TEXT / R-JSX-EMBED) ─────────────────────────────
; Capture names align with Zed TSX (`@tag.jsx`, `@attribute.jsx`, …).
; Children: free text + `${expr}` (attrs still use `{expr}`).
; script/style: jsx_embed_* + language injection (see injections.scm).
; Not in grammar: member tags (`<Foo.Bar>`).

; Angle brackets (not comparison operators in expression position).
(jsx_opening_element
  [
    "<"
    ">"
  ] @punctuation.bracket.jsx)
(jsx_closing_element
  [
    "</"
    ">"
  ] @punctuation.bracket.jsx)
(jsx_self_closing_element
  [
    "<"
    "/>"
  ] @punctuation.bracket.jsx)
(jsx_fragment
  [
    "<>"
    "</>"
  ] @punctuation.bracket.jsx)

; Host tags: lowercase identifiers → @tag.jsx (Zed TSX).
(jsx_opening_element
  name: (identifier) @tag.jsx
  (#match? @tag.jsx "^[a-z][^.]*$"))
(jsx_closing_element
  name: (identifier) @tag.jsx
  (#match? @tag.jsx "^[a-z][^.]*$"))
(jsx_self_closing_element
  name: (identifier) @tag.jsx
  (#match? @tag.jsx "^[a-z][^.]*$"))

; script / style open+close names (dedicated embed nodes; close has no name field).
(jsx_script_element
  (identifier) @tag.jsx)
(jsx_style_element
  (identifier) @tag.jsx)

; Components: PascalCase is a type_identifier in our grammar (Zed paints
; components as @type + @tag.component.jsx).
(jsx_opening_element
  name: (type_identifier) @type @tag.component.jsx)
(jsx_closing_element
  name: (type_identifier) @type @tag.component.jsx)
(jsx_self_closing_element
  name: (type_identifier) @type @tag.component.jsx)

; HTML-style attrs: class, data-id, type, … (not React className).
(jsx_attribute_name) @attribute.jsx
(jsx_attribute
  "=" @punctuation.delimiter.jsx)
(jsx_attribute
  value: (string) @string)
(jsx_attribute
  value: (string
    (string_content) @string))

; Free text between tags (R-JSX-TEXT). Host-language bodies (script/style)
; also get a string paint as fallback when injection is unavailable.
(jsx_text) @string
(jsx_embed_text) @string

; Child injection: `${expr}` (attrs still use jsx_expression `{expr}`).
(jsx_splice
  [
    "${"
    "}"
  ] @punctuation.special)

; Attribute expression braces only (not children).
(jsx_expression
  [
    "{"
    "}"
  ] @punctuation.special)
