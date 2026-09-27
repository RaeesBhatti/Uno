import { type Pred } from "file:../src/util.uno"
import { type Span } from "file:../src/diag.uno"
import "file:./compiler.laws.uno" as laws

proof laws.predIdentity(value: Pred) {
  by definition
}

proof laws.spanPreservesBounds(start: Int, end: Int) {
  by definition
}

proof laws.errorHasNoHint(code: String, span: Span, message: String) {
  by definition
}

proof laws.errorHintPreservesHint(code: String, span: Span, message: String, hint: String) {
  by definition
}
