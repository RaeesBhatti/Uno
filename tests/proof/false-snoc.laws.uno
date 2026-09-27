import { type List } from "uno:core"
import "uno:list" as list

// Appending is snoc, not cons. For rest=[1], item=2, the head is 1.
export law falseHeadAfterAppend(item: Int, rest: List<Int>):
  list.head(of: list.append(item: item, onto: rest)) == Some(item)
