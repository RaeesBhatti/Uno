// E0423: a statement `match` drops the value of every arm.
type Outcome = Done | Pending

function count(from: Int): Int {
  return from
}

function observe(outcome: Outcome): void {
  match outcome {
    Done => count(from: 1),
    Pending => void,
  }
  return void
}

export function main(): Int {
  observe(outcome: Done)
  observe(outcome: Pending)
  return 0
}
