import "file:./ambient.uno" as ambient
import "file:./opt.uno" as opt

export function main(): Int {
  let total = ambient.pairB(x: ambient.makePair())
  return match opt.wrap(n: ambient.twinB(x: ambient.makeTwin())) {
    Some(n) => match n == total | true => 0 | false => 1,
    None => 2,
  }
}
