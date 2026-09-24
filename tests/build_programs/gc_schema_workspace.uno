// Collector regression for ordinary-Uno schema traversal over a parsed JSON
// tree. A low heap cap must collect transient closure/list values without
// corrupting the input or encoded result.
import "uno:codec" as codec
import "uno:int"
import "uno:json" as json
import "uno:schema" as schema
import "posix:env" as env

let strings = json.codec(using: schema.list(of: schema.string))

export function main(): Int {
  let source = match env.args(unused: 0) {
    [_, provided] => provided,
    _ => jsonArray(index: 0, remaining: 500, acc: "["),
  }
  return match codec.decode(input: source, using: strings) {
    Err(_) => 2,
    Ok(value) => match codec.encode(value: value, using: strings) {
      Err(_) => 3,
      Ok(encoded) => if (encoded == source) { produce 0 } else { produce 4 },
    },
  }
}

function jsonArray(index: Int, remaining: Int, acc: String): String {
  if (remaining == 0) {
    return acc + "]"
  }
  let separator = if (index == 0) { produce "" } else { produce "," }
  let entry = "\"" + int.toString(of: index)
    + "-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\""
  let nextIndex = match index + 1 {
    Ok(value) => value,
    Err(_) => panic("schema workspace fixture index overflow"),
  }
  let nextRemaining = match remaining - 1 {
    Ok(value) => value,
    Err(_) => panic("schema workspace fixture count underflow"),
  }
  return jsonArray(
    index: nextIndex,
    remaining: nextRemaining,
    acc: acc + separator + entry,
  )
}
