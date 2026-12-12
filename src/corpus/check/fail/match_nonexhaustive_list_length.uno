function head(items: List<Int>): Int {
  return match items | [] => 0 | [first, _, ..._] => first
}

export function main(): Int {
  return head(items: [1])
}
