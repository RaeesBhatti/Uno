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

; JSX (R-JSX) — mirror HTML extension: open tag ends at `>` / `/>`,
; element body indents until the matching close tag.
(jsx_opening_element
  ">" @end) @indent

(jsx_self_closing_element
  "/>" @end) @indent

(jsx_element
  (jsx_opening_element) @start
  (jsx_closing_element)? @end) @indent

(jsx_fragment) @indent

(jsx_expression
  "{"
  "}" @end) @indent
