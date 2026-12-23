// Internal List implementation shared by the public API and proof companions.
// Only standard-library modules may import `uno:internal/list_impl`; programs use
// the supported `uno:list` API.

extern "rt:uno/list" {
  function prepend as nativePrepend<T>(item: T, onto: List<T>): List<T>
  function append as nativeAppend<T>(item: T, onto: List<T>): List<T>
  function length as nativeLength<T>(of: List<T>): Int
}

function rawPrepend<T>(item: T, onto: List<T>): List<T> {
  return nativePrepend(item: item, onto: onto)
}

function rawAppend<T>(item: T, onto: List<T>): List<T> {
  return nativeAppend(item: item, onto: onto)
}

function rawReverse<T>(of: List<T>): List<T> {
  return reverseGo(rest: of, acc: [])
}

function rawLength<T>(of: List<T>): Int {
  return nativeLength(of: of)
}

extern "./list_shim.mjs" for web implements {
  prepend as rawPrepend
  append as rawAppend
  reverse as rawReverse
  length as rawLength
}

export function prepend<T>(item: T, onto: List<T>): List<T> {
  return rawPrepend(item: item, onto: onto)
}

export function append<T>(item: T, onto: List<T>): List<T> {
  return rawAppend(item: item, onto: onto)
}

export function reverse<T>(of: List<T>): List<T> {
  return rawReverse(of: of)
}

export function length<T>(of: List<T>): Int {
  return rawLength(of: of)
}

export function reverseGo<T>(rest: List<T>, acc: List<T>): List<T> {
  return match rest {
    [] => acc,
    [x, ...xs] => reverseGo(rest: xs, acc: prepend(item: x, onto: acc)),
  }
}
