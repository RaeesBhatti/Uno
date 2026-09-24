// E0421: lambdas cannot take linear parameters (v1).
type =File = File(fd: Int)

function main(): Int {
  let f = (file: =File) => {
    let File(fd) = file
    produce if (fd < 0) {
      produce 0
    } else {
      produce 0
    }
  }
  return f(file: File(fd: 1))
}
