export type Foo =
  | C1
  | C2
  | C3
  | C4

export function k(x: Foo): Int {
  return match x | C1 => 1 | C2 => 1 | _ => 0
}

export function j(x: Foo): Int {
  return match x | C3 => 0 | C4 => 0 | _ => 1
}

