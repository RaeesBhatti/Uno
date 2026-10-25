export function value(unused: Int): Int {
  // R-RELEVANT: the parameter is part of the shared signature and is used.
  return match unused { 0 => 2, _ => 2 }
}

extern "./vendor/value.mjs" for web implements {
  value
}
