function capture(parts: List<String>, holes: List<Int>): Int {
  return match parts {
    [_, _] => match holes {
      [value] => value,
      _ => 1,
    },
    _ => 2,
  }
}

export function main(): Int {
  let answer = 42
  let captured = capture`answer = ${answer}`
  if (captured == 42) {
    return 0
  } else {
    return 3
  }
}
