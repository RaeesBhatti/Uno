// Limit failure is explicit and consumes the sole builder owner.
import "uno:bounded_text" as boundedText

export function main(): Int {
  let =start = boundedText.create(maxBytes: 3)
  return match boundedText.appendSlice(
    builder: start,
    source: "abc",
    from: 0,
    to: 3,
  ) {
    Err(_) => 1,
    Ok(=full) => match boundedText.appendByte(builder: full, byte: 100) {
      Ok(=builder) => {
        let _ = boundedText.finish(builder: builder)
        produce 1
      },
      Err(_) => 42,
    },
  }
}
