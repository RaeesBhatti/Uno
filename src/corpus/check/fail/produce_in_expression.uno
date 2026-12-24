type Switch =
  | On
  | Off

function go(flag: Switch): Int {
  let x = flag == On ? produce 99 : 1
  return x
}

export function main(): Int {
  return go(flag: On)
}
