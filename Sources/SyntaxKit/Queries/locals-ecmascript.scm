; The scopes and local variables whose syntax is the same in JavaScript and TypeScript.
; `LocalCapture` describes the captures.
[
  (function_declaration)
  (function_expression)
  (generator_function)
  (generator_function_declaration)
  (arrow_function)
  (method_definition)
  (class_static_block)
] @local.scope.function
[
  (statement_block)
  (switch_body)
  (for_statement)
  (for_in_statement)
  (catch_clause)
] @local.scope

(lexical_declaration (variable_declarator name: (identifier) @local.definition))
; A `var` belongs to the whole function, even when it's declared inside a block.
(variable_declaration (variable_declarator name: (identifier) @local.definition.hoisted))
(for_in_statement kind: _ left: (identifier) @local.definition)
(catch_clause parameter: (identifier) @local.definition)
; x => x + 1
(arrow_function parameter: (identifier) @local.definition @local.parameters)
(formal_parameters) @local.parameters

; const { a, b: c, d = 1, e: f = 2, ...g } = value; const [h, i = 3] = value
(shorthand_property_identifier_pattern) @local.definition
(pair_pattern value: (identifier) @local.definition)
(assignment_pattern left: (identifier) @local.definition)
(array_pattern (identifier) @local.definition)
(rest_pattern (identifier) @local.definition)

(property_identifier) @local.excluded
(function_declaration name: (identifier) @local.excluded)
