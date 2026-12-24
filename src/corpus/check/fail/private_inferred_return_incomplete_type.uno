// E0311: an omitted private return type must synthesize a complete interface.
function absent() {
  return None
}

export function wrong(): Option<String> {
  return absent()
}
