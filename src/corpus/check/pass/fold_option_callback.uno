import "uno:list"

export function main(): Int {
  let candidates = list.map(over: [1, 2], transform: (item: Int) => Some(item))
  let initial: List<Int> = []
  let result = list.fold(over: candidates, from: initial, with: (collected, candidate) => match candidate {
    None => collected,
    Some(item) => list.prepend(item: item, onto: collected),
  })
  return match list.length(of: result) { Ok(length) => length, Err(_) => 0 }
}
