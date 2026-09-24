import "uno:schema" as schema

// Compiler-lowered shape calls may use this generated-code hook, but it must
// never become part of Uno's source-level standard-library surface.
export let leaked = schema.compilerShapeMembers
