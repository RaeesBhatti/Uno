// E0419: a cleanup failure must not omit its still-owned Process authority.
type =Process = Process

type =CleanupFailure = CleanupFailure(process: =Process)

function omitCleanupAuthority(failure: =CleanupFailure): Int {
  let CleanupFailure(process: =child) = failure
  return 0
}
