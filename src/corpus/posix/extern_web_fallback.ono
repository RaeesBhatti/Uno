function targetValue(unused: Int): Int {
  return unused
}

// POSIX must neither resolve nor emit this web-only implementation.
extern "./this-file-intentionally-does-not-exist.mjs" for web implements {
  webTarget as targetValue
}

export function main(): Int {
  return targetValue(unused: 0)
}
