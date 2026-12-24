// Canonical uno:text/bounded contract: empty construction, byte append, and
// source-slice append all preserve one explicit linear owner.
import "uno:text/bounded" as boundedText

export function main(): Int {
  let =emptyBuilder = boundedText.create(maxBytes: 0)
  let empty = boundedText.finish(builder: emptyBuilder)

  let =start = boundedText.create(maxBytes: 3)
  return match boundedText.appendByte(builder: start, byte: 97) {
    Err(_) => 1,
    Ok(=withA) => match boundedText.appendSlice(
      builder: withA,
      source: "zbcq",
      from: 1,
      to: 3,
    ) {
      Err(_) => 1,
      Ok(=complete) => {
        let text = boundedText.finish(builder: complete)
        produce if (empty == Ok("") && text == Ok("abc")) { produce 42 } else { produce 1 }
      },
    },
  }
}
