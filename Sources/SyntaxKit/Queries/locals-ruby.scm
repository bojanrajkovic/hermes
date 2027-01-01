; This query replaces the grammar's locals.scm, which treats every name assigned in a block as
; the block's own local. In Ruby, `total += 1` in a block changes the method's `total`, so this
; query treats an assigned name as a local of the method.
[
  (program)
  (class)
  (module)
  (singleton_class)
  (method)
  (singleton_method)
] @local.scope.function
[
  (lambda)
  (block)
  (do_block)
] @local.scope

[(method_parameters) (lambda_parameters) (block_parameters)] @local.parameters
(method_parameters (identifier) @local.definition)
(lambda_parameters (identifier) @local.definition)
(block_parameters (identifier) @local.definition)
(destructured_parameter (identifier) @local.definition)
(optional_parameter name: (identifier) @local.definition)
(keyword_parameter name: (identifier) @local.definition)
(splat_parameter name: (identifier) @local.definition)
(hash_splat_parameter name: (identifier) @local.definition)
(block_parameter name: (identifier) @local.definition)

(assignment left: (identifier) @local.definition.hoisted)
(operator_assignment left: (identifier) @local.definition.hoisted operator: "||=")
(left_assignment_list (identifier) @local.definition.hoisted)
(destructured_left_assignment (identifier) @local.definition.hoisted)
(rest_assignment (identifier) @local.definition.hoisted)
(for pattern: (identifier) @local.definition.hoisted)
(exception_variable (identifier) @local.definition.hoisted)
; in { name:, size: count } or [first, *rest]
(in_clause pattern: (identifier) @local.definition.hoisted)
(array_pattern (identifier) @local.definition.hoisted)
(find_pattern (identifier) @local.definition.hoisted)
(keyword_pattern key: (hash_key_symbol) @local.definition.hoisted !value)
(keyword_pattern value: (identifier) @local.definition.hoisted)
(as_pattern name: (identifier) @local.definition.hoisted)

(assignment right: (_) @local.value)

(call method: (identifier) @local.excluded)
(method name: (identifier) @local.excluded)
(singleton_method name: (identifier) @local.excluded)
