// Invalid source ranges are internal invariant violations, not limit errors.
import "uno:bounded_text" as boundedText

export function main(): Int {
  return match boundedText.appendSlice(
    builder: boundedText.create(maxBytes: 1),
    source: "a",
    from: 0,
    to: 2,
  ) {
    Ok(=builder) => if (boundedText.finish(builder: builder) == "") { produce 1 } else { produce 1 },
    Err(_) => 1,
  }
}
