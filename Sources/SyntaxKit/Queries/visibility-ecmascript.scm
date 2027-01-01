; Only the declaring file can use a name that a module declares at its top level without `export`.
(program (function_declaration name: (identifier) @private))
(program (generator_function_declaration name: (identifier) @private))
(program (class_declaration name: (_) @private))
(program (lexical_declaration (variable_declarator name: (identifier) @private)))
(program (variable_declaration (variable_declarator name: (identifier) @private)))

; Matches `export { a, b as c }`, `export default a`, and TypeScript's `export = a`.
(export_specifier name: (identifier) @exported)
(export_statement (identifier) @exported)
; Matches `module.exports = a`, `exports.b = a`, and `module.exports = { a, b: c }`.
(assignment_expression
  left: (member_expression) @_target
  right: (identifier) @exported
  (#match? @_target "^(module[.])?exports"))
(assignment_expression
  left: (member_expression) @_target
  right: (object [
    (shorthand_property_identifier) @exported
    (pair value: (identifier) @exported)])
  (#match? @_target "^(module[.])?exports"))
