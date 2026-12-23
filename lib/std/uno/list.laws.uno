// Source-level laws for the production List implementation. The worker stays
// outside the public `uno:list` API; these are erased proof declarations.

import { type List } from "uno:core"
import "uno:list" as list
import "uno:internal/list_impl" as impl

export law reverseGoSnoc(rest: List<Int>, item: Int, acc: List<Int>):
  impl.reverseGo(rest: rest, acc: list.append(item: item, onto: acc))
  == list.append(item: item, onto: impl.reverseGo(rest: rest, acc: acc))

export law reverseGoAppend(item: Int, rest: List<Int>, acc: List<Int>):
  impl.reverseGo(rest: list.append(item: item, onto: rest), acc: acc)
  == list.prepend(item: item, onto: impl.reverseGo(rest: rest, acc: acc))

export law reversePrepend(item: Int, rest: List<Int>):
  list.reverse(of: list.prepend(item: item, onto: rest))
  == list.append(item: item, onto: list.reverse(of: rest))

export law reverseAppend(item: Int, rest: List<Int>):
  list.reverse(of: list.append(item: item, onto: rest))
  == list.prepend(item: item, onto: list.reverse(of: rest))
