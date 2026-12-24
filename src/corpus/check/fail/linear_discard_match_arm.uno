// E0419: a statement `match` drops the linear value of one arm even when
// another arm is `void`.
type Mode = One | Two

type =File = File(fd: Int)

function open(): =File {
  return File(fd: 1)
}

function observe(mode: Mode): void {
  match mode {
    One => open(),
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One)
  observe(mode: Two)
  return 0
}
