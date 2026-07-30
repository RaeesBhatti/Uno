; Language injections for Ono.
; Comment injection keeps editor comment features consistent.
((line_comment) @injection.content
  (#set! injection.language "comment"))

((doc_comment) @injection.content
  (#set! injection.language "comment"))

; R-JSX-EMBED: highlight host languages inside <script> / <style>.
; Combined so multiple jsx_embed_text chunks still form one JS/CSS region;
; splices inject as Ono separately.
((jsx_script_element
  body: (jsx_embed_body
    (jsx_embed_text) @injection.content))
  (#set! injection.language "javascript")
  (#set! injection.combined))

((jsx_style_element
  body: (jsx_embed_body
    (jsx_embed_text) @injection.content))
  (#set! injection.language "css")
  (#set! injection.combined))

; `${onoExpr}` interiors stay Ono (types, go-to-def, …) — works for both
; normal free-text children and script/style embeds.
((jsx_splice
  expression: (_) @injection.content)
  (#set! injection.language "ono")
  (#set! injection.include-children))
