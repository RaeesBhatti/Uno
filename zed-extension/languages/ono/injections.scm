; Language injections for Ono.
; Comment injection keeps editor comment features consistent; no embedded languages yet.
((line_comment) @injection.content
  (#set! injection.language "comment"))

((doc_comment) @injection.content
  (#set! injection.language "comment"))
