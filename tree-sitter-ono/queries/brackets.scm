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
