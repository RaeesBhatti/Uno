function makeAdder(base: Int): (Int) => Int {
  return (left: Int) => {
    let offset = base
    produce (right: Int) => match left + right {
      Err(_) => offset,
      Ok(total) => match total + offset | Err(_) => 0 | Ok(value) => value,
    }
  }(20)
}

export function main(): Int {
  let add = makeAdder(base: 1)
  return add(21)
}
