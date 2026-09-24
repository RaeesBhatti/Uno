// Array/prepend/append nodes, exact suffix views, non-owning flat cache,
// structural equality, and constant-stack persistent-spine destruction.
extern "rt:compiler/arc" {
  function listProbe as rawListProbe(depth: Int): Int
}

export function main(): Int {
  return rawListProbe(depth: 100000)
}
