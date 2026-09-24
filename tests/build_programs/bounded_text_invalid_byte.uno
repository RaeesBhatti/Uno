// Invalid bytes are internal invariant violations, not output-limit errors.
import "uno:bounded_text" as boundedText

export function main(): Int {
  return match boundedText.appendByte(
    builder: boundedText.create(maxBytes: 1),
    byte: 256,
  ) {
    Ok(=builder) => if (boundedText.finish(builder: builder) == "") { produce 1 } else { produce 1 },
    Err(_) => 1,
  }
}
