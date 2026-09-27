export type Chain = End | Link(rest: Chain)

export function bad(value: Chain, other: Chain): Chain {
  return match value {
    End => End,
    Link(rest) => bad(value: rest, other: bad(value: value, other: other)),
  }
}
