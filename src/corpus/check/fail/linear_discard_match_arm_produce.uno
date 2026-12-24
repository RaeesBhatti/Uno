// E0419: nor does producing it, or a nested `if`.
type Mode = One | Two

type =File = File(fd: Int)

type Switch =
  | On
  | Off

function open(): =File {
  return File(fd: 1)
}

function observe(mode: Mode, ready: Switch): void {
  match mode {
    One => { if (ready == On) { produce open() } },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One, ready: On)
  observe(mode: Two, ready: On)
  return 0
}
