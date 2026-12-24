// E0423: nothing reads what an arm of a statement `match` produces.
type Mode = One | Two

type Failure = Failure(message: String)

function save(value: Int): Result<Int, Failure> {
  return value == 0 ? Err(Failure(message: "nothing to save")) : Ok(value)
}

function observe(mode: Mode): void {
  match mode {
    One => { produce save(value: 0) },
    Two => void,
  }
  return void
}

export function main(): Int {
  observe(mode: One)
  observe(mode: Two)
  return 0
}
