function fallback(value: Int): Int {
  return value
}

extern "./first.mjs" for web implements {
  first as fallback
}

extern "./second.mjs" for web implements {
  second as fallback
}

export function main(): Int {
  return fallback(value: 0)
}
