# tree-sitter-ono

Tree-sitter grammar for the [Ono](../ono-spec.md) programming language.

Provides parsing + query files for editor support (Zed, Neovim, Helix, etc.).

**Language alignment (highlights):**
- Index `base[index]`, map entries `{ "a": 1 }`, ternary — full grammar + queries
- **R-RECORD-VALUE-ONLY:** written `{ field: Type }` still *parses* as
  `record_type` for recovery, but `highlights.scm` marks it `@comment.error`
  (typecheck E0632). Record *values* `{ field: expr }` / map entries highlight
  normally.

**Zed:** the monorepo extension at `../zed-extension/languages/ono/` must keep
the same query files as `queries/` here (copy after edits). Pin
`../zed-extension/extension.toml` `[grammars.ono].rev` to this repo’s `HEAD`
after any **parser** commit.

## Layout

```
tree-sitter-ono/
  grammar.js          # language grammar
  queries/            # editor queries (source of truth)
    highlights.scm
    brackets.scm
    indents.scm
    outline.scm
    textobjects.scm
    locals.scm
  test/corpus/        # tree-sitter corpus tests
  src/                # generated C parser (via `tree-sitter generate`)
```

No external scanner (`scanner.c`) — templates, strings, and comments are pure JS tokens.

## Setup

Requires Node.js and a C compiler (for `tree-sitter test` / `parse`).

```bash
cd tree-sitter-ono
npm install
```

`tree-sitter-cli` is a devDependency; use `npx tree-sitter …` or install globally:

```bash
npm install -g tree-sitter-cli
# or
cargo install tree-sitter-cli --locked
```

## Generate

After editing `grammar.js`:

```bash
npx tree-sitter generate
```

This writes `src/parser.c`, `src/node-types.json`, and `src/grammar.json`.

## Test

```bash
npx tree-sitter test
```

Parse a file:

```bash
npx tree-sitter parse ../tests/fixtures/spec17.ono
```

## Queries

| File | Purpose |
|------|---------|
| `highlights.scm` | Syntax highlighting |
| `brackets.scm` | Bracket matching |
| `indents.scm` | Auto-indent |
| `outline.scm` | Document outline / symbols |
| `textobjects.scm` | Text objects (function/class/parameter) |
| `locals.scm` | Local scopes / definitions (optional) |

Zed extension consumers typically copy or symlink these under `languages/ono/`.

## Coverage

Parses major Ono constructs from the spec:

- Comments `//` and `///`
- Identifiers (camelCase / PascalCase), keywords
- Literals: int / float / hex, strings with escapes, templates with `${}`, tagged templates
- Operators including `|>` `|?>` `?.` `??` `==` `!=` and arithmetic / logic
- Declarations: import forms, `function`, `type` ADT / abstract, `let`, `extern`, `test`
- Expressions: labeled calls, records, blocks, lists, match, lambdas, if/else, field access, pipes, `await`, `return`, `produce`, `panic`, `inspect`, **JSX** (`jsx_element` / fragment / attrs; R-JSX)
  - Host tags + PascalCase components, fragments `<>…</>`
  - Attrs: HTML names (`class`, `type`, hyphenated `data-id`), string or `{expr}` values
  - Children: nested tags or `{ expr }` only (no raw text)
  - Coexists with comparisons (`n < 0`)
  - Highlights align with Zed TSX captures (`@tag.jsx`, `@tag.component.jsx`,
    `@attribute.jsx`, `@punctuation.bracket.jsx`) where the grammar supports them

## Newline / continuation (§2.4)

Compiler contract (ono-spec.md §2.4, DECISIONS.md): newlines terminate constructs;
a line whose first token is a continuation token
(`|> |?> . ?. ?? | + - * / % == != < <= > >= && || =>`) continues the previous
construct. Tree-sitter approximation:

- **Continuation side (covered):** multi-line pipes with leading `|>` / `|?>`,
  leading-`|` ADT constructors, and match arms across newlines are corpus-tested
  and parse as single constructs (whitespace is `extras`).
- **Termination side (not modeled):** Keep-mode separators are not enforced.
  Statement-adjacent forms the compiler rejects (e.g. two `let`s on one line)
  may still parse here. Full parity would need significant Newline tokens and
  is out of scope for editor structure parsing — see `grammar.js` file header.

## Known gaps

- §2.4 newline *termination* (Keep mode) is not enforced — see above.
- No call-site type arguments (`f<T>(…)`) — Ono does not use turbofish; keeping `<` free for comparisons is required. Type applications only appear in type position.
- Block vs record `{ x }` ambiguity uses GLR; empty `{}` is a record (correct); rare pathological cases may need recovery.
- Generic type-parameter lists on function *declarations* (`function f<T>(…)`) are accepted; compiler-side restrictions may differ.
- No external scanner: nested template edge cases with unusual escapes may need follow-up.
- Error recovery is default tree-sitter (`ERROR` / `MISSING` nodes), not Ono-compiler-grade.

## License

MIT
