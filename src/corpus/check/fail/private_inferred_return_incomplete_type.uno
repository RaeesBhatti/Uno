// E0311: an omitted private return type must synthesize a complete interface.
function absent(seed: Int) {
  seed
  return None
}
export function wrong(seed: Int): Option<String> {
  return absent(seed: seed)
}
