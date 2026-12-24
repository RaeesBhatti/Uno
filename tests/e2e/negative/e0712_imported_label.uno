import "file:../../build_programs/helper.uno"

export function main(): Int {
  return match helper.double(value: 21) | Ok(value) => value | Err(_) => 0
}
