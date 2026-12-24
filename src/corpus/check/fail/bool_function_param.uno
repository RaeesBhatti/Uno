function label(enabled: Bool): Int {
  return enabled ? 1 : 0
}

export function main(): Int {
  return label(enabled: true)
}
