import { Holder, Empty } from "file:./clean.uno"
import "file:./opt.uno" as opt

export function main(): Int {
  let holder = Holder(box: Empty, count: 0)
  return match opt.wrap(n: holder.count) | Some(n) => n | None => 1
}
