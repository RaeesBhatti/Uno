// uno:bool — protocol methods for language type `Bool`.

/// Required so untagged templates can hole `Bool` values (R-TEMPLATE-TOSTRING).
export function toString(of: Bool): String {
  return of ? "true" : "false"
}

/// Identity — `!` / `&&` / `||` desugar through `toBool` (R-TOBOOL).
export function toBool(of: Bool): Bool {
  return of
}

/// Equality — surface `==` / `!=` desugar to `eq` (R-OP-OVERLOAD).
export function eq(left: Bool, right: Bool): Bool {
  return left ? right : !right
}
