[
  (function_item)
  (function_signature_item)
  (closure_expression)
  (block)
  (if_expression)
  (while_expression)
  (for_expression)
  (match_arm)
] @local.scope

[(parameters) (closure_parameters)] @local.parameters

; In a pattern, a name that starts with a capital letter, such as `None`, refers to an
; existing constant or enum variant. It doesn't declare a variable.
([
  (let_declaration pattern: (identifier) @local.definition)
  (let_condition pattern: (identifier) @local.definition)
  (for_expression pattern: (identifier) @local.definition)
  (match_pattern . (identifier) @local.definition)
  (parameter pattern: (identifier) @local.definition)
  (closure_parameters (identifier) @local.definition)
  (tuple_pattern (identifier) @local.definition)
  (tuple_struct_pattern type: (_) (identifier) @local.definition)
  (slice_pattern (identifier) @local.definition)
  (or_pattern (identifier) @local.definition)
  (captured_pattern (identifier) @local.definition)
  (ref_pattern (identifier) @local.definition)
  (mut_pattern (identifier) @local.definition)
  (reference_pattern (identifier) @local.definition)
  (field_pattern name: (shorthand_field_identifier) @local.definition)
  (field_pattern pattern: (identifier) @local.definition)
 ]
 (#match? @local.definition "^[_a-z]"))

(let_declaration value: (_) @local.value)
(let_condition value: (_) @local.value)
(for_expression value: (_) @local.value)

(field_identifier) @local.excluded
(type_identifier) @local.excluded
(scoped_identifier (identifier) @local.excluded)
(function_item name: (identifier) @local.excluded)
(macro_invocation macro: (identifier) @local.excluded)
