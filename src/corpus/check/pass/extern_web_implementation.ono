function fallback(value: Int): Int {
  return value
}

extern "./web-implementation.mjs" for web implements {
  run as fallback
}

export function main(): Int {
  return fallback(value: 0)
}
