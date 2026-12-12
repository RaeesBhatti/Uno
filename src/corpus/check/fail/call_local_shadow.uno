import "uno:string" as string

function add(left: Int, right: Int): Int {
  return left == right ? 0 : left
}

function shadowed(): Int {
  let add = (text: String) => string.length(of: text)
  return add(left: 1, right: 2)
}

export function main(): Int {
  return shadowed() == add(left: 1, right: 2) ? 0 : 1
}
