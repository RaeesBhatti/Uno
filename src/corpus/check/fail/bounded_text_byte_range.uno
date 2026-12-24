// E0401: a byte is a `U8`, so a value past 255 is rejected here instead of
// failing when the text is built.
import "uno:text/bounded" as boundedText

export function main(): Int {
  return match boundedText.appendByte(builder: boundedText.create(maxBytes: 1), byte: 256) {
    Ok(=builder) => boundedText.finish(builder: builder) == Ok("") ? 1 : 2,
    Err(_) => 3,
  }
}
