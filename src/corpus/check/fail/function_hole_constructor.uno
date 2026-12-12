function id<T>(x: T): T {
  return x
}

export function main(): Int {
  let wrapped = Some(id)
  return match wrapped | Some(f) => f(x: 1) | None => 0
}
