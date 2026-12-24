// E0423: an early `produce` leaves the arm with a value nobody reads.
type Mode = One | Two

type Switch =
  | On
  | Off

function observe(mode: Mode, ready: Switch): void {
  match mode {
    One => {
      let label = "one"
      if (ready == On) { produce label }
      produce void
    },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One, ready: On)
  observe(mode: Two, ready: On)
  return 0
}
