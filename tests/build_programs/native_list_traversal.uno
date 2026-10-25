import "uno:list"

function build(remaining: Int, items: List<Int>): Result<List<Int>, ArithError> {
  if (remaining == 0) {
    return Ok(items)
  }
  let next = try remaining - 1
  return build(remaining: next, items: list.append(item: next, onto: items))
}

function sum(items: List<Int>, total: Int): Result<Int, ArithError> {
  return match items {
    [] => Ok(total),
    [head, ...tail] => {
      let next = try total + head
      produce sum(items: tail, total: next)
    },
  }
}

export function main(): Result<Int, ArithError> {
  let original = [1, 2, 3]
  let appended = list.append(item: 4, onto: original)
  let firstSum = try sum(items: appended, total: 0)
  let extended = list.append(item: 5, onto: appended)
  let prepended = list.prepend(item: 0, onto: appended)
  if (!(original == [1, 2, 3]) || !(appended == [1, 2, 3, 4])) {
    panic("List snapshots changed after traversal and append")
  }
  if (!(extended == [1, 2, 3, 4, 5]) || !(prepended == [0, 1, 2, 3, 4])) {
    panic("List append or prepend changed element order")
  }
  match prepended {
    [0, 1, ...suffix] => {
      if (!(suffix == [2, 3, 4])) {
        panic("List suffix changed element order")
      }
    },
    _ => panic("List prefix pattern did not match"),
  }
  let items = try build(remaining: 40000, items: [])
  let actual = try sum(items: items, total: 0)
  if (!(actual == 799980000) || !(firstSum == 10)) {
    panic("List traversal sum changed")
  }
  return Ok(0)
}
