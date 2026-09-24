function stop(reason: String): Never {
  return panic(reason)
}

function valueOrStop(value: Option<Int>): Int {
  return match value | Some(found) => found | None => stop(reason: "missing value")
}

export function main(): Int {
  return valueOrStop(value: Some(1))
}
