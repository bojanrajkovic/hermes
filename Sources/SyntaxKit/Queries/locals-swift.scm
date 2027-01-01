; This query replaces the grammar's locals.scm, which leaves out variables and closures. That
; file also makes `guard` a scope, so the names that `guard let` declares aren't visible after
; the statement.
[
  (function_declaration)
  (init_declaration)
  (subscript_declaration)
  (computed_property)
  (lambda_literal)
  (statements)
  (if_statement)
  (for_statement)
  (while_statement)
  (switch_entry)
  (catch_block)
  (class_body)
  (enum_class_body)
  (protocol_body)
] @local.scope

[(parameter) (lambda_function_type_parameters)] @local.parameters
(parameter name: (simple_identifier) @local.definition)
(lambda_parameter name: (simple_identifier) @local.definition)
; { [size = view.size] in ... }
(capture_list_item name: (simple_identifier) @local.definition value: (_))

; let x, if let x, guard let x, for x in, case .some(let x), catch let x
(_ bound_identifier: (simple_identifier) @local.definition)
; This grammar parses the names in a tuple pattern as expressions. The next captures cover
; let (a, b), for (a, b) in, if let (a, b), case let (a, b), case let .pair(a, b), and one more
; level of nesting.
(property_declaration name: (pattern (pattern (simple_identifier) @local.definition)))
(for_statement item: (pattern (pattern (simple_identifier) @local.definition)))
(if_statement (value_binding_pattern) (pattern (simple_identifier) @local.definition))
(guard_statement (value_binding_pattern) (pattern (simple_identifier) @local.definition))
(pattern (value_binding_pattern) (pattern (simple_identifier) @local.definition))
(pattern (value_binding_pattern) (pattern (pattern (simple_identifier) @local.definition)))

(property_declaration value: (_) @local.value)
(if_statement (value_binding_pattern) "=" . (_) @local.value)
(guard_statement (value_binding_pattern) "=" . (_) @local.value)
(while_statement (value_binding_pattern) "=" . (_) @local.value)
(for_statement collection: (_) @local.value)

(type_identifier) @local.excluded
; user.name, .name, and name: in a call
(navigation_suffix (simple_identifier) @local.excluded)
(prefix_expression "." (simple_identifier) @local.excluded)
(value_argument_label (simple_identifier) @local.excluded)
(parameter external_name: (simple_identifier) @local.excluded)
(function_declaration name: (simple_identifier) @local.excluded)
; A property of a type is not a local.
(class_body (property_declaration name: (pattern bound_identifier: (simple_identifier) @local.excluded)))
(enum_class_body (property_declaration name: (pattern bound_identifier: (simple_identifier) @local.excluded)))
(protocol_property_declaration name: (pattern bound_identifier: (simple_identifier) @local.excluded))
