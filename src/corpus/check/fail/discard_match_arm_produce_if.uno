// E0423: nor what a nested `if` of that arm produces, on either path.
type Mode = One | Two

function observe(mode: Mode, ready: Bool): void {
  match mode {
    One => { if (ready) { produce 5 } else { produce 6 } },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One, ready: true)
  observe(mode: Two, ready: true)
  return 0
}
