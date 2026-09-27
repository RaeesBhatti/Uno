// Laws for the production uno:list wrappers and Uno's specified source List
// constructor semantics. These do not establish native/web runtime fidelity.

import { type List } from "uno:core"
import "file:../lib/std/uno/list.laws.uno" as listLaws
import "uno:list" as list

export law prependHead(value: Int, rest: List<Int>):
  list.head(of: list.prepend(item: value, onto: rest)) == Some(value)

export law prependTail(value: Int, rest: List<Int>):
  list.tail(of: list.prepend(item: value, onto: rest)) == Some(rest)

export law reverseTwice(items: List<Int>):
  list.reverse(of: list.reverse(of: items)) == items
