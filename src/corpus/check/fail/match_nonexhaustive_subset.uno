type Method =
  | Get
  | Post
  | Head
  | Delete

type Safe = { Get, Head } of Method

function score(method: Safe, n: Int): Int {
  return match method | Get => 1 | Get if n > 0 => 2
}

export function main(): Int {
  return score(method: Head, n: 1)
}
