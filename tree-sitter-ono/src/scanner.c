// External scanner for Ono JSX embeds (R-JSX-EMBED).
//
// <script> / <style> bodies are free text with ${…} Ono splices.
// Closing </script> / </style> is recognized only outside host
// strings and comments — same contract as the Ono compiler lexer.
//
// Host states: Normal | DQ | SQ | template | line comment | block comment.
// Inside template literals, ${ is JS interpolation (not an Ono splice).


#include "tree_sitter/parser.h"

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

enum TokenType {
  JSX_SCRIPT_EMBED_TEXT,
  JSX_STYLE_EMBED_TEXT,
};

typedef enum {
  ST_NORMAL,
  ST_DQ,
  ST_SQ,
  ST_TMPL,
  ST_LINE_COMMENT,
  ST_BLOCK_COMMENT,
} HostState;

static void advance(TSLexer *lexer) { lexer->advance(lexer, false); }

static void mark(TSLexer *lexer) { lexer->mark_end(lexer); }

/**
 * Scan one embed-text chunk until:
 *   - `</tag>` in Normal (leave for the grammar; do not consume), or
 *   - `${` in Normal (Ono splice; leave for the grammar), or
 *   - EOF
 *
 * Returns true if at least one character was included in the token.
 * `\${` in Normal is literal text (escape), matching the compiler.
 */
static bool scan_embed_text(TSLexer *lexer, const char *tag) {
  HostState st = ST_NORMAL;
  uint32_t tmpl_depth = 0;
  bool advanced = false;

  while (!lexer->eof(lexer)) {
    int32_t c = lexer->lookahead;

    if (st == ST_NORMAL) {
      /* \${ → literal ${ (consume all as text) */
      if (c == '\\') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (lexer->lookahead == '$') {
          advance(lexer);
          mark(lexer);
          if (lexer->lookahead == '{') {
            advance(lexer);
            mark(lexer);
          }
        }
        continue;
      }

      /* Ono splice: stop before `${` */
      if (c == '$') {
        advance(lexer); /* look ahead past `$` without mark_end yet */
        if (lexer->lookahead == '{') {
          /* Token ends before `$` (previous mark). Lookahead is discarded. */
          return advanced;
        }
        mark(lexer);
        advanced = true;
        continue;
      }

      /* Possible close tag `</tag>` — look ahead without committing */
      if (c == '<') {
        advance(lexer); /* '<' */
        if (lexer->lookahead != '/') {
          mark(lexer);
          advanced = true;
          continue;
        }
        advance(lexer); /* '/' */
        bool match = true;
        for (const char *p = tag; *p; p++) {
          if (lexer->lookahead != (unsigned char)*p) {
            match = false;
            break;
          }
          advance(lexer);
        }
        if (match && lexer->lookahead == '>') {
          /* Full close tag: leave mark_end before '<'. */
          return advanced;
        }
        /* Not a close tag: include everything consumed so far. */
        mark(lexer);
        advanced = true;
        continue;
      }

      /* Enter host string / comment */
      if (c == '"') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_DQ;
        continue;
      }
      if (c == '\'') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_SQ;
        continue;
      }
      if (c == '`') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_TMPL;
        tmpl_depth = 0;
        continue;
      }
      if (c == '/') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (lexer->lookahead == '/') {
          advance(lexer);
          mark(lexer);
          st = ST_LINE_COMMENT;
        } else if (lexer->lookahead == '*') {
          advance(lexer);
          mark(lexer);
          st = ST_BLOCK_COMMENT;
        }
        continue;
      }

      /* Ordinary Normal character */
      advance(lexer);
      mark(lexer);
      advanced = true;
      continue;
    }

    /* ── String / comment bodies ───────────────────────────────────── */
    switch (st) {
    case ST_DQ:
      if (c == '\\') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (!lexer->eof(lexer)) {
          advance(lexer);
          mark(lexer);
        }
      } else if (c == '"') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_NORMAL;
      } else {
        advance(lexer);
        mark(lexer);
        advanced = true;
      }
      break;

    case ST_SQ:
      if (c == '\\') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (!lexer->eof(lexer)) {
          advance(lexer);
          mark(lexer);
        }
      } else if (c == '\'') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_NORMAL;
      } else {
        advance(lexer);
        mark(lexer);
        advanced = true;
      }
      break;

    case ST_TMPL:
      if (c == '\\') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (!lexer->eof(lexer)) {
          advance(lexer);
          mark(lexer);
        }
      } else if (c == '`' && tmpl_depth == 0) {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_NORMAL;
      } else if (c == '$') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (lexer->lookahead == '{') {
          advance(lexer);
          mark(lexer);
          tmpl_depth++;
        }
      } else if (c == '}' && tmpl_depth > 0) {
        advance(lexer);
        mark(lexer);
        advanced = true;
        tmpl_depth--;
      } else {
        advance(lexer);
        mark(lexer);
        advanced = true;
      }
      break;

    case ST_LINE_COMMENT:
      if (c == '\n') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        st = ST_NORMAL;
      } else {
        advance(lexer);
        mark(lexer);
        advanced = true;
      }
      break;

    case ST_BLOCK_COMMENT:
      if (c == '*') {
        advance(lexer);
        mark(lexer);
        advanced = true;
        if (lexer->lookahead == '/') {
          advance(lexer);
          mark(lexer);
          st = ST_NORMAL;
        }
      } else {
        advance(lexer);
        mark(lexer);
        advanced = true;
      }
      break;

    case ST_NORMAL:
      /* unreachable — handled above */
      break;
    }
  }

  return advanced;
}

void *tree_sitter_ono_external_scanner_create(void) { return NULL; }

void tree_sitter_ono_external_scanner_destroy(void *payload) { (void)payload; }

unsigned tree_sitter_ono_external_scanner_serialize(void *payload, char *buffer) {
  (void)payload;
  (void)buffer;
  return 0;
}

void tree_sitter_ono_external_scanner_deserialize(void *payload, const char *buffer,
                                                  unsigned length) {
  (void)payload;
  (void)buffer;
  (void)length;
}

bool tree_sitter_ono_external_scanner_scan(void *payload, TSLexer *lexer,
                                           const bool *valid_symbols) {
  (void)payload;

  /* Prefer the symbol the parser is asking for (only one valid in practice). */
  if (valid_symbols[JSX_SCRIPT_EMBED_TEXT] && valid_symbols[JSX_STYLE_EMBED_TEXT]) {
    /* Should not happen; fail closed rather than guess. */
    return false;
  }

  if (valid_symbols[JSX_SCRIPT_EMBED_TEXT]) {
    lexer->result_symbol = JSX_SCRIPT_EMBED_TEXT;
    return scan_embed_text(lexer, "script");
  }

  if (valid_symbols[JSX_STYLE_EMBED_TEXT]) {
    lexer->result_symbol = JSX_STYLE_EMBED_TEXT;
    return scan_embed_text(lexer, "style");
  }

  return false;
}
