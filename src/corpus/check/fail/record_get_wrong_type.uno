import "uno:record" as record

type Token =
  | Token(n: Int)

export function main(): Int {
  let value: Option<Token> = record.get(record: { a: 1, b: 2 }, key: "a")
  return match value | Some(_) => 1 | None => 0
}
