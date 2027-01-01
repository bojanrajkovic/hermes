; In the JavaScript grammar, a parameter is a direct child of `formal_parameters`.
; The TypeScript grammar wraps it in another node.
(formal_parameters (identifier) @local.definition)
