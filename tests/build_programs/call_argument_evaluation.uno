// Rebinding names may change register order, never source evaluation order.
function first(): String { return panic("SOURCE_FIRST") }
function last(): String { return panic("SOURCE_LAST") }

function combine(first: String, last: String): String { return first + last }

export function main(): Int {
  let reference = combine
  let result = reference(last: last(), first: first())
  return if (result == "unreachable") { produce 0 } else { produce 1 }
}
