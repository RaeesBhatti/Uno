// E0421: v1 has no ownership-aware List container operations.
type =File = File(fd: Int)

function main(): Int {
  let =file = File(fd: 1)
  let =files = [file]
  files
  return 0
}
