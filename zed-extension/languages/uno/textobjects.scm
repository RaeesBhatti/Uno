; Text objects for Zed Vim mode / nvim

; Functions / tests / lambdas
(function_declaration) @function.around
(function_declaration body: (block
  "{"
  (_)* @function.inside
  "}"))

(test_declaration) @function.around
(test_declaration body: (block
  "{"
  (_)* @function.inside
  "}"))

(law_declaration) @function.around
(law_declaration claim: (_) @function.inside)
(proof_declaration) @function.around
(proof_declaration body: (proof_block (_) @function.inside))

(lambda_expression) @function.around
(lambda_expression body: (_) @function.inside)

; Types as class-scale sections
(type_declaration) @class.around
(type_declaration body: (_) @class.inside)

; Match as navigable structure
(match_expression) @class.around
(match_arm) @entry.around
(proof_match) @class.around
(proof_match_arm) @entry.around
(proof_calc) @class.around
(proof_calc_step) @entry.around

; Parameters / labeled args
(parameter) @parameter.inside
(lambda_parameter) @parameter.inside
(labeled_argument) @parameter.inside
(map_entry) @parameter.inside
(record_field) @parameter.inside

; Index / map structure
(index_expression) @entry.around
(index_expression index: (_) @entry.inside)
(record) @class.around
(map_entry) @entry.around

; JSX (R-JSX / R-JSX-TEXT / R-JSX-EMBED)
; elements as class-scale; attrs as params; attr/child holes as entry
(jsx_element) @class.around
(jsx_element
  open: (jsx_opening_element)
  children: (_)* @class.inside
  close: (jsx_closing_element))
(jsx_script_element) @class.around
(jsx_script_element
  body: (jsx_embed_body)? @class.inside)
(jsx_style_element) @class.around
(jsx_style_element
  body: (jsx_embed_body)? @class.inside)
(jsx_self_closing_element) @class.around
(jsx_fragment) @class.around
(jsx_fragment
  children: (_)* @class.inside)
(jsx_attribute) @parameter.inside
(jsx_opening_element
  attribute: (jsx_attribute)+ @parameter.inside)
(jsx_self_closing_element
  attribute: (jsx_attribute)+ @parameter.inside)
(jsx_script_element
  attribute: (jsx_attribute)+ @parameter.inside)
(jsx_style_element
  attribute: (jsx_attribute)+ @parameter.inside)
; Attr hole `{expr}` and child splice `${expr}`
(jsx_expression expression: (_) @entry.inside)
(jsx_splice expression: (_) @entry.inside)

; Blocks
(block) @block.around
(block (_) @block.inside)

; Comments (adjacent line comments join into one around)
(line_comment)+ @comment.around
(doc_comment)+ @comment.around
