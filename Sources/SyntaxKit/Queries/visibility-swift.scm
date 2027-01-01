; Only the declaring file can use a declaration marked `private` or `fileprivate`.
; `private(set)` makes only the setter private, so the patterns skip it.
(function_declaration
  (modifiers (visibility_modifier) @_visibility)
  name: (simple_identifier) @private
  (#match? @_visibility "^(file)?private$"))
(property_declaration
  (modifiers (visibility_modifier) @_visibility)
  name: (pattern bound_identifier: (simple_identifier) @private)
  (#match? @_visibility "^(file)?private$"))
(class_declaration
  (modifiers (visibility_modifier) @_visibility)
  name: (type_identifier) @private
  (#match? @_visibility "^(file)?private$"))
(protocol_declaration
  (modifiers (visibility_modifier) @_visibility)
  name: (type_identifier) @private
  (#match? @_visibility "^(file)?private$"))
(typealias_declaration
  (modifiers (visibility_modifier) @_visibility)
  name: (type_identifier) @private
  (#match? @_visibility "^(file)?private$"))
