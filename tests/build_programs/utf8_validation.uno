// `bytes.toUtf8` reads eight bytes at a time while they are ASCII. Each sequence
// here therefore starts at every offset within a word, before and after text
// that fills words.

import "uno:bytes" as bytes
import "uno:list" as list
import "uno:log" as log
import "uno:string" as string

export function main(): Int {
  return match requireAll() {
    Ok(_) => 0,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}

function requireAll(): Result<void, Failure> {
  try requireAscii()
  try requireValid()
  return requireInvalid()
}

test "toUtf8 accepts ASCII of every length around a word" {
  return requireAscii()
}

test "toUtf8 accepts well-formed sequences at every offset" {
  return requireValid()
}

test "toUtf8 rejects ill-formed sequences at every offset" {
  return requireInvalid()
}

type Failure = Failure(message: String)

function requireAscii(): Result<void, Failure> {
  return list.fold(
    over: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 63, 64, 65],
    from: Ok(void),
    with: (done: Result<void, Failure>, length: Int) => {
      let text = ascii(length: length)
      produce string.length(of: text) == length && bytes.toUtf8(of: bytes.fromUtf8(of: text)) == Some(text)
        ? done
        : Err(Failure(message: "rejected ASCII of length " + inspect(length)))
    },
  )
}

function requireValid(): Result<void, Failure> {
  // The first and last code point of each width, and those beside surrogates.
  return requireEach(sequences: [
    [0], [127],
    [194, 128], [223, 191],
    [224, 160, 128], [237, 159, 191], [238, 128, 128], [239, 191, 191],
    [240, 144, 128, 128], [244, 143, 191, 191],
    [195, 169, 226, 130, 172, 240, 159, 152, 131],
  ], valid: ValidUtf8)
}

function requireInvalid(): Result<void, Failure> {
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

function requireEach(sequences: List<List<Int>>, valid: Encoding): Result<void, Failure> {
  return list.fold(
    over: sequences,
    from: Ok(void),
    with: (done: Result<void, Failure>, sequence: List<Int>) => list.fold(
      over: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
      from: done,
      with: (done: Result<void, Failure>, before: Int) => list.fold(
        over: [0, 1, 7, 8, 17],
        from: done,
        with: (done: Result<void, Failure>, after: Int) => {
          let input = bytes.concatAll(chunks: [
            bytes.fromUtf8(of: ascii(length: before)),
            bytes.u8List(of: sequence),
            bytes.fromUtf8(of: ascii(length: after)),
          ])
          let output = match bytes.toUtf8(of: input) {
            Some(text) => Some(bytes.toIntList(of: bytes.fromUtf8(of: text))),
            None => None,
          }
          produce output == (valid == ValidUtf8 ? Some(bytes.toIntList(of: input)) : None)
            ? done
            : Err(Failure(message: "wrong answer for " + inspect(sequence) + " after " + inspect(before) + " and before " + inspect(after)))
        },
      ),
    ),
  )
}

function ascii(length: Int): String {
  return match string.repeat(of: "~", count: length) {
    Ok(text) => text,
    Err(_) => "",
  }
}
