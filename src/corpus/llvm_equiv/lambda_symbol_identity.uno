function first(value: Int): Int {
  let apply = (item: Int) => match item + value | Ok(sum) => sum | Err(_) => 0
  return apply(item: 19)
}

function other(value: Int): Int {
  let apply = (item: Int) => match item + value | Ok(sum) => sum | Err(_) => 0
  return apply(item: 20)
}

export function main(): Int {
  return if (first(value: 1) == 20 && other(value: 2) == 22) {
    produce 42
  } else {
    produce 1
  }
}
