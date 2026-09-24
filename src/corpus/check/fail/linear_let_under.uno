// E0419: `_` / `let _` cannot discharge a linear value.
type =File = File(fd: Int)

function open(seed: Int): =File {
  return File(fd: seed)
}

function main(): Int {
  let _ = open(seed: 1)
  return 0
}
