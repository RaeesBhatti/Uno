import "file:../pass/namespace_alias_model.uno" as dependency
// E0841: complete imported value metadata must reject an incompatible return.
export function wrong(unused: Int): String {
  unused
  return dependency.answer
}
