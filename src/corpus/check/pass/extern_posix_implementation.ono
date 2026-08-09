function fallback(value: Int): Int {
  return value
}

extern "./host.h" for posix implements {
  "host_value" as fallback
}

export function main(): Int {
  return fallback(value: 0)
}
