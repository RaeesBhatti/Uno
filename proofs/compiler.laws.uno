// Laws about Uno's own compiler helpers. These are claims about the imported
// production definitions; proof evidence lives in compiler.proofs.uno.

import { type Pred } from "file:../src/util.uno"
import "file:../src/util.uno" as util
import { type Span, type Diagnostic, Span, Diagnostic } from "file:../src/diag.uno"
import "file:../src/diag.uno" as diag

export law predIdentity(value: Pred):
  util.predIsYes(p: value) == value

export law spanPreservesBounds(start: Int, end: Int):
  diag.span(start: start, end: end) == Span(start: start, end: end)

export law errorHasNoHint(code: String, span: Span, message: String):
  diag.error(code: code, span: span, message: message)
  == Diagnostic(code: code, span: span, message: message, hint: None)

export law errorHintPreservesHint(
  code: String,
  span: Span,
  message: String,
  hint: String,
):
  diag.errorHint(code: code, span: span, message: message, hint: hint)
  == Diagnostic(code: code, span: span, message: message, hint: Some(hint))
