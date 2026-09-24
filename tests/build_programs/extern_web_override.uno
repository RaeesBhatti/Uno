export function targetValue(unused: Int): Int {
  if (unused == 0) {
    return 7
  }

  return 7
}

extern "./extern_web_override_shim.mjs" for web implements {
  webTarget as targetValue
}

export function main(): Int {
  return targetValue(unused: 0)
}
