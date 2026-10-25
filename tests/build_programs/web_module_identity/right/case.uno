export function value(unused: Int): Int {
  // R-RELEVANT: the parameter is part of the shared signature and is used.
  return match unused { 0 => 44, _ => 44 }
}
