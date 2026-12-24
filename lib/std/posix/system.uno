// posix:system — shared host error vocabulary for POSIX modules.

/// Stable, portable classification. `code` on `SystemError` retains the host
/// errno when one exists without making callers depend on it.
export type ErrorKind =
  | NotFound
  | PermissionDenied
  | AlreadyExists
  | InvalidInput
  | InvalidData
  | TimedOut
  | BrokenPipe
  | ResourceLimit
  | Unsupported
  | Interrupted
  | Other

/// A complete error at the POSIX boundary. `operation` is a stable API name;
/// `subject` is a path, executable, variable, or other relevant input.
export type SystemError = SystemError(
  kind: ErrorKind,
  operation: String,
  subject: Option<String>,
  code: Option<Int>,
  message: String,
)

// Host numbers remain private implementation details. Importing them here
// keeps the portable ErrorKind policy in Uno while Clang verifies every
// constant against the selected POSIX target's <errno.h>.
extern "<errno.h>" for posix {
  constant "ENOENT" as errnoNoEntry: Int
  constant "ENOTDIR" as errnoNotDirectory: Int
  constant "EACCES" as errnoAccessDenied: Int
  constant "EPERM" as errnoOperationDenied: Int
  constant "EEXIST" as errnoAlreadyExists: Int
  constant "EINVAL" as errnoInvalidArgument: Int
  constant "ENAMETOOLONG" as errnoNameTooLong: Int
  constant "EILSEQ" as errnoInvalidSequence: Int
  constant "ETIMEDOUT" as errnoTimedOut: Int
  constant "EPIPE" as errnoBrokenPipe: Int
  constant "EMFILE" as errnoProcessFileLimit: Int
  constant "ENFILE" as errnoSystemFileLimit: Int
  constant "ENOMEM" as errnoOutOfMemory: Int
  constant "ENOSPC" as errnoNoSpace: Int
  constant "EFBIG" as errnoFileTooLarge: Int
  constant "ENOTSUP" as errnoUnsupported: Int
  constant "EINTR" as errnoInterrupted: Int
}

/// Convert an errno captured by a direct POSIX `extern` call into the shared
/// portable error vocabulary. The caller supplies operation-specific context;
/// this module remains the single source of truth for errno classification.
export function fromHostErrno(
  operation: String,
  subject: Option<String>,
  code: Int,
  message: String,
): SystemError {
  return SystemError(
    kind: errnoKind(code: code),
    operation: operation,
    subject: subject,
    code: Some(code),
    message: message,
  )
}

function errnoKind(code: Int): ErrorKind {
  return if (code == errnoNoEntry || code == errnoNotDirectory) {
    produce NotFound
  } else if (code == errnoAccessDenied || code == errnoOperationDenied) {
    produce PermissionDenied
  } else if (code == errnoAlreadyExists) {
    produce AlreadyExists
  } else if (code == errnoInvalidArgument || code == errnoNameTooLong) {
    produce InvalidInput
  } else if (code == errnoInvalidSequence) {
    produce InvalidData
  } else if (code == errnoTimedOut) {
    produce TimedOut
  } else if (code == errnoBrokenPipe) {
    produce BrokenPipe
  } else if (
    code == errnoProcessFileLimit
      || code == errnoSystemFileLimit
      || code == errnoOutOfMemory
      || code == errnoNoSpace
      || code == errnoFileTooLarge
  ) {
    produce ResourceLimit
  } else if (code == errnoUnsupported) {
    produce Unsupported
  } else if (code == errnoInterrupted) {
    produce Interrupted
  } else {
    produce Other
  }
}
