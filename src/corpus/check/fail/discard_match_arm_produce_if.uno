// E0423: nor what a nested `if` of that arm produces, on either path.
type Mode = One | Two

type Switch =
  | On
  | Off

function observe(mode: Mode, ready: Switch): void {
  match mode {
    One => { if (ready == On) { produce 5 } else { produce 6 } },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One, ready: On)
  observe(mode: Two, ready: On)
  return 0
}
