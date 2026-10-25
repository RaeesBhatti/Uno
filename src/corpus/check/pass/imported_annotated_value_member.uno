import "file:./namespace_alias_model.uno" as dependency
// Public values expose the type explicitly declared by their defining module.
export function main(): Int { return dependency.answer }
