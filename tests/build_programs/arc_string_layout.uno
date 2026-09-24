// Executable proof for the final compiler-owned String/Bytes header and flat
// backing layout. Public tag activation remains atomic with other aggregates.
extern "rt:compiler/arc" {
  function stringProbe as rawStringProbe(unused: Int): Int
}

export function main(): Int {
  return rawStringProbe(unused: 0)
}
