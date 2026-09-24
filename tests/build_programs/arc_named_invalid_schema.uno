extern "rt:compiler/arc" {
  function namedInvalidProbe as rawNamedInvalidProbe(mode: Int): Int
}

export function main(): Int {
  return rawNamedInvalidProbe(mode: 0)
}
