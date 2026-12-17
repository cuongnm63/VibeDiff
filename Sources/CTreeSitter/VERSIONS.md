# Vendored tree-sitter sources

All MIT licensed; the license texts are in `LICENSES/` at the repository root. Files are copied unchanged.

| Part | Repository | Tag | Commit |
| --- | --- | --- | --- |
| Runtime (`lib/src`, `lib/include/tree_sitter/api.h`) | tree-sitter/tree-sitter | v0.27.3 | a1e07467b9bcfffe154936c496450ef0f7c0e80a |
| `grammars/javascript` | tree-sitter/tree-sitter-javascript | v0.25.0 | 44c892e0be055ac465d5eeddae6d3e194424e7de |
| `grammars/typescript`, `grammars/tsx`, `grammars/common` | tree-sitter/tree-sitter-typescript | v0.23.2 | f975a621f4e7f532fe322e13c4f79495e0a7b2e7 |
| `grammars/json` | tree-sitter/tree-sitter-json | v0.24.8 | ee35a6ebefcef0c5c416c0d1ccec7370cfca5a24 |
| `grammars/css` | tree-sitter/tree-sitter-css | v0.25.0 | dda5cfc5722c429eaba1c910ca32c2c0c5bb1a3f |
| `grammars/scss` | tree-sitter-grammars/tree-sitter-scss | v1.0.0 | eb69c8f55ecc17235f43358c65ec644578554f92 |

- Grammars: only `src/parser.c`, `src/scanner.c` and `src/tree_sitter/*.h` are kept. `common/scanner.h` keeps its place relative to both TypeScript grammars.
- Runtime: the sources `lib.c` includes, their headers, `portable/` and the ICU headers in `unicode/` (license: `LICENSES/icu-unicode.txt`). The WASM standard library is not kept.
- tree-sitter-scss has no LICENSE file; its `package.json` and `Cargo.toml` say MIT. `LICENSES/tree-sitter-scss.txt` is the MIT text with the author named there.
- Highlight queries live in `Sources/VibeDiffCore/Queries/`; each file says where it came from and what changed.
