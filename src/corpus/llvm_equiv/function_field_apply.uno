type Box<T> = Box(complete: (value: T) => T)

function apply<T>(box: Box<T>, value: T): T {
  return box.complete(value: value)
}

export function main(): Int {
  let box = Box(complete: (value: Int) => match value + 1 {
    Err(_) => 0,
    Ok(next) => next,
  })
  return apply(box: box, value: 41)
}
