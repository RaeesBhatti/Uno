// Checked code/arity, retained immutable capture environment, borrowed apply,
// and iterative closure/environment destruction.
extern "rt:compiler/arc" {
  function closureProbe as rawClosureProbe(unused: Int): Int
}

export function main(): Int {
  return rawClosureProbe(unused: 100000)
}
