// A source range past the text is clamped to it, as `string.slice` does.
import "uno:text/bounded" as boundedText

export function main(): Int {
  return match boundedText.appendSlice(
    builder: boundedText.create(maxBytes: 1),
    source: "a",
    from: 0,
    to: 2,
  ) {
    Ok(=builder) => boundedText.finish(builder: builder) == Ok("a") ? 42 : 2,
    Err(_) => 1,
  }
}
