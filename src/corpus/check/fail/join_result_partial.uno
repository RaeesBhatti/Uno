type Fail =
  | Failed

function pick(flag: Bool): Result<Int, Fail> {
  let value = flag ? Ok(1) : Err("text")
  return value
}

export function main(): Int {
  return match pick(flag: true) | Ok(n) => n | Err(_) => 0
}
