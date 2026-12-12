import "uno:list" as list

function useFinder(finder: (in: List<(x: Int) => Int>, item: (x: Int) => Int) => Option<(x: Int) => Int>): Int {
  return match finder(in: [], item: (x: Int) => x) | Some(_) => 1 | None => 0
}

export function main(): Int {
  return useFinder(finder: list.find)
}
