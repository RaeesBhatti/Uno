; Bracket pairs for Zed (rainbow brackets + matching)

("{" @open "}" @close)
("[" @open "]" @close)
("(" @open ")" @close)

; Structure-aware pairs (index / record / list)
(index_expression
  "[" @open
  "]" @close)
(record
  "{" @open
  "}" @close)
(list
  "[" @open
  "]" @close)

; Quotes: match but exclude from rainbow coloring
(("\"" @open "\"" @close) (#set! rainbow.exclude))
(("`" @open "`" @close) (#set! rainbow.exclude))

; JSX (R-JSX) — angle brackets excluded from rainbow (like HTML in Zed);
; structural open/close pair for jump-to-matching-tag style navigation.
(("<" @open
  "/>" @close)
  (#set! rainbow.exclude))

(("<" @open
  ">" @close)
  (#set! rainbow.exclude))

(("</" @open
  ">" @close)
  (#set! rainbow.exclude))

(("<>" @open
  "</>" @close)
  (#set! rainbow.exclude))

((jsx_element
  open: (jsx_opening_element) @open
  close: (jsx_closing_element) @close)
  (#set! newline.only)
  (#set! rainbow.exclude))

; Attr hole `{expr}` and child / embed splice `${expr}`
(jsx_expression
  "{" @open
  "}" @close)

(jsx_splice
  "${" @open
  "}" @close)
