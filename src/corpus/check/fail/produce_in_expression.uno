function go(flag: Bool): Int {
  let x = flag ? produce 99 : 1
  return x
}

export function main(): Int {
  return go(flag: true)
}
