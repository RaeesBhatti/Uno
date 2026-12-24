// Tail-recursive sum — must not stack overflow with self-tail → while.
import "uno:list"
import "uno:log"

function sum(of: List<Int>, acc: Int): Result<Int, ArithError> {
  return match of {
    [] => Ok(acc),
    [x, ...rest] => {
      let next = try acc + x
      produce sum(of: rest, acc: next)
    },
  }
}

function range(from: Int, to: Int, acc: List<Int>): Result<List<Int>, ArithError> {
  if (from >= to) {
    return Ok(acc)
  }

  let next = try from + 1
  return range(from: next, to, acc: list.prepend(item: from, onto: acc))
}

export function main(): Result<Int, ArithError> {
  // Depth must exceed V8's recursion limit without self-tail → while
  // (ordinary ECMAScript recursion overflows around ~8k frames on this host).
  let xs = try range(from: 0, to: 10000, acc: [])
  let total = try sum(of: xs, acc: 0)
  // 0..9999 sum = 9999*10000/2 = 49995000
  if (!(total == 49995000)) {
    log.error(message: "assertion failed")
    return Ok(1)
  }

  log.info(message: "tail ok")
  return Ok(0)
}
