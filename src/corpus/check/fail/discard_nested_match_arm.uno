// E0423: a statement `match` nested in an arm is still a statement.
type Outcome = Done | Pending

function count(from: Int): Int {
  return from
}

function observe(first: Outcome, second: Outcome): void {
  match first {
    Done => match second {
      Done => void,
      Pending => { count(from: 2) },
    },
    Pending => void,
  }
  return void
}

export function main(): Int {
  observe(first: Done, second: Pending)
  return 0
}
