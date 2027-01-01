; The grammar's locals.scm captures the declared names and every scope except the whole file.
; The file is a scope too, because top-level statements declare locals outside any block.
(compilation_unit) @local.scope

[
  (parameter_list)
  (bracketed_parameter_list)
  (implicit_parameter)
  (receiver_parameter)
] @local.parameters

(type_parameter name: (identifier) @local.excluded)
(_ type: (identifier) @local.excluded)
(member_access_expression name: (identifier) @local.excluded)
(member_binding_expression name: (identifier) @local.excluded)
(argument name: (identifier) @local.excluded)
(attribute_argument name: (identifier) @local.excluded)
(method_declaration name: (identifier) @local.excluded)
(local_function_statement name: (identifier) @local.excluded)
; The `Total` of `new Order { Total = total }`.
(initializer_expression (assignment_expression left: (identifier) @local.excluded))
; record Point(int X, int Y) declares properties.
(record_declaration (parameter_list (parameter name: (identifier) @local.excluded)))
