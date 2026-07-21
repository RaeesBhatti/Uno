# Ono

Typed language tooling: lexer, parser, formatter, type checker, and a small
Language Server Protocol implementation.

## Build

```sh
cargo build
cargo test
```

Host triple: **aarch64-apple-darwin** only (compiler/tooling host).

## CLI

```sh
ono check <file.ono>...   # lex, parse, typecheck
ono fmt [--check] <file.ono>...
ono build <file.ono>...   # stub until M6 (exit 2)
```

