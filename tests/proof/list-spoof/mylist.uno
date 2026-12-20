extern "rt:uno/list" {
  function prepend as cons<T>(item: T, onto: List<T>): List<T>
}

export function p(x: Int, xs: List<Int>): List<Int> {
  return cons(item: x, onto: xs)
}
