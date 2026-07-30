; Outline / document symbols for Zed

(function_declaration
  "function" @context
  name: (identifier) @name) @item

(type_declaration
  "type" @context
  name: (type_identifier) @name) @item

; R-ADT-SUBSET constructors listed in `{ Ctor, … } of Parent`
(subset_body
  name: (type_identifier) @name) @item

(let_declaration
  "let" @context
  name: (identifier) @name) @item

(extern_declaration
  "extern" @context
  path: (string) @name) @item

(test_declaration
  "test" @context
  name: (string) @name) @item

(data_constructor
  name: (type_identifier) @name) @item

(data_constructor_with_args
  name: (type_identifier) @name) @item

(import
  "import" @context
  path: (string) @name) @item
