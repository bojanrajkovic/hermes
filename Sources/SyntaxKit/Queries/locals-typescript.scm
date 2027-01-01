; This query replaces the grammar's locals.scm, which leaves out every local except parameters
; and captures a parameter's default value as a declaration.
(required_parameter pattern: (identifier) @local.definition)
(optional_parameter pattern: (identifier) @local.definition)

; A signature without a body is the scope of its parameters.
[
  (function_signature)
  (method_signature)
  (abstract_method_signature)
  (call_signature)
  (construct_signature)
  (function_type)
  (constructor_type)
] @local.scope

(type_identifier) @local.excluded
