# First-party packages

Official Uno packages that are not part of the standard library. They ship with
the compiler and are imported by name: `pkg:formats/xml` is
`packages/formats/xml.uno`. Packages use only public standard-library modules.

| Module | Targets | Purpose |
|--------|---------|---------|
| `pkg:postgres/client` | POSIX | PostgreSQL client: plaintext and TLS connections, SCRAM-SHA-256, prepared and extended queries |
| `pkg:postgres/wire` | POSIX, web | PostgreSQL protocol message encoding and decoding |
| `pkg:aws/sigv4` | POSIX, web | AWS Signature Version 4 request signing and its date formats |
| `pkg:formats/xml` | POSIX, web | Bounded XML element trees |
| `pkg:formats/yaml_frontmatter` | POSIX, web | YAML front matter of a text document |
| `pkg:web/script_state` | POSIX, web | Encoded state inside an HTML script element |
| `pkg:web/url_pattern` | POSIX, web | [URL pattern matching](web/url_pattern/README.md) |
| `pkg:web/server` | POSIX | [Application serving](web/README.md) over `posix:net/http` |
| `pkg:web/browser/*` | web | [Browser UI, stores and resumable applications](web/README.md#optional-browser-framework) |

`dev/` is [Node tooling](dev/README.md) that assembles web builds. It is not an
importable package and is not installed with the compiler.
