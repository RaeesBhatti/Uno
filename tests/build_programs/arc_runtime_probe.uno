// Focused executable proof for the compiler-emitted aggregate ARC kernel.
// The private runtime value never crosses into ordinary Uno data.
extern "rt:compiler/arc" {
  function probe as rawProbe(unused: Int): Int
}

export function main(): Int {
  return rawProbe(unused: 0)
}
