// Non-tail recursion proves native startup honors its explicit managed-thread
// stack instead of silently falling back to the platform main-thread stack.
function countFrames(remaining: Int): Int {
  if (remaining == 0) {
    return 0
  }
  let next = match remaining - 1 {
    Ok(value) => value,
    Err(_) => panic("startup stack decrement invariant"),
  }
  let below = countFrames(remaining: next)
  return match below + 1 {
    Ok(value) => value,
    Err(_) => panic("startup stack increment invariant"),
  }
}

export function main(): Int {
  return if (countFrames(remaining: 200000) == 200000) {
    produce 42
  } else {
    produce 1
  }
}
