type Switch =
  | On
  | Off

// E0423: a statement `if` drops the value of either branch.
function count(from: Int): Int {
  return from
}

function observe(ready: Switch): void {
  if (ready == On) {
    count(from: 1)
  } else {
    count(from: 2)
  }
  return void
}

export function main(): Int {
  observe(ready: On)
  return 0
}
