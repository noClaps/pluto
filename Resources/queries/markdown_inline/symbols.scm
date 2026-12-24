; Pluto's own: characters that only mark up the text, shown dimmer than it.
[
  (code_span_delimiter)
  (emphasis_delimiter)
] @symbol

(inline_link ["[" "]" "(" ")"] @symbol)
(image ["!" "[" "]" "(" ")"] @symbol)
(full_reference_link ["[" "]"] @symbol)
(collapsed_reference_link ["[" "]"] @symbol)
(shortcut_link ["[" "]"] @symbol)

(backslash_escape) @symbol.first
