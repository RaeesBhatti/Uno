import "file:../../build_programs/helper.uno"

export function main(): Int {
  return match helper.double(of: "twenty-one") | Ok(value) => value | Err(_) => 0
}
