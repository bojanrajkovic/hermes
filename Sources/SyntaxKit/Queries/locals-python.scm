; A name that is assigned in a loop, `with`, or `if` belongs to the whole function.
[
  (module)
  (function_definition)
  (lambda)
] @local.scope.function
[
  (class_definition)
  (list_comprehension)
  (set_comprehension)
  (dictionary_comprehension)
  (generator_expression)
] @local.scope

[(parameters) (lambda_parameters)] @local.parameters
(parameters (identifier) @local.definition)
(lambda_parameters (identifier) @local.definition)
(default_parameter name: (identifier) @local.definition)
(typed_parameter . (identifier) @local.definition)
(typed_default_parameter name: (identifier) @local.definition)
; *args and **kwargs
(list_splat_pattern (identifier) @local.definition)
(dictionary_splat_pattern (identifier) @local.definition)

(assignment left: (identifier) @local.definition)
(named_expression name: (identifier) @local.definition.hoisted)
(for_statement left: (identifier) @local.definition)
(for_in_clause left: (identifier) @local.definition)
(pattern_list (identifier) @local.definition)
(tuple_pattern (identifier) @local.definition)
(list_pattern (identifier) @local.definition)
; with open(path) as file, except OSError as error
(as_pattern alias: (as_pattern_target (identifier) @local.definition))
(as_pattern alias: (as_pattern_target (tuple (identifier) @local.definition)))
; case [first, *rest], case Point() as point
(as_pattern (case_pattern) (identifier) @local.definition)
(case_pattern (dotted_name . (identifier) @local.definition .))
(keyword_pattern (dotted_name . (identifier) @local.definition .))
(splat_pattern (identifier) @local.definition)

(assignment right: (_) @local.value)
(for_statement right: (_) @local.value)
(for_in_clause right: (_) @local.value)

(attribute attribute: (identifier) @local.excluded)
(keyword_argument name: (identifier) @local.excluded)
(keyword_pattern . (identifier) @local.excluded)
(function_definition name: (identifier) @local.excluded)
(type (identifier) @local.excluded)
; The definition query covers the names that a module or a class assigns directly.
(module (expression_statement (assignment left: (identifier) @local.excluded)))
(class_definition body: (block (expression_statement (assignment left: (identifier) @local.excluded))))
