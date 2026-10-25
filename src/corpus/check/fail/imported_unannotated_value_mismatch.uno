import "file:./exported_value_missing_type.uno" as dependency
// The dependency must fail with E0311 at its declaration, even though its
// incomplete imported metadata would otherwise hide this wrong return type.
export function wrong(unused: Int): String {
  unused
  return dependency.answer
}
