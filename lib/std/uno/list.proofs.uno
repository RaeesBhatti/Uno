// Checked evidence for the production List laws in list.laws.uno.

import { type List } from "uno:core"
import "file:./list.laws.uno" as laws
import "uno:list" as list
import "uno:internal/list_impl" as impl

proof laws.reverseGoSnoc(rest: List<Int>, item: Int, acc: List<Int>) {
  match rest {
    [] => by definition,
    [head, ...tail] => calc {
      impl.reverseGo(rest: rest, acc: list.append(item: item, onto: acc))
      == impl.reverseGo(
        rest: tail,
        acc: list.prepend(item: head, onto: list.append(item: item, onto: acc)),
      ) by definition
      == impl.reverseGo(
        rest: tail,
        acc: list.append(item: item, onto: list.prepend(item: head, onto: acc)),
      ) by definition
      == list.append(
        item: item,
        onto: impl.reverseGo(rest: tail, acc: list.prepend(item: head, onto: acc)),
      ) by laws.reverseGoSnoc(
        rest: tail,
        item: item,
        acc: list.prepend(item: head, onto: acc),
      )
      == list.append(item: item, onto: impl.reverseGo(rest: rest, acc: acc))
        by definition
    }
  }
}

proof laws.reverseGoAppend(item: Int, rest: List<Int>, acc: List<Int>) {
  match rest {
    [] => by definition,
    [head, ...tail] => calc {
      impl.reverseGo(rest: list.append(item: item, onto: rest), acc: acc)
      == impl.reverseGo(
        rest: list.append(item: item, onto: tail),
        acc: list.prepend(item: head, onto: acc),
      ) by definition
      == list.prepend(
        item: item,
        onto: impl.reverseGo(rest: tail, acc: list.prepend(item: head, onto: acc)),
      ) by laws.reverseGoAppend(
        item: item,
        rest: tail,
        acc: list.prepend(item: head, onto: acc),
      )
      == list.prepend(item: item, onto: impl.reverseGo(rest: rest, acc: acc))
        by definition
    }
  }
}

proof laws.reversePrepend(item: Int, rest: List<Int>) {
  by laws.reverseGoSnoc(rest: rest, item: item, acc: [])
}

proof laws.reverseAppend(item: Int, rest: List<Int>) {
  by laws.reverseGoAppend(item: item, rest: rest, acc: [])
}
