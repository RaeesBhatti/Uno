// E0423: an early `produce` leaves the arm with a value nobody reads.
type Mode = One | Two

function observe(mode: Mode, ready: Bool): void {
  match mode {
    One => {
      let label = "one"
      if (ready) { produce label }
      produce void
    },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One, ready: true)
  observe(mode: Two, ready: true)
  return 0
}
