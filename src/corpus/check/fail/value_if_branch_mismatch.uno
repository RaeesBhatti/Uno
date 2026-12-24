type Switch =
  | On
  | Off

function pick(flag: Switch): Int {
  let pair = {
    a: if (flag == On) {
      produce 1
    } else {
      produce "one"
    },
    b: 7,
  }
  return pair.b
}

export function main(): Int {
  return pick(flag: On)
}
