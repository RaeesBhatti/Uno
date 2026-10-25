function invoke(using: () => Int): Int {
  return using()
}

function answer(): Int {
  return 42
}

export function main(): Int {
  let captured = 41
  let closure = () => match captured + 1 {
    Ok(value) => value,
    Err(error) => panic("nullary callback arithmetic: " + inspect(error)),
  }
  return if (invoke(using: answer) == 42 && invoke(using: closure) == 42) {
    produce 42
  } else {
    produce 1
  }
}
