// E0419: nor does producing it, or a nested `if`.
type Mode = One | Two

type =File = File(fd: Int)

function open(): =File {
  return File(fd: 1)
}

function observe(mode: Mode, ready: Bool): void {
  match mode {
    One => { if (ready) { produce open() } },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One, ready: true)
  observe(mode: Two, ready: true)
  return 0
}
