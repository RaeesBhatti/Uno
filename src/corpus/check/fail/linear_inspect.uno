// E0421: inspect is not a consumer — linear operand is unsupported (v1).
type =File = File(fd: Int)

function open(seed: Int): =File {
  return File(fd: seed)
}

function main(): Int {
  let =file = open(seed: 1)
  return inspect(file) == "" ? 1 : 0
}
