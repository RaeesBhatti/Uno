// Labels, rather than source position, associate call arguments with parameters.
type =File = File(fd: Int)

function consume(seed: Int, file: =File): Int {
  let File(fd) = file
  return if (fd == seed) {
    produce seed
  } else {
    produce seed
  }
}

function main(): Int {
  let =file = File(fd: 1)
  return consume(file: file, seed: 1)
}
