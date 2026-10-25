// Managed native I/O reports EPIPE through its ordinary structured error path.
// SIGPIPE is a process disposition, not a descriptor flag: establish it once
// before startup creates the managed thread. Spawn restores SIG_DFL for children.

import { type HostInt } from "posix:host_memory"

extern "<signal.h>" for posix {
  type "sig_t" as SignalHandler

  constant "SIGPIPE" as brokenPipeSignal: HostInt
  constant "SIG_IGN" as ignoreSignal: SignalHandler
  constant "SIG_ERR" as signalError: SignalHandler

  function "signal" as setSignalHandler(
    signal: HostInt,
    handler: SignalHandler,
  ): SignalHandler
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
}

export type ManagedIoPolicy =
  | ManagedIoEstablished
  | ManagedIoFailed(code: HostInt)

export function establishManagedIo(): ManagedIoPolicy {
  let previous = setSignalHandler(
    signal: brokenPipeSignal,
    handler: ignoreSignal,
  )
  let code = hostErrno
  return if (previous == signalError) {
    produce ManagedIoFailed(code: code)
  } else {
    produce ManagedIoEstablished
  }
}
