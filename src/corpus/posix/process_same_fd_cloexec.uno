// Reality proof for the source spawn kernel's source==target file action.
// The parent deliberately marks stdout close-on-exec. Inherited stdout must
// still exist after exec, the private temporary duplicate must not, and the
// parent's descriptor flag must remain unchanged.

import "posix:process" as process
import {
  type =Process,
  Command,
  SpawnRequest,
  StandardIo,
  InheritEnvironment,
  InheritWorkingDirectory,
  InheritInput,
  InheritOutput,
  ChildProcess,
  SpawnSucceeded,
  SpawnSucceededWithCleanupErrors,
  SpawnRejected,
  Spawned,
  BlockUntilExit,
  StillRunning,
  Finished,
  WaitFailed,
  Exited,
  ForceTermination,
  ControlAccepted,
  ControlFailed,
} from "posix:process"
import { type RawDescriptor } from "posix:ffi/descriptor"
import { type HostInt } from "posix:ffi/memory"

extern "<fcntl.h>" for posix {
  constant "F_GETFD" as getDescriptorFlags: HostInt
  constant "F_SETFD" as setDescriptorFlags: HostInt
  constant "FD_CLOEXEC" as closeOnExec: HostInt

  variadic function "fcntl" as getFlags(
    descriptor: RawDescriptor,
    command: HostInt,
  ): HostInt
  variadic function "fcntl" as setFlags(
    descriptor: RawDescriptor,
    command: HostInt,
    flags: HostInt,
  ): HostInt
}

extern "<unistd.h>" for posix {
  constant "STDOUT_FILENO" as stdoutDescriptor: RawDescriptor
}

export function main(): Int {
  let original = getFlags(
    descriptor: stdoutDescriptor,
    command: getDescriptorFlags,
  )
  if (original.value < 0) {
    return 10
  }
  if (setFlags(
    descriptor: stdoutDescriptor,
    command: setDescriptorFlags,
    flags: closeOnExec,
  ).value < 0) {
    return 11
  }
  return match process.searchPath(name: "sh") {
    Err(_) => restore(flags: original, code: 12),
    Ok(shell) => match process.argument(value: "-c") {
      Err(_) => restore(flags: original, code: 13),
      Ok(commandFlag) => match process.argument(
        value: "test -e /dev/fd/0 && test -e /dev/fd/1 && test -e /dev/fd/2 && for fd in 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32; do test ! -e /dev/fd/$fd || exit 23; done",
      ) {
        Err(_) => restore(flags: original, code: 14),
        Ok(script) => {
          let =spawned = process.spawn(request: SpawnRequest(
            command: Command(program: shell, arguments: [commandFlag, script]),
            environment: InheritEnvironment,
            workingDirectory: InheritWorkingDirectory,
            standardIo: StandardIo(
              stdin: InheritInput,
              stdout: InheritOutput,
              stderr: InheritOutput,
            ),
            family: ChildProcess,
          ))
          produce match spawned {
            SpawnRejected(_) => restore(flags: original, code: 15),
            SpawnSucceededWithCleanupErrors(=value, _) => {
              let Spawned(process: =child, id: _) = value
              produce restoreAfterChild(child: child, flags: original, code: 16)
            },
            SpawnSucceeded(=value) => {
              let Spawned(process: =child, id: _) = value
              produce restoreAfterChild(child: child, flags: original, code: 0)
            },
          }
        },
      },
    },
  }
}

function restoreAfterChild(
  child: =Process,
  flags: HostInt,
  code: Int,
): Int {
  return match process.wait(process: child, mode: BlockUntilExit) {
    StillRunning(=next) => process.abortAfterCleanupFailure(
      process: next,
      errors: [],
      operation: "process_same_fd_cloexec.wait returned StillRunning for BlockUntilExit",
    ),
    Finished(Exited(0)) => {
      let retained = getFlags(
        descriptor: stdoutDescriptor,
        command: getDescriptorFlags,
      ).value == closeOnExec.value
      produce restore(flags: flags, code: if (retained) { produce code } else { produce 17 })
    },
    Finished(_) => restore(flags: flags, code: 18),
    WaitFailed(=next, error) => match process.signal(
      process: next,
      signal: ForceTermination,
    ) {
      ControlAccepted(=remaining) => reapAfterFailure(
        child: remaining,
        flags: flags,
        code: 19,
      ),
      ControlFailed(=remaining, signalError) => process.abortAfterCleanupFailure(
        process: remaining,
        errors: [error, signalError],
        operation: "process_same_fd_cloexec.signal after wait failure",
      ),
    },
  }
}

function reapAfterFailure(
  child: =Process,
  flags: HostInt,
  code: Int,
): Int {
  return match process.wait(process: child, mode: BlockUntilExit) {
    StillRunning(=next) => process.abortAfterCleanupFailure(
      process: next,
      errors: [],
      operation: "process_same_fd_cloexec.reap returned StillRunning for BlockUntilExit",
    ),
    WaitFailed(=next, error) => process.abortAfterCleanupFailure(
      process: next,
      errors: [error],
      operation: "process_same_fd_cloexec.reap failed",
    ),
    Finished(_) => restore(flags: flags, code: code),
  }
}

function restore(flags: HostInt, code: Int): Int {
  let restored = setFlags(
    descriptor: stdoutDescriptor,
    command: setDescriptorFlags,
    flags: flags,
  ).value
  return if (restored == 0) { produce code } else { produce 21 }
}
