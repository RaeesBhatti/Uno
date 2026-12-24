// Failures while releasing resources after an earlier failure.

import { type CloseStep, StreamClosed, StreamCloseFailed } from "posix:io/fd"
import { type SystemError, SystemError } from "posix:system"

/// Keep the first failure as the reported cause and append what releasing its
/// resources added, so neither is lost.
export function withCleanupFailure(error: SystemError, cleanup: String): SystemError {
  return SystemError(
    kind: error.kind,
    operation: error.operation,
    subject: error.subject,
    code: error.code,
    message: error.message + "; " + cleanup,
  )
}

export function withCloseStep(error: SystemError, step: CloseStep): SystemError {
  return match step {
    StreamClosed => error,
    StreamCloseFailed(closing) => withCleanupFailure(error: error, cleanup: closing.message),
  }
}
