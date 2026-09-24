extern "rt:compiler/arc" {
  function listInvalidProbe as rawListInvalidProbe(mode: Int): Int
}

export function main(): Int {
  return rawListInvalidProbe(mode: 1)
}
