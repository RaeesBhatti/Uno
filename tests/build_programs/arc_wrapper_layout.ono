// Uniform Some/Ok/Err wrapper backing: retained projection and a 100,000-node
// destruction chain must remain bounded by the managed budget and native stack.
extern "rt:compiler/arc" {
  function wrapperProbe as rawWrapperProbe(depth: Int): Int
}

export function main(): Int {
  return rawWrapperProbe(depth: 100000)
}
