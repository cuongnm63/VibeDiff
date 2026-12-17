; Source: tree-sitter/tree-sitter-json v0.24.8, queries/highlights.scm (MIT).
; Changes: object keys are properties and come after the string pattern, so they win.
(string) @string

(pair
  key: (_) @property)

(number) @number

[
  (null)
  (true)
  (false)
] @constant.builtin

(escape_sequence) @escape

(comment) @comment
