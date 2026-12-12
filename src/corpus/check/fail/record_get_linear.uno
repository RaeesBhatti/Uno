import "uno:record" as record

type =Ticket =
  | Ticket(n: Int)

export function main(): Int {
  let =tickets = { a: Ticket(n: 1), b: Ticket(n: 2) }
  let found = record.get(record: tickets, key: "missing")

  return match found | Some(_) => 1 | None => 0
}
