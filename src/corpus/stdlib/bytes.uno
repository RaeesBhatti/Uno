import "uno:bytes"
export function main(): Int {
  let b = bytes.fromUtf8(of: "hi")
  let n = bytes.length(of: b)
  let joined = bytes.concatAll(chunks: [
    bytes.fromUtf8(of: "h"),
    bytes.empty,
    bytes.fromUtf8(of: "i"),
  ])
  let found = bytes.indexOf(
    in: bytes.fromUtf8(of: "abc abc"),
    needle: bytes.fromUtf8(of: "abc"),
    from: 1,
  )
  return if (bytes.toUtf8(of: joined) == Some("hi") && found == Some(4)) {
    produce n
  } else {
    produce 0
  }
}
