// E0418: type with a linear field must itself be declared linear.
type =File = File(fd: Int)
type Held = Held(file: =File)

function main(): Int {
  return 0
}
