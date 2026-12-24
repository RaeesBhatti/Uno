// `bytes.toUtf8` reads eight bytes at a time while they are ASCII. Each sequence
// here therefore starts at every offset within a word, before and after text
// that fills words.

import "uno:bytes" as bytes
import "uno:list" as list
import "uno:string" as string

export function main(): Int {
  requireAscii()
  requireValid()
  requireInvalid()
  return 0
}

test "toUtf8 accepts ASCII of every length around a word" {
  requireAscii()
}

test "toUtf8 accepts well-formed sequences at every offset" {
  requireValid()
}

test "toUtf8 rejects ill-formed sequences at every offset" {
  requireInvalid()
}

function requireAscii(): void {
  return list.fold(
    over: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 63, 64, 65],
    from: void,
    with: (done: void, length: Int) => {
      let text = ascii(length: length)
      produce bytes.toUtf8(of: bytes.fromUtf8(of: text)) == Some(text)
        ? done
        : panic("rejected ASCII of length " + inspect(length))
    },
  )
}

function requireValid(): void {
  // The first and last code point of each width, and those beside surrogates.
  return requireEach(sequences: [
    [0], [127],
    [194, 128], [223, 191],
    [224, 160, 128], [237, 159, 191], [238, 128, 128], [239, 191, 191],
    [240, 144, 128, 128], [244, 143, 191, 191],
    [195, 169, 226, 130, 172, 240, 159, 152, 131],
  ], valid: ValidUtf8)
}

function requireInvalid(): void {
  return requireEach(sequences: [
    // Stray continuations and bytes that begin no sequence.
    [128], [191], [195, 169, 128], [245, 128, 128, 128], [248, 136, 128, 128, 128], [254], [255],
    // Overlong forms.
    [192, 128], [193, 191], [224, 128, 128], [224, 159, 191], [240, 128, 128, 128], [240, 143, 191, 191],
    // Surrogates.
    [237, 160, 128], [237, 175, 191], [237, 176, 128], [237, 191, 191],
    // Past U+10FFFF.
    [244, 144, 128, 128], [247, 191, 191, 191],
    // Truncated, at the end of the text or before ASCII.
    [194], [224, 160], [226], [240, 144, 128], [240, 144], [240],
    // A later byte that continues nothing.
    [194, 65], [224, 160, 65], [240, 144, 128, 65], [226, 40, 161],
  ], valid: InvalidUtf8)
}

type Encoding =
  | ValidUtf8
  | InvalidUtf8

function requireEach(sequences: List<List<Int>>, valid: Encoding): void {
  return list.fold(
    over: sequences,
    from: void,
    with: (done: void, sequence: List<Int>) => list.fold(
      over: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
      from: done,
      with: (done: void, before: Int) => list.fold(
        over: [0, 1, 7, 8, 17],
        from: done,
        with: (done: void, after: Int) => {
          let input = bytes.concatAll(chunks: [
            bytes.fromUtf8(of: ascii(length: before)),
            bytes.fromIntList(of: sequence),
            bytes.fromUtf8(of: ascii(length: after)),
          ])
          let output = match bytes.toUtf8(of: input) {
            Some(text) => Some(bytes.toIntList(of: bytes.fromUtf8(of: text))),
            None => None,
          }
          produce output == (valid == ValidUtf8 ? Some(bytes.toIntList(of: input)) : None)
            ? done
            : panic("wrong answer for " + inspect(sequence) + " after " + inspect(before) + " and before " + inspect(after))
        },
      ),
    ),
  )
}

function ascii(length: Int): String {
  return match string.repeat(of: "~", count: length) {
    Ok(text) => text,
    Err(_) => panic("UTF-8 test text is too long"),
  }
}
