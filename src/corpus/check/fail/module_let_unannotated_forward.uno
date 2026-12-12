let limit = defaultLimit(scale: 1)

function defaultLimit(scale: Int): String {
  return scale == 1 ? "ten" : "eleven"
}

function same(n: Int): Int {
  return n
}

export function main(): Int {
  return same(n: limit)
}
