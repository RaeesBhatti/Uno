// E0711 (R-CALL-LABELS): a let-bound lambda is called with its labels.
export function main(): Int {
  let identity = (value: Int) => value
  return identity(42)
}
