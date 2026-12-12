import "uno:record" as record

type Handle =
  | Handle(secret: Int, label: String)

export function main(): Int {
  let handle = Handle(secret: 1, label: "x")
  let value: Option<Int> = record.get(record: handle, key: "secret")

  return match value | Some(n) => n | None => 0
}
