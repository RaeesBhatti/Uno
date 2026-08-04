// E0421: lambdas cannot capture linear bindings (v1).
type =File = File(fd: Int)

function close(file: =File, seed: Int): Int {
  let File(fd) = file
  return if (fd < 0) {
    produce seed
  } else {
    produce seed
  }
}

function open(seed: Int): =File {
  return File(fd: seed)
}

function main(): Int {
  let =file = open(seed: 1)
  let f = () => close(file: file, seed: 0)
  return f()
}
