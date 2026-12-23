// posix:terminal — pseudo-terminal process capabilities.
//
// A terminal adds only the host operations absent from posix:process and
// posix:io/fd: allocating a controlling PTY and changing its window size.
// Process signaling/reaping and byte-stream I/O retain their existing types.

import {
  type Command,
  type Environment,
  type WorkingDirectory,
  type =Process,
  type ProcessId,
  TerminalKernelSpawned,
  TerminalKernelSpawnRejected,
  TerminalKernelSpawnCleanupFailed,
} from "posix:process"
import "posix:process" as process
import {
  type =ReadStream,
  type =WriteStream,
  StreamClosed,
  StreamCloseFailed,
} from "posix:io/fd"
import "posix:io/fd" as stream
import { type RawDescriptor } from "posix:ffi/descriptor"
import {
  type SystemError,
  SystemError,
  InvalidInput,
} from "posix:system"
import "uno:int" as int
import "uno:list" as list
import "posix:system" as system
import { type HostInt } from "posix:ffi/memory"

type HostErrno = HostErrno(code: Int)

extern "<sys/ioctl.h>" for posix {
  type "unsigned short" as HostUnsignedShort(value: Int)
  type "unsigned long" as HostIoctlRequest(value: Int)

  storage "struct winsize" as =WindowSizeStorage {
    zeroed as makeWindowSize(): =WindowSizeStorage
    set "ws_col" as setWindowColumns(
      of: *WindowSizeStorage,
      to: HostUnsignedShort,
    ): void
    set "ws_row" as setWindowRows(
      of: *WindowSizeStorage,
      to: HostUnsignedShort,
    ): void
    end as releaseWindowSize(of: =WindowSizeStorage): void
  }

  constant "(unsigned long)TIOCSWINSZ" as setWindowSizeRequest: HostIoctlRequest

  variadic function "ioctl" as hostResize(
    descriptor: RawDescriptor,
    request: HostIoctlRequest,
    size: *WindowSizeStorage,
  ): HostInt
}

extern "<unistd.h>" for posix {
  function "close" as hostCloseStatus(
    descriptor: RawDescriptor,
  ): HostInt
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
}

/// Resize authority is separate from both byte directions, so closing or
/// registering a stream cannot accidentally discard terminal control.
export type =TerminalControl = TerminalControl(private descriptor: RawDescriptor)

export type TerminalDimensions = TerminalDimensions(
  private columns: Int,
  private rows: Int,
)

export type TerminalSize = TerminalSize(columns: Int, rows: Int)

export type TerminalRequest = TerminalRequest(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  dimensions: TerminalDimensions,
)

/// One terminal process has a single merged output stream, matching POSIX PTY
/// semantics: stdout and stderr both refer to the controlling terminal.
export type =TerminalProcess = TerminalProcess(
  process: =Process,
  id: ProcessId,
  input: =WriteStream,
  output: =ReadStream,
  control: =TerminalControl,
)

export type =ResizeStep =
  | TerminalResized(control: =TerminalControl)
  | TerminalResizeFailed(control: =TerminalControl, error: SystemError)

export type TerminalControlClosed = | TerminalControlClosed

export type =TerminalSpawnStep =
  | TerminalSpawned(process: =TerminalProcess)
  | TerminalSpawnedWithCleanupErrors(
    process: =TerminalProcess,
    errors: List<SystemError>,
  )
  | TerminalSpawnRejected(error: SystemError)
  | TerminalSpawnCleanupFailed(
    process: =Process,
    errors: List<SystemError>,
  )

/// Validate a terminal viewport before it can enter a spawn or resize request.
export function dimensions(
  columns: Int,
  rows: Int,
): Result<TerminalDimensions, SystemError> {
  return if (columns < 1 || columns > 1000 || rows < 1 || rows > 1000) {
    produce Err(SystemError(
      kind: InvalidInput,
      operation: "terminal.dimensions",
      subject: None,
      code: None,
      message: "columns and rows must each be between 1 and 1000",
    ))
  } else {
    produce Ok(TerminalDimensions(columns: columns, rows: rows))
  }
}

/// Copyable observation of validated dimensions for session listings and
/// protocol serialization. Resize authority remains in `TerminalControl`.
export function size(dimensions: TerminalDimensions): TerminalSize {
  let TerminalDimensions(columns, rows) = dimensions
  return TerminalSize(columns: columns, rows: rows)
}

/// Spawn `command` as a session leader with a real controlling pseudo-terminal.
export function spawn(request: TerminalRequest): =TerminalSpawnStep {
  let TerminalRequest(command, environment, workingDirectory, dimensions) = request
  let TerminalDimensions(columns, rows) = dimensions
  return match process.spawnTerminalKernel(
    command: command,
    environment: environment,
    workingDirectory: workingDirectory,
    columns: columns,
    rows: rows,
  ) {
    TerminalKernelSpawnRejected(error) => TerminalSpawnRejected(error: error),
    TerminalKernelSpawnCleanupFailed(=child, errors) => TerminalSpawnCleanupFailed(
      process: child,
      errors: errors,
    ),
    TerminalKernelSpawned(
      process: =child,
      id: id,
      output: output,
      input: input,
      control: control,
      cleanupErrors: cleanupErrors,
    ) => match stream.adoptReadDescriptor(descriptor: output) {
      Err(error) => {
        let inputErrors = closeRawDescriptor(
          descriptor: input,
          operation: "terminal.spawn.input.cleanup",
          onto: list.prepend(item: error, onto: cleanupErrors),
        )
        let allErrors = closeRawDescriptor(
          descriptor: control,
          operation: "terminal.spawn.control.cleanup",
          onto: inputErrors,
        )
        produce TerminalSpawnCleanupFailed(
          process: child,
          errors: allErrors,
        )
      },
      Ok(=outputStream) => match stream.adoptWriteDescriptor(descriptor: input) {
        Err(error) => {
          let outputErrors = match stream.close(stream: outputStream) {
            StreamClosed => list.prepend(item: error, onto: cleanupErrors),
            StreamCloseFailed(closeError) => list.prepend(
              item: closeError,
              onto: list.prepend(item: error, onto: cleanupErrors),
            ),
          }
          let allErrors = closeRawDescriptor(
            descriptor: control,
            operation: "terminal.spawn.control.cleanup",
            onto: outputErrors,
          )
          produce TerminalSpawnCleanupFailed(
            process: child,
            errors: allErrors,
          )
        },
        Ok(=inputStream) => {
          let =terminalProcess = TerminalProcess(
            process: child,
            id: id,
            input: inputStream,
            output: outputStream,
            control: TerminalControl(descriptor: control),
          )
          produce match cleanupErrors {
            [] => TerminalSpawned(process: terminalProcess),
            _ => TerminalSpawnedWithCleanupErrors(
              process: terminalProcess,
              errors: cleanupErrors,
            ),
          }
        },
      },
    },
  }
}

function closeRawDescriptor(
  descriptor: RawDescriptor,
  operation: String,
  onto: List<SystemError>,
): List<SystemError> {
  let status = hostCloseStatus(descriptor: descriptor).value
  let code = hostErrno.value
  return if (status == 0) {
    produce onto
  } else {
    produce list.prepend(
      item: hostError(operation: operation, code: code),
      onto: onto,
    )
  }
}

/// Resize a live PTY, always returning the same linear control capability.
export function resize(
  control: =TerminalControl,
  dimensions: TerminalDimensions,
): =ResizeStep {
  let TerminalDimensions(columns, rows) = dimensions
  let TerminalControl(descriptor) = control
  let =size = makeWindowSize()
  setWindowColumns(
    of: *size,
    to: HostUnsignedShort(value: columns),
  )
  setWindowRows(
    of: *size,
    to: HostUnsignedShort(value: rows),
  )
  let status = hostResize(
    descriptor: descriptor,
    request: setWindowSizeRequest,
    size: *size,
  ).value
  let code = hostErrno.value
  releaseWindowSize(of: size)
  return if (status == 0) {
    produce TerminalResized(control: TerminalControl(descriptor: descriptor))
  } else {
    produce TerminalResizeFailed(
      control: TerminalControl(descriptor: descriptor),
      error: hostError(operation: "terminal.resize", code: code),
    )
  }
}

/// Consume terminal resize authority. Input/output streams and the process
/// remain independently owned and must be closed/reaped by their owners.
export function closeControl(
  control: =TerminalControl,
): Result<TerminalControlClosed, SystemError> {
  let TerminalControl(descriptor) = control
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Ok(TerminalControlClosed),
    Err(HostErrno(code)) => Err(hostError(operation: "terminal.closeControl", code: code)),
  }
}

function hostClose(descriptor: RawDescriptor): Result<Int, HostErrno> {
  let status = hostCloseStatus(descriptor: descriptor).value
  let code = hostErrno.value
  return if (status == 0) {
    produce Ok(status)
  } else {
    produce Err(HostErrno(code: code))
  }
}

function hostError(operation: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: operation + " failed with errno " + int.toString(of: code),
  )
}
