// Proofs for production uno:list wrappers against the specified source List
// semantics. Runtime/backend correspondence remains a separate assurance.

import { type List } from "uno:core"
import "file:./list.laws.uno" as laws
import "file:../lib/std/uno/list.laws.uno" as listLaws
import "file:../lib/std/uno/list.proofs.uno" as listProofs
import "uno:list" as list

proof laws.prependHead(value: Int, rest: List<Int>) {
  by definition
}

proof laws.prependTail(value: Int, rest: List<Int>) {
  by definition
}

proof laws.reverseTwice(items: List<Int>) {
  match items {
    [] => by definition,
    [head, ...tail] => calc {
      list.reverse(of: list.reverse(of: items))
      == list.reverse(of: list.append(item: head, onto: list.reverse(of: tail)))
        by congruence(using: listLaws.reversePrepend(item: head, rest: tail))
      == list.prepend(item: head, onto: list.reverse(of: list.reverse(of: tail)))
        by listLaws.reverseAppend(item: head, rest: list.reverse(of: tail))
      == list.prepend(item: head, onto: tail)
        by congruence(using: laws.reverseTwice(items: tail))
    }
  }
}
