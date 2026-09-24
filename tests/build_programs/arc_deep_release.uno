// A 100,000-object ownership chain must be destroyed without consuming the
// native call stack. The compiler runtime builds this private aggregate graph
// iteratively so the test isolates the destructor rather than Uno recursion.
extern "rt:compiler/arc" {
  function deepProbe as rawDeepProbe(depth: Int): Int
}

export function main(): Int {
  return rawDeepProbe(depth: 100000)
}
