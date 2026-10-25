// E0421: contextual callback types cannot admit an implicit linear lambda parameter.
type =File = File(fd: Int)

function apply(with: (file: =File) => Int): Int {
  return with(file: File(fd: 1))
}

export function main(): Int {
  return apply(with: (file) => {
    let File(fd) = file
    produce fd
  })
}
