export type Bit =
  | On
  | Off

export function box(o: Option<List<Int>>): List<List<Int>> {
  return match o | None => [] | Some(xs) => [xs]
}

export function boxStrings(o: Option<List<String>>): List<List<String>> {
  return match o | None => [] | Some(xs) => [xs]
}

export function firstOf<T>(xs: List<T>): Option<T> {
  return match xs | [] => None | [x, ..._] => Some(x)
}

export function pick(o: Option<List<Int>>): Option<Int> {
  return match o | None => None | Some(xs) => firstOf(xs)
}

export function other(b: Bit): Bit {
  return match b | On => Off | Off => On
}

export function flip(o: Option<Bit>): Option<Bit> {
  return match o | None => None | Some(b) => Some(other(b))
}

export function main(): Int {
  return match pick(o: Some([1])) {
    Some(n) => match flip(o: Some(On)) {
      Some(_) => match box(o: None) {
        [] => match boxStrings(o: None) | [] => n | [_, ..._] => 2,
        [_, ..._] => 3,
      },
      None => 4,
    },
    None => 5,
  }
}
