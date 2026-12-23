// uno:list — list operations.

import { type Filter, Keep, Drop, type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:internal/list_impl" as impl

export function prepend<T>(item: T, onto: List<T>): List<T> {
  return impl.prepend(item: item, onto: onto)
}

/// Unary view — `of` reads as "head of list" / "length of list".
export function head<T>(of: List<T>): Option<T> {
  return match of {
    [] => None,
    [x, ..._] => Some(x),
  }
}

export function length<T>(of: List<T>): Result<Int, ArithError> {
  return Ok(impl.length(of: of))
}

export function append<T>(item: T, onto: List<T>): List<T> {
  return impl.append(item: item, onto: onto)
}

export function reverse<T>(of: List<T>): List<T> {
  return impl.reverse(of: of)
}

/// Traversal — `over` matches `fold(over: …)`.
export function map<T, U>(over: List<T>, transform: (item: T) => U): List<U> {
  return reverse(of: mapGo(rest: over, transform: transform, acc: []))
}

function mapGo<T, U>(rest: List<T>, transform: (item: T) => U, acc: List<U>): List<U> {
  return match rest {
    [] => acc,
    [x, ...xs] => mapGo(
      rest: xs,
      transform: transform,
      acc: prepend(item: transform(item: x), onto: acc),
    ),
  }
}

/// Keep elements for which `where` returns `Keep` (does not transform).
export function filter<T>(over: List<T>, where: (item: T) => Filter): List<T> {
  return reverse(of: filterGo(rest: over, where: where, acc: []))
}

function filterGo<T>(rest: List<T>, where: (item: T) => Filter, acc: List<T>): List<T> {
  return match rest {
    [] => acc,
    [x, ...xs] => {
      let next = match where(item: x) {
        Drop => acc,
        Keep => prepend(item: x, onto: acc),
      }
      produce filterGo(rest: xs, where: where, acc: next)
    },
  }
}

export function fold<T, A>(over: List<T>, from: A, with: (accumulated: A, item: T) => A): A {
  return match over {
    [] => from,
    [x, ...xs] => fold(over: xs, from: with(accumulated: from, item: x), with),
  }
}

/// First element equal to `item` under `==`, if any.
/// Presence checks use Option `toBool`: `if (find(...)) { … }` (R-TOBOOL).
export function find<T>(in: List<T>, item: T): Option<T> {
  return match in {
    [] => None,
    [x, ...xs] => x == item ? Some(x) : find(in: xs, item),
  }
}

/// Rest after the first element, if any.
export function tail<T>(of: List<T>): Option<List<T>> {
  return match of {
    [] => None,
    [_, ...xs] => Some(xs),
  }
}

/// Last element, if any.
export function last<T>(of: List<T>): Option<T> {
  return head(of: reverse(of))
}

/// All elements except the last (empty stays empty).
export function dropLast<T>(of: List<T>): List<T> {
  return match reverse(of: of) {
    [] => [],
    [_, ...rest] => reverse(of: rest),
  }
}

/// Stable merge sort. `by` returns `Ordering` (e.g. `string.compare`).
export function sort<T>(over: List<T>, by: (left: T, right: T) => Ordering): List<T> {
  return match over {
    [] => [],
    [x] => [x],
    _ => {
      // Contiguous halves keep equal elements in input order: `merge` takes
      // from the left (earlier) half on `Equal`.
      let parts = splitAt(rest: over, count: halfLength(of: over), left: [])
      let leftSorted = sort(over: parts.left, by)
      let rightSorted = sort(over: parts.right, by)

      produce merge(left: leftSorted, right: rightSorted, by)
    },
  }
}

type Split<T> = Split(left: List<T>, right: List<T>)

function halfLength<T>(of: List<T>): Int {
  return match length(of: of) {
    Ok(count) => match count / 2 {
      Ok(half) => half,
      Err(_) => panic("list.sort half length"),
    },
    Err(_) => panic("list.sort length overflow"),
  }
}

function splitAt<T>(rest: List<T>, count: Int, left: List<T>): Split<T> {
  return if (count == 0) {
    produce Split(left: reverse(of: left), right: rest)
  } else {
    produce match rest {
      [] => Split(left: reverse(of: left), right: []),
      [x, ...xs] => splitAt(rest: xs, count: match count - 1 {
        Ok(next) => next,
        Err(_) => panic("list.sort split count underflow"),
      }, left: prepend(item: x, onto: left)),
    }
  }
}

function merge<T>(left: List<T>, right: List<T>, by: (left: T, right: T) => Ordering): List<T> {
  return reverse(of: mergeGo(left: left, right: right, by: by, acc: []))
}

function mergeGo<T>(
  left: List<T>,
  right: List<T>,
  by: (left: T, right: T) => Ordering,
  acc: List<T>,
): List<T> {
  return match left {
    [] => impl.reverseGo(rest: right, acc: acc),
    [x, ...xs] => match right {
      [] => impl.reverseGo(rest: left, acc: acc),
      [y, ...ys] => match by(left: x, right: y) {
        Greater => mergeGo(
          left: left,
          right: ys,
          by: by,
          acc: prepend(item: y, onto: acc),
        ),
        Less => mergeGo(
          left: xs,
          right: right,
          by: by,
          acc: prepend(item: x, onto: acc),
        ),
        Equal => mergeGo(
          left: xs,
          right: right,
          by: by,
          acc: prepend(item: x, onto: acc),
        ),
      },
    },
  }
}
