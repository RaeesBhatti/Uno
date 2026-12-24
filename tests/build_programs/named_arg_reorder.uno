import "uno:list"

type ReservedField = ReservedField(arguments: Int)

function select(first: Int, second: Int): Int {
  return second == 0 ? first : second
}

export function main(): Int {
  let chosen = select(second: 0, first: 42)
  let values = list.append(onto: [1], item: 2)
  let ReservedField(arguments) = ReservedField(arguments: 7)
  return if (chosen == 42 && values == [1, 2] && arguments == 7) {
    produce 0
  } else {
    produce panic("named arguments were emitted in source order")
  }
}
