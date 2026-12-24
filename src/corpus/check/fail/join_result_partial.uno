type Fail =
  | Failed

type Switch =
  | On
  | Off

function pick(flag: Switch): Result<Int, Fail> {
  let value = flag == On ? Ok(1) : Err("text")
  return value
}

export function main(): Int {
  return match pick(flag: On) | Ok(n) => n | Err(_) => 0
}
