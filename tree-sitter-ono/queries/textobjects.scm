; Textobjects for Zed / nvim

(function_declaration) @function.around
(function_declaration body: (block) @function.inside)

(test_declaration) @function.around
(test_declaration body: (block) @function.inside)

(lambda_expression) @function.around
(lambda_expression body: (_) @function.inside)

(type_declaration) @class.around
(type_declaration body: (_) @class.inside)

(match_expression) @class.around
(match_arm) @entry.around

(parameter) @parameter.inside
(lambda_parameter) @parameter.inside
(labeled_argument) @parameter.inside

(block) @block.around
(block (_) @block.inside)

(line_comment) @comment.around
(doc_comment) @comment.around
