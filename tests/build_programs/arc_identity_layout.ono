// Compiler-owned fresh identity, exact pointer comparison, retention through
// an ARC named event, address-lifetime protection, and exact budget return.
extern "rt:compiler/arc" {
  function identityProbe as rawIdentityProbe(iterations: Int): Int
}

export function main(): Int {
  return rawIdentityProbe(iterations: 100000)
}
