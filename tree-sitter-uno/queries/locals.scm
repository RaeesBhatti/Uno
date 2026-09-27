; Local scopes / definitions (optional — used by some query predicates)

(source_file) @local.scope
(function_declaration) @local.scope
(law_declaration) @local.scope
(proof_declaration) @local.scope
(proof_block) @local.scope
(proof_match_arm) @local.scope
(block) @local.scope
(lambda_expression) @local.scope
(match_arm) @local.scope

(parameter name: (identifier) @local.definition)
(lambda_parameter name: (identifier) @local.definition)
(let_declaration name: (identifier) @local.definition)
(let_statement pattern: (binding_pattern name: (identifier) @local.definition))
(binding_pattern name: (identifier) @local.definition)
(function_declaration name: (identifier) @local.definition.function)
(type_declaration name: (type_identifier) @local.definition.type)
(extern_posix_function_type name: (type_identifier) @local.definition.type)
(extern_posix_function_operation name: (identifier) @local.definition.function)
(extern_posix_callback name: (identifier) @local.definition)
(import alias: (identifier) @local.definition.import)

(identifier) @local.reference
