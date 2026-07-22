; Bracket pairs for Zed (rainbow brackets + matching)

("{" @open "}" @close)
("[" @open "]" @close)
("(" @open ")" @close)

; Quotes: match but exclude from rainbow coloring
(("\"" @open "\"" @close) (#set! rainbow.exclude))
(("`" @open "`" @close) (#set! rainbow.exclude))
