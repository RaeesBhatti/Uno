; Text objects for Zed Vim mode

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

(lambda_expression) @function.around
(lambda_expression body: (_) @function.inside)

; Types as class-scale sections
(type_declaration) @class.around
(type_declaration body: (_) @class.inside)

; Comments (adjacent line comments join into one around)
(line_comment)+ @comment.around
(doc_comment)+ @comment.around
