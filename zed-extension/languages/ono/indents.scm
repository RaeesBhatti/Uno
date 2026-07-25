; Auto-indent rules for Zed

(_ "[" "]" @end) @indent
(_ "{" "}" @end) @indent
(_ "(" ")" @end) @indent

(match_expression "{" "}" @end) @indent
(block "{" "}" @end) @indent
(record "{" "}" @end) @indent
(index_expression "[" "]" @end) @indent
(function_declaration body: (_) @indent)
(if_expression consequence: (_) @indent)
(if_expression alternative: (_) @indent)
