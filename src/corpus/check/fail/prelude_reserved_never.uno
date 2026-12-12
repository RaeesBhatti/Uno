type Never =
  | Nope

function bottom(): Never {
  return Nope
}

export function main(): Int {
  let value: Int = bottom()
  return value
}
