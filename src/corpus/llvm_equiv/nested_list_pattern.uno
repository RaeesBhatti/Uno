type Shape =
  | Payload(Int)
  | Record(value: Int)

export function main(): Int {
  let values = [Record(value: 42)]
  return match values {
    [Payload(_)] => 1,
    [Record(value)] => value,
    _ => 2,
  }
}
