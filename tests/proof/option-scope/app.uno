import "file:./mixed.uno" as mixed
import "file:./plain.uno" as plain

export function main(): Int {
  return mixed.isNone(o: match plain.nothing() | None => mixed.nothing() | Some(n) => Some(n))
}
