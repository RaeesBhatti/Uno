// Only `uno:json_value` may carry a Bool payload; a user type named like it may not.
type Value =
  | JsonNull
  | JsonBool(Bool)

function code(value: Value): Int {
  return match value | JsonNull => 0 | JsonBool(_) => 1
}

export function main(): Int {
  return code(value: JsonNull)
}
