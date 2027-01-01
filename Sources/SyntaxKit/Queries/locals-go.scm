[
  (function_declaration)
  (method_declaration)
  (func_literal)
  (function_type)
  (method_elem)
  (block)
  (if_statement)
  (for_statement)
  (expression_switch_statement)
  (type_switch_statement)
  (expression_case)
  (type_case)
  (default_case)
  (communication_case)
] @local.scope

(parameter_list) @local.parameters
(parameter_declaration name: (identifier) @local.definition)
(variadic_parameter_declaration name: (identifier) @local.definition)
(short_var_declaration left: (expression_list (identifier) @local.definition))
(var_spec name: (identifier) @local.definition)
(const_spec name: (identifier) @local.definition)
(range_clause left: (expression_list (identifier) @local.definition) ":=")
; case message := <-messages:
(receive_statement left: (expression_list (identifier) @local.definition) ":=")
; switch shape := value.(type)
(type_switch_statement alias: (expression_list (identifier) @local.definition))

(short_var_declaration right: (_) @local.value)
(var_spec value: (_) @local.value)
(range_clause right: (_) @local.value)

(field_identifier) @local.excluded
(type_identifier) @local.excluded
(function_declaration name: (identifier) @local.excluded)
; The `Total` of `Order{Total: total}`.
(keyed_element key: (literal_element (identifier) @local.excluded))
