import { type List } from "uno:core"
import "file:./false-snoc.laws.uno" as laws

proof laws.falseHeadAfterAppend(item: Int, rest: List<Int>) {
  by definition
}
