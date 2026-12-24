// E0419: braces around the arm do not consume its linear value.
type Mode = One | Two

type =File = File(fd: Int)

function open(): =File {
  return File(fd: 1)
}

function observe(mode: Mode): void {
  match mode {
    One => { open() },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One)
  observe(mode: Two)
  return 0
}
