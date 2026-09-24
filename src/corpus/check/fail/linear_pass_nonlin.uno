// E0418: linear value passed to a non-linear parameter.
type =File = File(fd: Int)

function takesInt(n: Int): Int {
  return n
}

function open(seed: Int): =File {
  return File(fd: seed)
}

function main(): Int {
  let =file = open(seed: 1)
  return takesInt(n: file)
}
