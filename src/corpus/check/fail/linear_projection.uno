// E0421: projection could silently discard the other fields of a linear value.
type =File = File(fd: Int)
type =Held = Held(file: =File, tag: Int)

function main(held: =Held): Int {
  return held.tag
}
