// E0423: a statement `if` drops the value of either branch.
function count(from: Int): Int {
  return from
}

function observe(ready: Bool): void {
  if (ready) {
    count(from: 1)
  } else {
    count(from: 2)
  }
  return void
}

export function main(): Int {
  observe(ready: true)
  return 0
}
