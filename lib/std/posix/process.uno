// posix:process — process control and command spawning (POSIX target).

import { type IoError, IoError } from "posix:io"
import "posix:io" as io
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:list"
import "uno:int" as int
import { type U32 } from "uno:u32"
import "uno:u32" as u32
import { type Path } from "posix:path"
import "posix:path" as path
import "uno:string"
import "posix:clock" as clock
import "posix:system" as system
import {
  type =ReadStream,
  type =WriteStream,
  type =ChildReadStream,
  type =ChildWriteStream,
  type =ChildInputPipe,
  type =ChildOutputPipe,
  ReadChildActionAdded,
  ReadChildActionFailed,
  WriteChildActionAdded,
  WriteChildActionFailed,
  StreamClosed,
  StreamCloseFailed,
} from "posix:stream"
import "posix:stream" as streamModule
import "posix:spawn_kernel" as spawnKernel
import {
  type =KernelChild,
  type =KernelSpawnStep,
  type =SpawnFileActions,
  type =SpawnAttributes,
  type SpawnProgram,
  type SpawnEnvironment,
  type SpawnEnvironmentEntry,
  type SpawnPreparationError,
  type KernelError,
  type =KernelTerminalEndpoint,
  InheritHostEnvironment,
  ChildStandardInput,
  ChildStandardOutput,
  ChildStandardError,
  ActionsChanged,
  ActionsChangeFailed,
  AttributesChanged,
  AttributesChangeFailed,
  KernelSpawned,
  KernelSpawnedWithCleanupErrors,
  KernelSpawnFailed,
  KernelSpawnPreparationFailed,
  SpawnInputInvalid,
  SpawnArgumentSpaceUnavailable,
  SpawnArgumentLimitExceeded,
  SpawnHostPreparationFailed,
  KernelChildObservation,
  KernelBlockUntilExit,
  KernelCheckWithoutBlocking,
  KernelStillRunning,
  KernelFinished,
  KernelWaitFailed,
  KernelExited,
  KernelSignaled,
  KernelInterrupt,
  KernelRequestTermination,
  KernelForceTermination,
  KernelControlAccepted,
  KernelControlFailed,
  KernelTerminalOpened,
  KernelTerminalOpenFailed,
  TerminalActionsConfigured,
  TerminalActionsFailed,
  KernelTerminalDescriptors,
  KernelTerminalDescriptorsFailed,
} from "posix:spawn_kernel"
import { type RawDescriptor } from "posix:descriptor"
import { type ProcessIdentity } from "posix:process_identity"
import { type HostInt } from "posix:host_memory"
import { type SystemError, SystemError, InvalidInput, ResourceLimit, Other } from "posix:system"
import "posix:net" as net
import {
  type =Reactor,
  type ReadChannel,
  type WriteChannel,
  ReadChannelAdopted,
  ReadChannelAdoptFailed,
  WriteChannelAdopted,
  WriteChannelAdoptFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  Ready,
  WaitTimedOut,
  ReactorWaitFailed,
  ChannelReadData,
  ChannelReadEnd,
  ChannelReadWouldBlock,
  ChannelReadFailed,
  ChannelWriteProgress,
  ChannelWriteWouldBlock,
  ChannelWriteFailed,
} from "posix:net"

type HostWaitStatus = HostWaitStatus(state: Int, value: Int)
type HostWaitError = HostWaitError(code: Int)
let hostProcessRunning: Int = 0
let hostProcessExited: Int = 1
let hostProcessSignaled: Int = 2
// Darwin's waitpid status word exposes the terminating signal in the low
// seven bits and the normal exit code in the next byte. These values remain
// here, rather than in C policy code, until extern can bind function-like host
// macros such as WIFEXITED/WEXITSTATUS directly.
let waitSignalMask: Int = 127
let waitStoppedSignal: Int = 127
let waitExitCodeMask: Int = 255
let waitExitCodeShift: Int = 8
// Process exit is an owned waitpid observation, not a hidden background
// thread. Bound each otherwise-idle reactor wait so the loop rechecks the
// child even when another process inherited its standard-I/O descriptors.
let runProcessPollMilliseconds: Int = 25
// SIGKILL is followed by a finite owned reap window. A child which still
// cannot be reaped is returned to the caller as live linear authority.
let processCleanupWaitMilliseconds: Int = 1000
let processCleanupPollMilliseconds: Int = 5

// Process authority remains in the linear `Process` wrapper. The host identity
// is exact and opaque, so it cannot be forged from a Uno Int.
extern "<signal.h>" for posix {
  constant "SIGINT" as hostInterrupt: HostInt
  constant "SIGTERM" as hostRequestTermination: HostInt
  constant "SIGKILL" as hostForceTermination: HostInt
  function "kill" as hostSignalChild(
    identity: ProcessIdentity,
    signalNumber: HostInt,
  ): HostInt
  function "killpg" as hostSignalGroup(
    identity: ProcessIdentity,
    signalNumber: HostInt,
  ): HostInt
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "ESRCH" as hostNoSuchProcess: HostInt
}

extern "<sys/wait.h>" for posix {
  type "pid_t" as HostProcessIdValue(value: Int)

  storage "pid_t" as =ProcessIdObservationStorage {
    zeroed as makeProcessIdObservation(): =ProcessIdObservationStorage
    set value as setObservedProcessIdentity(
      of: *ProcessIdObservationStorage,
      to: ProcessIdentity,
    ): void
    get value as observedProcessIdentityValue(
      of: *ProcessIdObservationStorage,
    ): HostProcessIdValue
    end as releaseProcessIdObservation(
      of: =ProcessIdObservationStorage,
    ): void
  }

  storage "int" as =WaitStatusStorage {
    zeroed as makeWaitStatus(): =WaitStatusStorage
    get value as waitStatusValue(of: *WaitStatusStorage): HostInt
    end as releaseWaitStatus(of: =WaitStatusStorage): void
  }

  constant "-1" as invalidWaitIdentity: ProcessIdentity
  constant "0" as noWaitIdentity: ProcessIdentity
  constant "WNOHANG" as noHangWait: HostInt

  function "waitpid" as rawWaitPid(
    identity: ProcessIdentity,
    status: *WaitStatusStorage,
    options: HostInt,
  ): ProcessIdentity
}

/// Validated executable lookup. Search-path names cannot contain separators;
/// exact executables use the opaque validated Path type.
export type Program =
  | SearchPath(private name: String)
  | Executable(path: Path)

/// A host-valid argv element. Empty arguments are valid; embedded NUL is not.
export type Argument = Argument(private value: String)

export type Command = Command(
  program: Program,
  arguments: List<Argument>,
)

export type EnvironmentVariable = EnvironmentVariable(
  private name: String,
  private value: String,
)

export type Environment =
  | InheritEnvironment
  /// Start from the parent environment and replace or add each named value.
  /// This preserves host facilities such as PATH while allowing a caller to
  /// pass explicit child-only capabilities without mutating its own process.
  | InheritEnvironmentWith(overrides: List<EnvironmentVariable>)
  | ExactEnvironment(variables: List<EnvironmentVariable>)

export type WorkingDirectory =
  | InheritWorkingDirectory
  | AtDirectory(path: Path)

/// A managed group gives timeout and cancellation operations tree semantics.
export type ProcessFamily =
  | ChildProcess
  | NewProcessGroup

/// Child-side stream capabilities are transferred into `spawn` and consumed
/// whether spawning succeeds or fails.
export type =InputSource =
  | InheritInput
  | ClosedInput
  | ReadFrom(stream: =ChildReadStream)

export type =OutputSink =
  | InheritOutput
  | DiscardOutput
  | WriteTo(stream: =ChildWriteStream)

export type =StandardIo = StandardIo(
  stdin: =InputSource,
  stdout: =OutputSink,
  stderr: =OutputSink,
)

export type =SpawnRequest = SpawnRequest(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  standardIo: =StandardIo,
  family: ProcessFamily,
)

/// Runtime authority over one child or one isolated child process group.
/// The private pid is never accepted as authority by another API.
export type =Process =
  | ManagedChild(private pid: ProcessIdentity)
  | ManagedGroup(private pid: ProcessIdentity)
  | KernelManaged(
    private child: =KernelChild,
    private family: ProcessFamily,
  )

/// Copyable observation only; signaling requires the linear Process value.
export type ProcessId = ProcessId(private value: Int)

export type =Spawned = Spawned(process: =Process, id: ProcessId)

/// Spawning can succeed even when parent-side cleanup subsequently fails.
/// The live child authority must remain representable in that case.
export type =SpawnStep =
  | SpawnSucceeded(spawned: =Spawned)
  | SpawnSucceededWithCleanupErrors(
    spawned: =Spawned,
    errors: List<SystemError>,
  )
  | SpawnRejected(error: SystemError)

/// Internal POSIX bridge used by `posix:terminal`. Raw descriptors are fresh,
/// independently owned results from the kernel and must be adopted exactly
/// once into typed stream/control capabilities.
export type =TerminalKernelSpawnStep =
  | TerminalKernelSpawned(
    process: =Process,
    id: ProcessId,
    output: RawDescriptor,
    input: RawDescriptor,
    control: RawDescriptor,
    cleanupErrors: List<SystemError>,
  )
  | TerminalKernelSpawnRejected(error: SystemError)
  | TerminalKernelSpawnCleanupFailed(
    process: =Process,
    errors: List<SystemError>,
  )

export type WaitMode =
  | BlockUntilExit
  | CheckWithoutBlocking

export type =WaitStep =
  | StillRunning(process: =Process)
  | Finished(status: ExitStatus)
  | WaitFailed(process: =Process, error: SystemError)

export type PortableSignal =
  | Interrupt
  | RequestTermination
  | ForceTermination

export type =ControlStep =
  | ControlAccepted(process: =Process)
  | ControlFailed(process: =Process, error: SystemError)

/// The common convenience shape for a bidirectional protocol child.
export type =InteractiveProcess = InteractiveProcess(
  process: =Process,
  id: ProcessId,
  stdin: =WriteStream,
  stdout: =ReadStream,
  stderr: =ReadStream,
)

/// A child whose three pipes are registered with the shared reactor. The
/// process remains linear signaling/reaping authority; channel keys are
/// generation-checked observations owned by the reactor.
export type =ReactiveProcess = ReactiveProcess(
  process: =Process,
  id: ProcessId,
  stdin: WriteChannel,
  stdout: ReadChannel,
  stderr: ReadChannel,
)

export type =ReactiveSpawnStep =
  | ReactiveSpawned(reactor: =Reactor, process: =ReactiveProcess)
  | ReactiveSpawnFailed(reactor: =Reactor, error: SystemError)
  | ReactiveSpawnCleanupFailed(
    reactor: =Reactor,
    process: =Process,
    errors: List<SystemError>,
  )

type =ProcessCleanupStep =
  | ProcessCleanupCompleted(errors: List<SystemError>)
  | ProcessCleanupFailed(
    process: =Process,
    errors: List<SystemError>,
  )

type =OwnedProcessObservation = OwnedProcessObservation(
  process: =Process,
  id: Int,
)

type =OwnedCleanupErrors = OwnedCleanupErrors(
  process: =Process,
  errors: List<SystemError>,
)

type =ReactiveCloseStep = ReactiveCloseStep(
  reactor: =Reactor,
  errors: List<SystemError>,
)

/// Canonical finite execution always captures binary output and requires all
/// resource policy explicitly. This fixed result shape cannot disagree with
/// the request at runtime.
export type RunInput =
  | RunClosedInput
  | RunInput(bytes: Bytes)

export type RunTimeout = RunTimeout(private milliseconds: Int)
export type OutputLimit = OutputLimit(private bytes: Int)

export type RunRequest = RunRequest(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  input: RunInput,
  timeout: RunTimeout,
  stdoutLimit: OutputLimit,
  stderrLimit: OutputLimit,
)

export type =RunStatusStep =
  | RunStatusFinished(status: ExitStatus)
  | RunStatusWaitFailed(process: =Process, error: SystemError)
  | RunStatusFinishedWithCleanupErrors(
    status: ExitStatus,
    errors: List<SystemError>,
  )
  | RunStatusWaitFailedWithCleanupErrors(
    process: =Process,
    error: SystemError,
    cleanupErrors: List<SystemError>,
  )

export type =InteractiveSpawnStep =
  | InteractiveSpawned(process: =InteractiveProcess)
  | InteractiveSpawnedWithCleanupErrors(
    process: =InteractiveProcess,
    errors: List<SystemError>,
  )
  | InteractiveSpawnRejected(error: SystemError)

/// Outcome of a finished child process.
export type =RunResult =
  | RunResult(exitCode: Int, stdout: String, stderr: String)
  | LegacyCleanupFailed(
    process: =Process,
    errors: List<SystemError>,
  )

/// Why a child stopped, without conflating signals with conventional codes.
export type ExitStatus =
  | Exited(code: Int)
  | Signaled(signal: Int)

/// Complete bounded capture from a child that finished normally.
export type Capture = Capture(status: ExitStatus, stdout: Bytes, stderr: Bytes)

/// The resource bound that terminated a child. Partial captures are retained.
export type CaptureLimit =
  | TimeLimitExceeded
  | StdoutLimitExceeded
  | StderrLimitExceeded

export type =BoundedOutcome =
  | Completed(capture: Capture)
  | CompletedWithCleanupErrors(
    capture: Capture,
    errors: List<SystemError>,
  )
  | LimitExceeded(limit: CaptureLimit, stdout: Bytes, stderr: Bytes)
  | LimitExceededWithCleanupErrors(
    limit: CaptureLimit,
    stdout: Bytes,
    stderr: Bytes,
    errors: List<SystemError>,
  )
  | BoundedCleanupFailed(
    process: =Process,
    errors: List<SystemError>,
  )

type RunInputCapture = RunInputCapture(
  channel: Option<WriteChannel>,
  contents: Bytes,
  offset: Int,
)

type RunOutputCapture = RunOutputCapture(
  channel: Option<ReadChannel>,
  reversedChunks: List<Bytes>,
  length: Int,
  limit: Int,
)

type =RunChild =
  | RunChildRunning(process: =Process)
  | RunChildFinished(status: ExitStatus)

type =RunState = RunState(
  reactor: =Reactor,
  child: =RunChild,
  input: RunInputCapture,
  stdout: RunOutputCapture,
  stderr: RunOutputCapture,
  deadline: Int,
)

type =RunOutputAdvance =
  | RunOutputAdvanced(reactor: =Reactor, output: RunOutputCapture, progressed: Bool)
  | RunOutputLimitExceeded(reactor: =Reactor, output: RunOutputCapture)
  | RunOutputFailed(reactor: =Reactor, error: SystemError)

type KernelCommandData = KernelCommandData(
  program: SpawnProgram,
  arguments: List<String>,
)

type =StandardIoActionsStep =
  | StandardIoActionsConfigured(
    actions: =SpawnFileActions,
    standardIo: =StandardIo,
  )
  | StandardIoActionsFailed(
    actions: =SpawnFileActions,
    standardIo: =StandardIo,
    code: Int,
  )

type =InputActionStep =
  | InputActionConfigured(actions: =SpawnFileActions, source: =InputSource)
  | InputActionFailed(
    actions: =SpawnFileActions,
    source: =InputSource,
    code: Int,
  )

type =OutputActionStep =
  | OutputActionConfigured(actions: =SpawnFileActions, sink: =OutputSink)
  | OutputActionFailed(
    actions: =SpawnFileActions,
    sink: =OutputSink,
    code: Int,
  )

function configureStandardIoActions(
  actions: =SpawnFileActions,
  standardIo: =StandardIo,
): =StandardIoActionsStep {
  let StandardIo(=stdin, =stdout, =stderr) = standardIo
  return match configureInputAction(actions: actions, source: stdin) {
    InputActionFailed(=actions, =source, code) => StandardIoActionsFailed(
      actions: actions,
      standardIo: StandardIo(stdin: source, stdout: stdout, stderr: stderr),
      code: code,
    ),
    InputActionConfigured(=actions, =source) => match configureOutputAction(
      actions: actions,
      sink: stdout,
      targetError: false,
    ) {
      OutputActionFailed(=actions, =sink, code) => StandardIoActionsFailed(
        actions: actions,
        standardIo: StandardIo(stdin: source, stdout: sink, stderr: stderr),
        code: code,
      ),
      OutputActionConfigured(
        actions: =actions,
        sink: =configuredStdout,
      ) => match configureOutputAction(
        actions: actions,
        sink: stderr,
        targetError: true,
      ) {
        OutputActionFailed(
          actions: =actions,
          sink: =configuredStderr,
          code: code,
        ) => StandardIoActionsFailed(
          actions: actions,
          standardIo: StandardIo(
            stdin: source,
            stdout: configuredStdout,
            stderr: configuredStderr,
          ),
          code: code,
        ),
        OutputActionConfigured(
          actions: =actions,
          sink: =configuredStderr,
        ) => StandardIoActionsConfigured(
          actions: actions,
          standardIo: StandardIo(
            stdin: source,
            stdout: configuredStdout,
            stderr: configuredStderr,
          ),
        ),
      },
    },
  }
}

function configureInputAction(
  actions: =SpawnFileActions,
  source: =InputSource,
): =InputActionStep {
  return match source {
    InheritInput => match spawnKernel.addInheritedStandard(
      actions: actions,
      target: ChildStandardInput,
    ) {
      ActionsChanged(=actions) => InputActionConfigured(
        actions: actions,
        source: InheritInput,
      ),
      ActionsChangeFailed(=actions, code) => InputActionFailed(
        actions: actions,
        source: InheritInput,
        code: code,
      ),
    },
    ClosedInput => match spawnKernel.addNullDevice(
      actions: actions,
      target: ChildStandardInput,
    ) {
      ActionsChanged(=actions) => InputActionConfigured(
        actions: actions,
        source: ClosedInput,
      ),
      ActionsChangeFailed(=actions, code) => InputActionFailed(
        actions: actions,
        source: ClosedInput,
        code: code,
      ),
    },
    ReadFrom(=childStream) => match streamModule.addReadChildAction(
      actions: actions,
      stream: childStream,
      target: ChildStandardInput,
    ) {
      ReadChildActionAdded(=actions, =stream) => InputActionConfigured(
        actions: actions,
        source: ReadFrom(stream: stream),
      ),
      ReadChildActionFailed(=actions, =stream, code) => InputActionFailed(
        actions: actions,
        source: ReadFrom(stream: stream),
        code: code,
      ),
    },
  }
}

function configureOutputAction(
  actions: =SpawnFileActions,
  sink: =OutputSink,
  targetError: Bool,
): =OutputActionStep {
  let target = if (targetError) {
    produce ChildStandardError
  } else {
    produce ChildStandardOutput
  }
  return match sink {
    InheritOutput => match spawnKernel.addInheritedStandard(
      actions: actions,
      target: target,
    ) {
      ActionsChanged(=actions) => OutputActionConfigured(
        actions: actions,
        sink: InheritOutput,
      ),
      ActionsChangeFailed(=actions, code) => OutputActionFailed(
        actions: actions,
        sink: InheritOutput,
        code: code,
      ),
    },
    DiscardOutput => match spawnKernel.addNullDevice(
      actions: actions,
      target: target,
    ) {
      ActionsChanged(=actions) => OutputActionConfigured(
        actions: actions,
        sink: DiscardOutput,
      ),
      ActionsChangeFailed(=actions, code) => OutputActionFailed(
        actions: actions,
        sink: DiscardOutput,
        code: code,
      ),
    },
    WriteTo(=childStream) => match streamModule.addWriteChildAction(
      actions: actions,
      stream: childStream,
      target: target,
    ) {
      WriteChildActionAdded(=actions, =stream) => OutputActionConfigured(
        actions: actions,
        sink: WriteTo(stream: stream),
      ),
      WriteChildActionFailed(=actions, =stream, code) => OutputActionFailed(
        actions: actions,
        sink: WriteTo(stream: stream),
        code: code,
      ),
    },
  }
}

function kernelCommand(command: Command): Result<KernelCommandData, KernelError> {
  let Command(program, arguments) = command
  let selected = match program {
    SearchPath(name) => spawnKernel.searchProgram(executable: name),
    Executable(executablePath) => spawnKernel.exactProgram(
      executable: path.display(path: executablePath),
    ),
  }
  return match selected {
    Err(code) => Err(code),
    Ok(program) => Ok(KernelCommandData(
      program: program,
      arguments: kernelArguments(arguments: arguments, reversed: []),
    )),
  }
}

function kernelArguments(
  arguments: List<Argument>,
  reversed: List<String>,
): List<String> {
  return match arguments {
    [] => list.reverse(of: reversed),
    [Argument(value), ...rest] => kernelArguments(
      arguments: rest,
      reversed: list.prepend(item: value, onto: reversed),
    ),
  }
}

function kernelEnvironment(
  environment: Environment,
): Result<SpawnEnvironment, KernelError> {
  return match environment {
    InheritEnvironment => Ok(InheritHostEnvironment),
    InheritEnvironmentWith(overrides) => match kernelEnvironmentEntries(
      entries: overrides,
      reversed: [],
    ) {
      Err(code) => Err(code),
      Ok(entries) => spawnKernel.inheritEnvironmentWith(overrides: entries),
    },
    ExactEnvironment(variables) => match kernelEnvironmentEntries(
      entries: variables,
      reversed: [],
    ) {
      Err(code) => Err(code),
      Ok(entries) => spawnKernel.exactEnvironment(variables: entries),
    },
  }
}

function kernelEnvironmentEntries(
  entries: List<EnvironmentVariable>,
  reversed: List<SpawnEnvironmentEntry>,
): Result<List<SpawnEnvironmentEntry>, KernelError> {
  return match entries {
    [] => Ok(list.reverse(of: reversed)),
    [EnvironmentVariable(name, value), ...rest] => match spawnKernel.environmentEntryValue(
      name: name,
      value: value,
    ) {
      Err(code) => Err(code),
      Ok(entry) => kernelEnvironmentEntries(
        entries: rest,
        reversed: list.prepend(item: entry, onto: reversed),
      ),
    },
  }
}

function closeStandardIo(standardIo: =StandardIo): List<SystemError> {
  let StandardIo(=stdin, =stdout, =stderr) = standardIo
  let afterInput = closeInputSource(source: stdin, errors: [])
  let afterOutput = closeOutputSink(sink: stdout, errors: afterInput)
  return closeOutputSink(sink: stderr, errors: afterOutput)
}

function closeInputSource(
  source: =InputSource,
  errors: List<SystemError>,
): List<SystemError> {
  return match source {
    InheritInput => errors,
    ClosedInput => errors,
    ReadFrom(=childStream) => match streamModule.closeChildRead(stream: childStream) {
      StreamClosed => errors,
      StreamCloseFailed(error) => list.prepend(item: error, onto: errors),
    },
  }
}

function closeOutputSink(
  sink: =OutputSink,
  errors: List<SystemError>,
): List<SystemError> {
  return match sink {
    InheritOutput => errors,
    DiscardOutput => errors,
    WriteTo(=childStream) => match streamModule.closeChildWrite(stream: childStream) {
      StreamClosed => errors,
      StreamCloseFailed(error) => list.prepend(item: error, onto: errors),
    },
  }
}

function spawnError(
  operation: String,
  code: Int,
  closeErrors: List<SystemError>,
  cleanup: String,
): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: operation + " failed with errno " + int.toString(of: code)
      + if (cleanup == "") { produce "" } else { produce "; cleanup: " + cleanup }
      + match closeErrors {
        [] => "",
        _ => "; stream close failures: " + inspect(closeErrors),
      },
  )
}

function spawnPreparationError(
  error: SpawnPreparationError,
  closeErrors: List<SystemError>,
  cleanupCodes: List<Int>,
): SystemError {
  let cleanup = match cleanupCodes {
    [] => "",
    _ => "; cleanup failures: " + inspect(cleanupCodes),
  }
  let streams = match closeErrors {
    [] => "",
    _ => "; stream close failures: " + inspect(closeErrors),
  }
  return match error {
    SpawnInputInvalid => SystemError(
      kind: InvalidInput,
      operation: "process.spawn.prepare",
      subject: None,
      code: None,
      message: "spawn input is not representable by the host ABI" + cleanup + streams,
    ),
    SpawnArgumentSpaceUnavailable => SystemError(
      kind: Other,
      operation: "process.spawn.prepare",
      subject: None,
      code: None,
      message: "the host did not provide a usable argument-space limit" + cleanup + streams,
    ),
    SpawnArgumentLimitExceeded => SystemError(
      kind: ResourceLimit,
      operation: "process.spawn.prepare",
      subject: None,
      code: None,
      message: "arguments and environment exceed the host argument-space limit" + cleanup + streams,
    ),
    SpawnHostPreparationFailed(code) => spawnError(
      operation: "process.spawn.prepare",
      code: code,
      closeErrors: closeErrors,
      cleanup: cleanup,
    ),
  }
}

function spawnInUno(request: =SpawnRequest): =SpawnStep {
  let SpawnRequest(
    command,
    environment,
    workingDirectory,
    =standardIo,
    family,
  ) = request
  return match kernelCommand(command: command) {
    Err(error) => SpawnRejected(error: spawnError(
      operation: "process.spawn.command",
      code: spawnKernel.kernelErrorCode(error: error),
      closeErrors: closeStandardIo(standardIo: standardIo),
      cleanup: "",
    )),
    Ok(KernelCommandData(program, arguments)) => match kernelEnvironment(
      environment: environment,
    ) {
      Err(error) => SpawnRejected(error: spawnError(
        operation: "process.spawn.environment",
        code: spawnKernel.kernelErrorCode(error: error),
        closeErrors: closeStandardIo(standardIo: standardIo),
        cleanup: "",
      )),
      Ok(kernelEnvironmentValue) => match spawnKernel.createActions(unused: 0) {
        Err(error) => SpawnRejected(error: spawnError(
          operation: "process.spawn.actions",
          code: spawnKernel.kernelErrorCode(error: error),
          closeErrors: closeStandardIo(standardIo: standardIo),
          cleanup: "",
        )),
        Ok(=actions) => match configureStandardIoActions(
          actions: actions,
          standardIo: standardIo,
        ) {
          StandardIoActionsFailed(=actions, =standardIo, code) => {
            let cleanup = endActionsMessage(actions: actions)
            produce SpawnRejected(error: spawnError(
              operation: "process.spawn.standardIo",
              code: code,
              closeErrors: closeStandardIo(standardIo: standardIo),
              cleanup: cleanup,
            ))
          },
          StandardIoActionsConfigured(=actions, =standardIo) => configureSpawnDirectory(
            actions: actions,
            standardIo: standardIo,
            workingDirectory: workingDirectory,
            family: family,
            program: program,
            arguments: arguments,
            environment: kernelEnvironmentValue,
          ),
        },
      },
    },
  }
}

/// Build the terminal-specific child actions in Uno while reusing the same
/// bounded argv/environment preparation and KernelChild authority as normal
/// process spawning.
export function spawnTerminalKernel(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  columns: Int,
  rows: Int,
): =TerminalKernelSpawnStep {
  return match kernelCommand(command: command) {
    Err(error) => TerminalKernelSpawnRejected(error: spawnError(
      operation: "terminal.spawn.command",
      code: spawnKernel.kernelErrorCode(error: error),
      closeErrors: [],
      cleanup: "",
    )),
    Ok(KernelCommandData(program, arguments)) => match kernelEnvironment(
      environment: environment,
    ) {
      Err(error) => TerminalKernelSpawnRejected(error: spawnError(
        operation: "terminal.spawn.environment",
        code: spawnKernel.kernelErrorCode(error: error),
        closeErrors: [],
        cleanup: "",
      )),
      Ok(preparedEnvironment) => match spawnKernel.openTerminal(
        columns: columns,
        rows: rows,
      ) {
        KernelTerminalOpenFailed(code, cleanupCodes) => TerminalKernelSpawnRejected(
          error: spawnError(
            operation: "terminal.spawn.open",
            code: code,
            closeErrors: [],
            cleanup: inspect(cleanupCodes),
          ),
        ),
        KernelTerminalOpened(=endpoint) => match spawnKernel.createActions(unused: 0) {
          Err(error) => {
            let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
            produce TerminalKernelSpawnRejected(error: spawnError(
              operation: "terminal.spawn.actions",
              code: spawnKernel.kernelErrorCode(error: error),
              closeErrors: endpointErrors,
              cleanup: "",
            ))
          },
          Ok(=actions) => match spawnKernel.addTerminalActions(
            actions: actions,
            endpoint: endpoint,
          ) {
            TerminalActionsFailed(=actions, =endpoint, code) => {
              let actionCleanup = endActionsMessage(actions: actions)
              let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
              produce TerminalKernelSpawnRejected(error: spawnError(
                operation: "terminal.spawn.actions",
                code: code,
                closeErrors: endpointErrors,
                cleanup: actionCleanup,
              ))
            },
            TerminalActionsConfigured(=actions, =endpoint) => configureTerminalDirectory(
              actions: actions,
              endpoint: endpoint,
              workingDirectory: workingDirectory,
              program: program,
              arguments: arguments,
              environment: preparedEnvironment,
            ),
          },
        },
      },
    },
  }
}

function configureTerminalDirectory(
  actions: =SpawnFileActions,
  endpoint: =KernelTerminalEndpoint,
  workingDirectory: WorkingDirectory,
  program: SpawnProgram,
  arguments: List<String>,
  environment: SpawnEnvironment,
): =TerminalKernelSpawnStep {
  let =configured = match workingDirectory {
    InheritWorkingDirectory => ActionsChanged(actions: actions),
    AtDirectory(directory) => spawnKernel.addWorkingDirectory(
      actions: actions,
      path: path.display(path: directory),
    ),
  }
  return match configured {
    ActionsChangeFailed(=actions, code) => {
      let actionCleanup = endActionsMessage(actions: actions)
      let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
      produce TerminalKernelSpawnRejected(error: spawnError(
        operation: "terminal.spawn.workingDirectory",
        code: code,
        closeErrors: endpointErrors,
        cleanup: actionCleanup,
      ))
    },
    ActionsChanged(=actions) => configureTerminalAttributes(
      actions: actions,
      endpoint: endpoint,
      program: program,
      arguments: arguments,
      environment: environment,
    ),
  }
}

function configureTerminalAttributes(
  actions: =SpawnFileActions,
  endpoint: =KernelTerminalEndpoint,
  program: SpawnProgram,
  arguments: List<String>,
  environment: SpawnEnvironment,
): =TerminalKernelSpawnStep {
  return match spawnKernel.createAttributes(unused: 0) {
    Err(error) => {
      let actionCleanup = endActionsMessage(actions: actions)
      let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
      produce TerminalKernelSpawnRejected(error: spawnError(
        operation: "terminal.spawn.attributes",
        code: spawnKernel.kernelErrorCode(error: error),
        closeErrors: endpointErrors,
        cleanup: actionCleanup,
      ))
    },
    Ok(=attributes) => match spawnKernel.configureSession(attributes: attributes) {
      AttributesChangeFailed(=attributes, code) => {
        let attributeCleanup = endAttributesMessage(attributes: attributes)
        let actionCleanup = endActionsMessage(actions: actions)
        let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
        produce TerminalKernelSpawnRejected(error: spawnError(
          operation: "terminal.spawn.attributes",
          code: code,
          closeErrors: endpointErrors,
          cleanup: attributeCleanup + actionCleanup,
        ))
      },
      AttributesChanged(=attributes) => finishTerminalKernelSpawn(
        result: spawnKernel.spawn(
          actions: actions,
          attributes: attributes,
          program: program,
          arguments: arguments,
          environment: environment,
        ),
        endpoint: endpoint,
      ),
    },
  }
}

function finishTerminalKernelSpawn(
  result: =KernelSpawnStep,
  endpoint: =KernelTerminalEndpoint,
): =TerminalKernelSpawnStep {
  return match result {
    KernelSpawnFailed(code, cleanupCodes) => {
      let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
      produce TerminalKernelSpawnRejected(error: spawnError(
        operation: "terminal.spawn",
        code: code,
        closeErrors: endpointErrors,
        cleanup: inspect(cleanupCodes),
      ))
    },
    KernelSpawnPreparationFailed(error, cleanupCodes) => {
      let endpointErrors = terminalEndpointErrors(endpoint: endpoint, onto: [])
      produce TerminalKernelSpawnRejected(error: spawnPreparationError(
        error: error,
        closeErrors: endpointErrors,
        cleanupCodes: cleanupCodes,
      ))
    },
    KernelSpawned(=child) => finishTerminalDescriptors(
      child: child,
      endpoint: endpoint,
      cleanupErrors: [],
    ),
    KernelSpawnedWithCleanupErrors(=child, codes) => finishTerminalDescriptors(
      child: child,
      endpoint: endpoint,
      cleanupErrors: cleanupSystemErrors(codes: codes, onto: []),
    ),
  }
}

function finishTerminalDescriptors(
  child: =KernelChild,
  endpoint: =KernelTerminalEndpoint,
  cleanupErrors: List<SystemError>,
): =TerminalKernelSpawnStep {
  return match spawnKernel.finishTerminal(endpoint: endpoint) {
    KernelTerminalDescriptorsFailed(code, cleanupCodes) => {
      let Spawned(process: =process, id: _) = spawnedFromKernel(
        child: child,
        family: NewProcessGroup,
      )
      produce TerminalKernelSpawnCleanupFailed(
        process: process,
        errors: list.prepend(
          item: hostError(operation: "terminal.spawn.descriptors", code: code),
          onto: cleanupSystemErrors(codes: cleanupCodes, onto: cleanupErrors),
        ),
      )
    },
    KernelTerminalDescriptors(output, input, control) => {
      let Spawned(process: =process, id: id) = spawnedFromKernel(
        child: child,
        family: NewProcessGroup,
      )
      produce TerminalKernelSpawned(
        process: process,
        id: id,
        output: output,
        input: input,
        control: control,
        cleanupErrors: cleanupErrors,
      )
    },
  }
}

function terminalEndpointErrors(
  endpoint: =KernelTerminalEndpoint,
  onto: List<SystemError>,
): List<SystemError> {
  return match spawnKernel.endTerminal(endpoint: endpoint) {
    Ok(_) => onto,
    Err(error) => list.prepend(
      item: hostError(
        operation: "terminal.spawn.endpoint.cleanup",
        code: spawnKernel.kernelErrorCode(error: error),
      ),
      onto: onto,
    ),
  }
}

function configureSpawnDirectory(
  actions: =SpawnFileActions,
  standardIo: =StandardIo,
  workingDirectory: WorkingDirectory,
  family: ProcessFamily,
  program: SpawnProgram,
  arguments: List<String>,
  environment: SpawnEnvironment,
): =SpawnStep {
  let =configured = match workingDirectory {
    InheritWorkingDirectory => ActionsChanged(actions: actions),
    AtDirectory(directory) => spawnKernel.addWorkingDirectory(
      actions: actions,
      path: path.display(path: directory),
    ),
  }
  return match configured {
    ActionsChangeFailed(=actions, code) => {
      let cleanup = endActionsMessage(actions: actions)
      produce SpawnRejected(error: spawnError(
        operation: "process.spawn.workingDirectory",
        code: code,
        closeErrors: closeStandardIo(standardIo: standardIo),
        cleanup: cleanup,
      ))
    },
    ActionsChanged(=actions) => configureSpawnAttributes(
      actions: actions,
      standardIo: standardIo,
      family: family,
      program: program,
      arguments: arguments,
      environment: environment,
    ),
  }
}

function configureSpawnAttributes(
  actions: =SpawnFileActions,
  standardIo: =StandardIo,
  family: ProcessFamily,
  program: SpawnProgram,
  arguments: List<String>,
  environment: SpawnEnvironment,
): =SpawnStep {
  return match spawnKernel.createAttributes(unused: 0) {
    Err(error) => {
      let cleanup = endActionsMessage(actions: actions)
      produce SpawnRejected(error: spawnError(
        operation: "process.spawn.attributes",
        code: spawnKernel.kernelErrorCode(error: error),
        closeErrors: closeStandardIo(standardIo: standardIo),
        cleanup: cleanup,
      ))
    },
    Ok(=attributes) => {
      let =configured = match family {
        ChildProcess => spawnKernel.configureChild(attributes: attributes),
        NewProcessGroup => spawnKernel.configureGroup(attributes: attributes),
      }
      produce match configured {
        AttributesChangeFailed(=attributes, code) => {
          let attributeCleanup = endAttributesMessage(attributes: attributes)
          let actionCleanup = endActionsMessage(actions: actions)
          produce SpawnRejected(error: spawnError(
            operation: "process.spawn.attributes",
            code: code,
            closeErrors: closeStandardIo(standardIo: standardIo),
            cleanup: attributeCleanup + actionCleanup,
          ))
        },
        AttributesChanged(=attributes) => finishUnoSpawn(
          actions: actions,
          attributes: attributes,
          standardIo: standardIo,
          family: family,
          program: program,
          arguments: arguments,
          environment: environment,
        ),
      }
    },
  }
}

function finishUnoSpawn(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  standardIo: =StandardIo,
  family: ProcessFamily,
  program: SpawnProgram,
  arguments: List<String>,
  environment: SpawnEnvironment,
): =SpawnStep {
  let =result = spawnKernel.spawn(
    actions: actions,
    attributes: attributes,
    program: program,
    arguments: arguments,
    environment: environment,
  )
  let closeErrors = closeStandardIo(standardIo: standardIo)
  return match result {
    KernelSpawnPreparationFailed(error, cleanupCodes) => SpawnRejected(
      error: spawnPreparationError(
        error: error,
        closeErrors: closeErrors,
        cleanupCodes: cleanupCodes,
      ),
    ),
    KernelSpawnFailed(code, cleanupCodes) => SpawnRejected(error: spawnError(
      operation: "process.spawn",
      code: code,
      closeErrors: closeErrors,
      cleanup: match cleanupCodes {
        [] => "",
        _ => inspect(cleanupCodes),
      },
    )),
    KernelSpawnedWithCleanupErrors(=child, codes) => {
      let =spawned = spawnedFromKernel(child: child, family: family)
      produce SpawnSucceededWithCleanupErrors(
        spawned: spawned,
        errors: cleanupSystemErrors(codes: codes, onto: closeErrors),
      )
    },
    KernelSpawned(=child) => match closeErrors {
      [] => {
        produce SpawnSucceeded(
          spawned: spawnedFromKernel(child: child, family: family),
        )
      },
      _ => SpawnSucceededWithCleanupErrors(
        spawned: spawnedFromKernel(child: child, family: family),
        errors: closeErrors,
      ),
    },
  }
}

export function spawnedFromKernel(
  child: =KernelChild,
  family: ProcessFamily,
): =Spawned {
  let KernelChildObservation(=child, identity) = spawnKernel.observeChild(
    child: child,
  )
  return Spawned(
    process: KernelManaged(child: child, family: family),
    id: ProcessId(value: identity),
  )
}

function cleanupSystemErrors(
  codes: List<Int>,
  onto: List<SystemError>,
): List<SystemError> {
  return match codes {
    [] => onto,
    [code, ...rest] => cleanupSystemErrors(
      codes: rest,
      onto: list.prepend(
        item: hostError(operation: "process.spawn.cleanup", code: code),
        onto: onto,
      ),
    ),
  }
}

function endActionsMessage(actions: =SpawnFileActions): String {
  return match spawnKernel.endActions(actions: actions) {
    Ok(_) => "",
    Err(error) => "; action cleanup failed: " + inspect(error),
  }
}

function endAttributesMessage(attributes: =SpawnAttributes): String {
  return match spawnKernel.endAttributes(attributes: attributes) {
    Ok(_) => "",
    Err(error) => "; attribute cleanup failed: " + int.toString(
      of: spawnKernel.kernelErrorCode(error: error),
    ),
  }
}

extern "<stdlib.h>" for posix {
  type "int" as HostExitCode(value: Int)
  function "exit" as hostExit(code: HostExitCode): Never
  function "abort" as hostAbort(): Never
}

export function runTimeout(milliseconds: Int): Result<RunTimeout, SystemError> {
  return if (milliseconds <= 0 || milliseconds > 86400000) {
    produce Err(SystemError(
      kind: InvalidInput,
      operation: "process.runTimeout",
      subject: None,
      code: None,
      message: "milliseconds must be between 1 and 86400000",
    ))
  } else {
    produce Ok(RunTimeout(milliseconds: milliseconds))
  }
}

export function outputLimit(bytes: Int): Result<OutputLimit, SystemError> {
  return if (bytes < 0 || bytes > 67108864) {
    produce Err(SystemError(
      kind: InvalidInput,
      operation: "process.outputLimit",
      subject: None,
      code: None,
      message: "bytes must be between 0 and 67108864",
    ))
  } else {
    produce Ok(OutputLimit(bytes: bytes))
  }
}

/// Run one finite process with nonblocking stdin/stdout/stderr, explicit
/// bounds, exact environment/cwd semantics, and process-group cleanup. Each
/// channel advances at most once per loop so a continuously ready stream
/// cannot starve the others. Captured chunks never exceed their declared
/// limits; one extra byte is read only to prove that a limit was exceeded.
export function run(request: RunRequest): Result<=BoundedOutcome, SystemError> {
  let RunRequest(
    command: command,
    environment: environment,
    workingDirectory: workingDirectory,
    input: requestedInput,
    timeout: RunTimeout(milliseconds: timeout),
    stdoutLimit: OutputLimit(bytes: stdoutLimit),
    stderrLimit: OutputLimit(bytes: stderrLimit),
  ) = request
  let input = match requestedInput {
    RunClosedInput => bytes.empty,
    RunInput(contents) => contents,
  }
  if (bytes.length(of: input) > 67108864) {
    return Err(SystemError(
      kind: ResourceLimit,
      operation: "process.run",
      subject: None,
      code: None,
      message: "stdin must not exceed 67108864 bytes",
    ))
  }
  return match net.capacity(maximumRegistrations: 3) {
    Err(error) => Err(error),
    Ok(capacity) => match net.create(capacity: capacity) {
      Err(error) => Err(error),
      Ok(=reactor) => match spawnReactive(
        reactor: reactor,
        command: command,
        environment: environment,
        workingDirectory: workingDirectory,
        family: NewProcessGroup,
      ) {
        ReactiveSpawnFailed(=next, error) => match net.close(reactor: next) {
          Ok(_) => Err(error),
          Err(closeError) => Err(withCleanupError(
            error: error,
            cleanup: closeError,
          )),
        },
        ReactiveSpawnCleanupFailed(=next, =process, errors) => match net.close(
          reactor: next,
        ) {
          Ok(_) => Ok(BoundedCleanupFailed(
            process: process,
            errors: errors,
          )),
          Err(closeError) => Ok(BoundedCleanupFailed(
            process: process,
            errors: list.prepend(item: closeError, onto: errors),
          )),
        },
        ReactiveSpawned(=next, =reactive) => {
          let ReactiveProcess(
            process: =child,
            id: _,
            stdin: stdin,
            stdout: stdout,
            stderr: stderr,
          ) = reactive
          produce match clock.monotonicMilliseconds(unused: 0) {
            Err(error) => closeAfterFailure(
              reactor: next,
              child: RunChildRunning(process: child),
              error: error,
            ),
            Ok(started) => runLoop(state: RunState(
              reactor: next,
              child: RunChildRunning(process: child),
              input: RunInputCapture(channel: Some(stdin), contents: input, offset: 0),
              stdout: RunOutputCapture(
                channel: Some(stdout),
                reversedChunks: [],
                length: 0,
                limit: stdoutLimit,
              ),
              stderr: RunOutputCapture(
                channel: Some(stderr),
                reversedChunks: [],
                length: 0,
                limit: stderrLimit,
              ),
              deadline: runAdd(left: started, right: timeout),
            )),
          }
        },
      },
    },
  }
}

function runLoop(state: =RunState): Result<=BoundedOutcome, SystemError> {
  let RunState(
    reactor: =reactor,
    child: =child,
    input: input,
    stdout: stdout,
    stderr: stderr,
    deadline: deadline,
  ) = state
  return match child {
    RunChildFinished(status) => runIo(
      state: RunState(
        reactor: reactor,
        child: RunChildFinished(status: status),
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      ),
    ),
    RunChildRunning(=process) => match wait(
      process: process,
      mode: CheckWithoutBlocking,
    ) {
      Finished(status) => runIo(state: RunState(
        reactor: reactor,
        child: RunChildFinished(status: status),
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      )),
      StillRunning(=next) => runIo(state: RunState(
        reactor: reactor,
        child: RunChildRunning(process: next),
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      )),
      WaitFailed(=next, error) => closeAfterFailure(
        reactor: reactor,
        child: RunChildRunning(process: next),
        error: error,
      ),
    },
  }
}

function runIo(state: =RunState): Result<=BoundedOutcome, SystemError> {
  let RunState(
    reactor: =reactor,
    child: =child,
    input: input,
    stdout: stdout,
    stderr: stderr,
    deadline: deadline,
  ) = state
  let =inputStep = match child {
    RunChildFinished(status) => closeRunInput(
      reactor: reactor,
      input: input,
      child: RunChildFinished(status: status),
    ),
    RunChildRunning(=process) => advanceRunInput(
      reactor: reactor,
      input: input,
      child: RunChildRunning(process: process),
    ),
  }
  return continueAfterInput(
    step: inputStep,
    stdout: stdout,
    stderr: stderr,
    deadline: deadline,
  )
}

/// `child` is threaded through input advancement so its linear authority can
/// never be separated from a reactor failure. The returned state carries it
/// in a private sentinel field encoded by `RunInputWithChild` below.
type =RunInputWithChild =
  | RunInputWithChild(
      reactor: =Reactor,
      child: =RunChild,
      input: RunInputCapture,
      progressed: Bool,
    )
  | RunInputWithChildFailed(
      reactor: =Reactor,
      child: =RunChild,
      error: SystemError,
    )

function closeRunInput(
  reactor: =Reactor,
  input: RunInputCapture,
  child: =RunChild,
): =RunInputWithChild {
  let RunInputCapture(channel: channel, contents: contents, offset: offset) = input
  return match channel {
    None => RunInputWithChild(
      reactor: reactor,
      child: child,
      input: input,
      progressed: false,
    ),
    Some(open) => match net.closeWriteChannel(reactor: reactor, channel: open) {
      RegistrationClosed(=next) => RunInputWithChild(
        reactor: next,
        child: child,
        input: RunInputCapture(channel: None, contents: contents, offset: offset),
        progressed: true,
      ),
      RegistrationCloseFailed(=next, error) => RunInputWithChildFailed(
        reactor: next,
        child: child,
        error: error,
      ),
    },
  }
}

function advanceRunInput(
  reactor: =Reactor,
  input: RunInputCapture,
  child: =RunChild,
): =RunInputWithChild {
  let RunInputCapture(channel: channel, contents: contents, offset: offset) = input
  return match channel {
    None => RunInputWithChild(
      reactor: reactor,
      child: child,
      input: input,
      progressed: false,
    ),
    Some(open) => {
      let length = bytes.length(of: contents)
      produce if (offset >= length) {
        produce closeRunInput(reactor: reactor, input: input, child: child)
      } else {
        let remaining = bytes.slice(of: contents, from: offset, to: length)
        produce match net.writeChannel(
          reactor: reactor,
          channel: open,
          contents: remaining,
        ) {
          ChannelWriteProgress(=next, bytesWritten) => {
            let nextOffset = runAdd(left: offset, right: bytesWritten)
            produce if (bytesWritten == 0) {
              produce RunInputWithChild(
                reactor: next,
                child: child,
                input: input,
                progressed: false,
              )
            } else {
              produce RunInputWithChild(
                reactor: next,
                child: child,
                input: RunInputCapture(
                  channel: Some(open),
                  contents: contents,
                  offset: nextOffset,
                ),
                progressed: true,
              )
            }
          },
          ChannelWriteWouldBlock(=next) => RunInputWithChild(
            reactor: next,
            child: child,
            input: input,
            progressed: false,
          ),
          ChannelWriteFailed(=next, error) => RunInputWithChildFailed(
            reactor: next,
            child: child,
            error: error,
          ),
        }
      }
    },
  }
}

function continueAfterInput(
  step: =RunInputWithChild,
  stdout: RunOutputCapture,
  stderr: RunOutputCapture,
  deadline: Int,
): Result<=BoundedOutcome, SystemError> {
  return match step {
    RunInputWithChildFailed(=reactor, =child, error) => closeAfterFailure(
      reactor: reactor,
      child: child,
      error: error,
    ),
    RunInputWithChild(=reactor, =child, input, inputProgressed) => {
      let =stdoutStep = advanceRunOutput(reactor: reactor, output: stdout)
      produce continueAfterStdout(
        step: stdoutStep,
        child: child,
        input: input,
        stderr: stderr,
        deadline: deadline,
        progressed: inputProgressed,
      )
    },
  }
}

function advanceRunOutput(
  reactor: =Reactor,
  output: RunOutputCapture,
): =RunOutputAdvance {
  let RunOutputCapture(
    channel: channel,
    reversedChunks: chunks,
    length: length,
    limit: limit,
  ) = output
  return match channel {
    None => RunOutputAdvanced(reactor: reactor, output: output, progressed: false),
    Some(open) => {
      let remaining = runSub(left: limit, right: length)
      let proofSize = runAdd(left: remaining, right: 1)
      let maximum = if (proofSize < 65536) { produce proofSize } else { produce 65536 }
      produce match net.readChannel(
        reactor: reactor,
        channel: open,
        maximumBytes: maximum,
      ) {
        ChannelReadData(=next, chunk) => {
          let chunkLength = bytes.length(of: chunk)
          produce if (chunkLength > remaining) {
            let prefix = bytes.slice(of: chunk, from: 0, to: remaining)
            let retained = if (remaining == 0) {
              produce chunks
            } else {
              produce list.prepend(item: prefix, onto: chunks)
            }
            produce RunOutputLimitExceeded(
              reactor: next,
              output: RunOutputCapture(
                channel: Some(open),
                reversedChunks: retained,
                length: limit,
                limit: limit,
              ),
            )
          } else {
            produce RunOutputAdvanced(
              reactor: next,
              output: RunOutputCapture(
                channel: Some(open),
                reversedChunks: list.prepend(item: chunk, onto: chunks),
                length: runAdd(left: length, right: chunkLength),
                limit: limit,
              ),
              progressed: true,
            )
          }
        },
        ChannelReadEnd(=next) => match net.closeReadChannel(
          reactor: next,
          channel: open,
        ) {
          RegistrationClosed(=closed) => RunOutputAdvanced(
            reactor: closed,
            output: RunOutputCapture(
              channel: None,
              reversedChunks: chunks,
              length: length,
              limit: limit,
            ),
            progressed: true,
          ),
          RegistrationCloseFailed(=closed, error) => RunOutputFailed(
            reactor: closed,
            error: error,
          ),
        },
        ChannelReadWouldBlock(=next) => RunOutputAdvanced(
          reactor: next,
          output: output,
          progressed: false,
        ),
        ChannelReadFailed(=next, error) => RunOutputFailed(
          reactor: next,
          error: error,
        ),
      }
    },
  }
}

function continueAfterStdout(
  step: =RunOutputAdvance,
  child: =RunChild,
  input: RunInputCapture,
  stderr: RunOutputCapture,
  deadline: Int,
  progressed: Bool,
): Result<=BoundedOutcome, SystemError> {
  return match step {
    RunOutputFailed(=reactor, error) => closeAfterFailure(
      reactor: reactor,
      child: child,
      error: error,
    ),
    RunOutputLimitExceeded(=reactor, stdout) => finishRunLimit(
      reactor: reactor,
      child: child,
      limit: StdoutLimitExceeded,
      stdout: stdout,
      stderr: stderr,
    ),
    RunOutputAdvanced(=reactor, stdout, stdoutProgressed) => {
      let =stderrStep = advanceRunOutput(reactor: reactor, output: stderr)
      produce continueAfterStderr(
        step: stderrStep,
        child: child,
        input: input,
        stdout: stdout,
        deadline: deadline,
        progressed: progressed || stdoutProgressed,
      )
    },
  }
}

function continueAfterStderr(
  step: =RunOutputAdvance,
  child: =RunChild,
  input: RunInputCapture,
  stdout: RunOutputCapture,
  deadline: Int,
  progressed: Bool,
): Result<=BoundedOutcome, SystemError> {
  return match step {
    RunOutputFailed(=reactor, error) => closeAfterFailure(
      reactor: reactor,
      child: child,
      error: error,
    ),
    RunOutputLimitExceeded(=reactor, stderr) => finishRunLimit(
      reactor: reactor,
      child: child,
      limit: StderrLimitExceeded,
      stdout: stdout,
      stderr: stderr,
    ),
    RunOutputAdvanced(=reactor, stderr, stderrProgressed) => continueRunIteration(
      state: RunState(
        reactor: reactor,
        child: child,
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      ),
      progressed: progressed || stderrProgressed,
    ),
  }
}

function continueRunIteration(
  state: =RunState,
  progressed: Bool,
): Result<=BoundedOutcome, SystemError> {
  let RunState(
    reactor: =reactor,
    child: =child,
    input: input,
    stdout: stdout,
    stderr: stderr,
    deadline: deadline,
  ) = state
  return match child {
    RunChildFinished(status) => if (progressed) {
      produce runLoop(state: RunState(
        reactor: reactor,
        child: RunChildFinished(status: status),
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      ))
    } else {
      produce finishRunCompleted(
        reactor: reactor,
        status: status,
        stdout: stdout,
        stderr: stderr,
      )
    },
    RunChildRunning(=process) => match clock.monotonicMilliseconds(unused: 0) {
      Err(error) => closeAfterFailure(
        reactor: reactor,
        child: RunChildRunning(process: process),
        error: error,
      ),
      Ok(now) => if (now >= deadline) {
        produce finishRunLimit(
          reactor: reactor,
          child: RunChildRunning(process: process),
          limit: TimeLimitExceeded,
          stdout: stdout,
          stderr: stderr,
        )
      } else if (progressed) {
        produce runLoop(state: RunState(
          reactor: reactor,
          child: RunChildRunning(process: process),
          input: input,
          stdout: stdout,
          stderr: stderr,
          deadline: deadline,
        ))
      } else {
        produce waitForRunEvent(
          state: RunState(
            reactor: reactor,
            child: RunChildRunning(process: process),
            input: input,
            stdout: stdout,
            stderr: stderr,
            deadline: deadline,
          ),
          now: now,
        )
      },
    },
  }
}

function waitForRunEvent(
  state: =RunState,
  now: Int,
): Result<=BoundedOutcome, SystemError> {
  let RunState(
    reactor: =reactor,
    child: =child,
    input: input,
    stdout: stdout,
    stderr: stderr,
    deadline: deadline,
  ) = state
  let remaining = runSub(left: deadline, right: now)
  let waitMilliseconds = if (remaining < runProcessPollMilliseconds) {
    produce remaining
  } else {
    produce runProcessPollMilliseconds
  }
  return match net.waitTimeout(milliseconds: waitMilliseconds) {
    Err(error) => closeAfterFailure(reactor: reactor, child: child, error: error),
    Ok(timeout) => match net.wait(reactor: reactor, timeout: timeout) {
      Ready(=next, _) => runLoop(state: RunState(
        reactor: next,
        child: child,
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      )),
      WaitTimedOut(=next) => runLoop(state: RunState(
        reactor: next,
        child: child,
        input: input,
        stdout: stdout,
        stderr: stderr,
        deadline: deadline,
      )),
      ReactorWaitFailed(=next, error) => closeAfterFailure(
        reactor: next,
        child: child,
        error: error,
      ),
    },
  }
}

function finishRunCompleted(
  reactor: =Reactor,
  status: ExitStatus,
  stdout: RunOutputCapture,
  stderr: RunOutputCapture,
): Result<=BoundedOutcome, SystemError> {
  return match net.close(reactor: reactor) {
    Err(error) => Err(error),
    Ok(_) => Ok(Completed(capture: Capture(
      status: status,
      stdout: runOutputBytes(output: stdout),
      stderr: runOutputBytes(output: stderr),
    ))),
  }
}

function finishRunLimit(
  reactor: =Reactor,
  child: =RunChild,
  limit: CaptureLimit,
  stdout: RunOutputCapture,
  stderr: RunOutputCapture,
): Result<=BoundedOutcome, SystemError> {
  let closeErrors = match net.close(reactor: reactor) {
    Err(error) => [error],
    Ok(_) => [],
  }
  let capturedStdout = runOutputBytes(output: stdout)
  let capturedStderr = runOutputBytes(output: stderr)
  return match cleanupRunChild(child: child, errors: closeErrors) {
    ProcessCleanupCompleted([]) => Ok(LimitExceeded(
      limit: limit,
      stdout: capturedStdout,
      stderr: capturedStderr,
    )),
    ProcessCleanupCompleted(errors) => Ok(LimitExceededWithCleanupErrors(
      limit: limit,
      stdout: capturedStdout,
      stderr: capturedStderr,
      errors: errors,
    )),
    ProcessCleanupFailed(=process, errors) => Ok(BoundedCleanupFailed(
      process: process,
      errors: errors,
    )),
  }
}

function closeAfterFailure(
  reactor: =Reactor,
  child: =RunChild,
  error: SystemError,
): Result<=BoundedOutcome, SystemError> {
  let errors = match net.close(reactor: reactor) {
    Ok(_) => [error],
    Err(closeError) => [closeError, error],
  }
  return match cleanupRunChild(child: child, errors: errors) {
    ProcessCleanupCompleted(allErrors) => Err(SystemError(
      kind: error.kind,
      operation: error.operation,
      subject: error.subject,
      code: error.code,
      message: error.message + "; cleanup: " + inspect(allErrors),
    )),
    ProcessCleanupFailed(=process, allErrors) => Ok(BoundedCleanupFailed(
      process: process,
      errors: allErrors,
    )),
  }
}

function withCleanupError(error: SystemError, cleanup: SystemError): SystemError {
  return SystemError(
    kind: error.kind,
    operation: error.operation,
    subject: error.subject,
    code: error.code,
    message: error.message + "; reactor cleanup failed: " + cleanup.message,
  )
}

function cleanupRunChild(
  child: =RunChild,
  errors: List<SystemError>,
): =ProcessCleanupStep {
  return match child {
    RunChildFinished(_) => ProcessCleanupCompleted(errors: errors),
    RunChildRunning(=process) => cleanupProcess(
      process: process,
      errors: errors,
    ),
  }
}

function runOutputBytes(output: RunOutputCapture): Bytes {
  let RunOutputCapture(
    channel: _,
    reversedChunks: reversed,
    length: _,
    limit: _,
  ) = output
  return bytes.concatAll(chunks: list.reverse(of: reversed))
}

function runAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("process.run integer addition overflow"),
  }
}

function runSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("process.run integer subtraction overflow"),
  }
}

export function runWithInput(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  input: Bytes,
  timeout: RunTimeout,
  stdoutLimit: OutputLimit,
  stderrLimit: OutputLimit,
): Result<=BoundedOutcome, SystemError> {
  return run(request: RunRequest(
    command: command,
    environment: environment,
    workingDirectory: workingDirectory,
    input: RunInput(bytes: input),
    timeout: timeout,
    stdoutLimit: stdoutLimit,
    stderrLimit: stderrLimit,
  ))
}

/// Validate a bare executable name for PATH lookup.
export function searchPath(name: String): Result<Program, SystemError> {
  return if (name == "" || string.contains(of: name, substring: "/") || hasNul(value: name) == 1) {
    produce invalidProcessInput(
      operation: "process.searchPath",
      subject: name,
      message: "executable name must be non-empty, contain no NUL, and contain no path separator",
    )
  } else {
    produce Ok(SearchPath(name: name))
  }
}

/// Select an already validated exact executable path.
export function executable(path: Path): Program {
  return Executable(path: path)
}

/// Validate one argv element.
export function argument(value: String): Result<Argument, SystemError> {
  return if (hasNul(value: value) == 1) {
    produce invalidProcessInput(
      operation: "process.argument",
      subject: value,
      message: "process argument must contain no NUL",
    )
  } else {
    produce Ok(Argument(value: value))
  }
}

/// Validate one exact-environment entry.
export function environmentVariable(
  name: String,
  value: String,
): Result<EnvironmentVariable, SystemError> {
  return if (name == "" || string.contains(of: name, substring: "=") || hasNul(value: name) == 1) {
    produce invalidProcessInput(
      operation: "process.environmentVariable",
      subject: name,
      message: "environment name must be non-empty and contain neither NUL nor '='",
    )
  } else if (hasNul(value: value) == 1) {
    produce invalidProcessInput(
      operation: "process.environmentVariable",
      subject: name,
      message: "environment value must contain no NUL",
    )
  } else {
    produce Ok(EnvironmentVariable(name: name, value: value))
  }
}

function hasNul(value: String): Int {
  return if (string.contains(of: value, substring: string.fromCodePoint(of: 0))) {
    produce 1
  } else {
    produce 0
  }
}

function invalidProcessInput<T>(
  operation: String,
  subject: String,
  message: String,
): Result<T, SystemError> {
  return Err(SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: Some(subject),
    code: None,
    message: message,
  ))
}

/// The sole child-creation primitive. It never invokes a shell. All stream
/// handles in the request are consumed even when spawning fails.
export function spawn(request: =SpawnRequest): =SpawnStep {
  return spawnInUno(request: request)
}

/// Block for completion or check once without blocking. Completion reaps the
/// child; every nonterminal outcome returns the same linear authority.
export function wait(process: =Process, mode: WaitMode): =WaitStep {
  return match process {
    KernelManaged(=child, family) => match spawnKernel.wait(
      child: child,
      mode: match mode {
        BlockUntilExit => KernelBlockUntilExit,
        CheckWithoutBlocking => KernelCheckWithoutBlocking,
      },
    ) {
      KernelStillRunning(=child) => StillRunning(process: KernelManaged(
        child: child,
        family: family,
      )),
      KernelFinished(status) => Finished(status: match status {
        KernelExited(code) => Exited(code: code),
        KernelSignaled(signal) => Signaled(signal: signal),
      }),
      KernelWaitFailed(=child, code) => WaitFailed(
        process: KernelManaged(child: child, family: family),
        error: hostError(operation: "process.wait", code: code),
      ),
    },
    ManagedChild(identity) => waitHost(
      identity: identity,
      processGroup: false,
      mode: mode,
    ),
    ManagedGroup(identity) => waitHost(
      identity: identity,
      processGroup: true,
      mode: mode,
    ),
  }
}

/// Signal the child or, for ManagedGroup, the complete isolated group.
export function signal(process: =Process, signal: PortableSignal): =ControlStep {
  return match process {
    KernelManaged(=child, family) => match spawnKernel.signal(
      child: child,
      processGroup: match family {
        ChildProcess => false,
        NewProcessGroup => true,
      },
      signal: match signal {
        Interrupt => KernelInterrupt,
        RequestTermination => KernelRequestTermination,
        ForceTermination => KernelForceTermination,
      },
    ) {
      KernelControlAccepted(=child) => ControlAccepted(process: KernelManaged(
        child: child,
        family: family,
      )),
      KernelControlFailed(=child, code) => ControlFailed(
        process: KernelManaged(child: child, family: family),
        error: hostError(operation: "process.signal", code: code),
      ),
    },
    ManagedChild(identity) => signalHost(
      identity: identity,
      processGroup: false,
      signal: signal,
    ),
    ManagedGroup(identity) => signalHost(
      identity: identity,
      processGroup: true,
      signal: signal,
    ),
  }
}

function hostWait(
  identity: ProcessIdentity,
  blocking: Bool,
): Result<HostWaitStatus, HostWaitError> {
  let =status = makeWaitStatus()
  let result = rawWaitPid(
    identity: identity,
    status: *status,
    options: if (blocking) {
      produce HostInt(value: 0)
    } else {
      produce noHangWait
    },
  )
  let code = hostErrno.value
  if (result == invalidWaitIdentity) {
    releaseWaitStatus(of: status)
    return Err(HostWaitError(code: code))
  }
  if (result == noWaitIdentity) {
    releaseWaitStatus(of: status)
    return Ok(HostWaitStatus(state: hostProcessRunning, value: 0))
  }
  let encoded = waitStatusU32(value: waitStatusValue(of: *status).value)
  releaseWaitStatus(of: status)
  let terminalSignal = u32.toInt(of: u32.bitAnd(
    left: encoded,
    right: waitStatusU32(value: waitSignalMask),
  ))
  if (terminalSignal == 0) {
    let exitCode = u32.toInt(of: u32.bitAnd(
      left: u32.logicalShiftRight(of: encoded, by: waitExitCodeShift),
      right: waitStatusU32(value: waitExitCodeMask),
    ))
    return Ok(HostWaitStatus(state: hostProcessExited, value: exitCode))
  }
  return Ok(HostWaitStatus(
    state: hostProcessSignaled,
    value: if (terminalSignal == waitStoppedSignal) {
      produce 0
    } else {
      produce terminalSignal
    },
  ))
}

function waitStatusU32(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(bits) => bits,
    Err(_) => panic("process.wait: host returned an invalid wait status"),
  }
}

function waitHost(
  identity: ProcessIdentity,
  processGroup: Bool,
  mode: WaitMode,
): =WaitStep {
  let blocking = match mode {
    BlockUntilExit => true,
    CheckWithoutBlocking => false,
  }
  return match hostWait(identity: identity, blocking: blocking) {
    Err(HostWaitError(code)) => WaitFailed(
      process: processFromHost(identity: identity, processGroup: processGroup),
      error: hostError(operation: "process.wait", code: code),
    ),
    Ok(status) => if (status.state == hostProcessRunning) {
      produce StillRunning(
        process: processFromHost(identity: identity, processGroup: processGroup),
      )
    } else if (status.state == hostProcessExited) {
      produce Finished(status: Exited(code: status.value))
    } else if (status.state == hostProcessSignaled) {
      produce Finished(status: Signaled(signal: status.value))
    } else {
      produce panic("process.wait: host returned an invalid process state")
    },
  }
}

function signalHost(
  identity: ProcessIdentity,
  processGroup: Bool,
  signal: PortableSignal,
): =ControlStep {
  let signalNumber = match signal {
    Interrupt => hostInterrupt,
    RequestTermination => hostRequestTermination,
    ForceTermination => hostForceTermination,
  }
  let status = if (processGroup) {
    produce hostSignalGroup(
      identity: identity,
      signalNumber: signalNumber,
    ).value
  } else {
    produce hostSignalChild(
      identity: identity,
      signalNumber: signalNumber,
    ).value
  }
  let code = hostErrno.value
  return if (status == 0) {
    produce ControlAccepted(
      process: processFromHost(identity: identity, processGroup: processGroup),
    )
  } else {
    produce ControlFailed(
      process: processFromHost(identity: identity, processGroup: processGroup),
      error: hostError(operation: "process.signal", code: code),
    )
  }
}

function processFromHost(
  identity: ProcessIdentity,
  processGroup: Bool,
): =Process {
  return if (processGroup) {
    produce ManagedGroup(pid: identity)
  } else {
    produce ManagedChild(pid: identity)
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

/// Copy the observational host identifier. It conveys no signaling authority.
export function processIdValue(id: ProcessId): Int {
  let ProcessId(value) = id
  return value
}

function waitForRunStatus(process: =Process): =RunStatusStep {
  return match wait(process: process, mode: BlockUntilExit) {
    Finished(status) => RunStatusFinished(status: status),
    StillRunning(=next) => RunStatusWaitFailed(
      process: next,
      error: SystemError(
        kind: Other,
        operation: "process.runInherited.wait",
        subject: None,
        code: None,
        message: "blocking wait returned a still-running child",
      ),
    ),
    WaitFailed(=next, error) => RunStatusWaitFailed(process: next, error: error),
  }
}

function waitForRunStatusWithCleanup(
  process: =Process,
  cleanupErrors: List<SystemError>,
): =RunStatusStep {
  return match wait(process: process, mode: BlockUntilExit) {
    Finished(status) => RunStatusFinishedWithCleanupErrors(
      status: status,
      errors: cleanupErrors,
    ),
    StillRunning(=next) => RunStatusWaitFailedWithCleanupErrors(
      process: next,
      error: SystemError(
        kind: Other,
        operation: "process.runInherited.wait",
        subject: None,
        code: None,
        message: "blocking wait returned a still-running child",
      ),
      cleanupErrors: cleanupErrors,
    ),
    WaitFailed(=next, error) => RunStatusWaitFailedWithCleanupErrors(
      process: next,
      error: error,
      cleanupErrors: cleanupErrors,
    ),
  }
}

/// Run with the parent's three standard streams. This convenience is pure Uno
/// over `spawn` and `wait`; a wait failure returns the still-owned process.
export function runInherited(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  family: ProcessFamily,
): Result<=RunStatusStep, SystemError> {
  let =request = SpawnRequest(
    command: command,
    environment: environment,
    workingDirectory: workingDirectory,
    standardIo: StandardIo(
      stdin: InheritInput,
      stdout: InheritOutput,
      stderr: InheritOutput,
    ),
    family: family,
  )
  return match spawn(request: request) {
    SpawnRejected(error) => Err(error),
    SpawnSucceeded(=spawned) => {
      let Spawned(process: =child, id: _) = spawned
      produce Ok(waitForRunStatus(process: child))
    },
    SpawnSucceededWithCleanupErrors(=spawned, errors) => {
      let Spawned(process: =child, id: _) = spawned
      produce Ok(waitForRunStatusWithCleanup(
        process: child,
        cleanupErrors: errors,
      ))
    },
  }
}

function closeChildInputPipe(pipe: =ChildInputPipe): Int {
  let ChildInputPipe(parent: =parent, child: =child) = pipe
  let _ = streamModule.close(stream: parent)
  let _ = streamModule.closeChildRead(stream: child)
  return 0
}

function closeChildOutputPipe(pipe: =ChildOutputPipe): Int {
  let ChildOutputPipe(parent: =parent, child: =child) = pipe
  let _ = streamModule.close(stream: parent)
  let _ = streamModule.closeChildWrite(stream: child)
  return 0
}

/// Create the conventional three-pipe interactive shape. More specialized
/// redirection and pipelines should construct streams and call `spawn`
/// directly so ownership remains visible at the call site.
export function spawnInteractive(
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  family: ProcessFamily,
): =InteractiveSpawnStep {
  return match streamModule.childInputPipe(unused: 0) {
    Err(error) => InteractiveSpawnRejected(error: error),
    Ok(=stdinPipe) => match streamModule.childOutputPipe(unused: 0) {
      Err(error) => {
        let _ = closeChildInputPipe(pipe: stdinPipe)
        produce InteractiveSpawnRejected(error: error)
      },
      Ok(=stdoutPipe) => match streamModule.childOutputPipe(unused: 0) {
        Err(error) => {
          let _ = closeChildInputPipe(pipe: stdinPipe)
          let _ = closeChildOutputPipe(pipe: stdoutPipe)
          produce InteractiveSpawnRejected(error: error)
        },
        Ok(=stderrPipe) => {
          let ChildInputPipe(parent: =parentStdin, child: =childStdin) = stdinPipe
          let ChildOutputPipe(parent: =parentStdout, child: =childStdout) = stdoutPipe
          let ChildOutputPipe(parent: =parentStderr, child: =childStderr) = stderrPipe
          let =request = SpawnRequest(
            command: command,
            environment: environment,
            workingDirectory: workingDirectory,
            standardIo: StandardIo(
              stdin: ReadFrom(stream: childStdin),
              stdout: WriteTo(stream: childStdout),
              stderr: WriteTo(stream: childStderr),
            ),
            family: family,
          )
          produce match spawn(request: request) {
            SpawnRejected(error) => {
              let _ = streamModule.close(stream: parentStdin)
              let _ = streamModule.close(stream: parentStdout)
              let _ = streamModule.close(stream: parentStderr)
              produce InteractiveSpawnRejected(error: error)
            },
            SpawnSucceeded(=spawned) => {
              let Spawned(process: =child, id: id) = spawned
              produce InteractiveSpawned(process: InteractiveProcess(
                process: child,
                id: id,
                stdin: parentStdin,
                stdout: parentStdout,
                stderr: parentStderr,
              ))
            },
            SpawnSucceededWithCleanupErrors(=spawned, errors) => {
              let Spawned(process: =child, id: id) = spawned
              produce InteractiveSpawnedWithCleanupErrors(
                process: InteractiveProcess(
                  process: child,
                  id: id,
                  stdin: parentStdin,
                  stdout: parentStdout,
                  stderr: parentStderr,
                ),
                errors: errors,
              )
            },
          }
        },
      },
    },
  }
}

function cleanupProcess(
  process: =Process,
  errors: List<SystemError>,
): =ProcessCleanupStep {
  let =controlled = match signal(
    process: process,
    signal: ForceTermination,
  ) {
    ControlAccepted(=next) => OwnedCleanupErrors(
      process: next,
      errors: errors,
    ),
    ControlFailed(=next, error) => OwnedCleanupErrors(
      process: next,
      // ESRCH is the expected race where the child exits between the limit
      // decision and SIGKILL. The following wait still proves and consumes
      // terminal process authority; every other signal failure is retained.
      errors: match error.code {
        Some(code) => if (code == hostNoSuchProcess.value) {
          produce errors
        } else {
          produce list.prepend(item: error, onto: errors)
        },
        None => list.prepend(item: error, onto: errors),
      },
    ),
  }
  let OwnedCleanupErrors(=next, nextErrors) = controlled
  return finishProcessCleanupWait(process: next, errors: nextErrors)
}

/// Terminal policy for compatibility callers whose ordinary return type
/// cannot propagate linear cleanup authority. Make one additional finite
/// terminate and perform one bounded reap attempt, print the complete context,
/// and terminate
/// this program rather than dropping a live child or retrying forever.
export function abortAfterCleanupFailure(
  process: =Process,
  errors: List<SystemError>,
  operation: String,
): Never {
  let OwnedProcessObservation(=owned, id) = observeOwnedProcess(process: process)
  io.eprint(
    message: operation + " failed for pid " + int.toString(of: id)
      + "; original cleanup errors: " + inspect(errors),
  )
  return match cleanupProcess(process: owned, errors: errors) {
    ProcessCleanupCompleted(allErrors) => {
      io.eprint(
        message: operation + " final cleanup completed for pid "
          + int.toString(of: id) + "; all errors: " + inspect(allErrors),
      )
      produce hostAbort()
    },
    ProcessCleanupFailed(=remaining, allErrors) => abortUnreleasedProcess(
      process: remaining,
      operation: operation,
      id: id,
      errors: allErrors,
    ),
  }
}

function observeOwnedProcess(process: =Process): =OwnedProcessObservation {
  return match process {
    ManagedChild(identity) => OwnedProcessObservation(
      process: ManagedChild(pid: identity),
      id: observedIdentityValue(identity: identity),
    ),
    ManagedGroup(identity) => OwnedProcessObservation(
      process: ManagedGroup(pid: identity),
      id: observedIdentityValue(identity: identity),
    ),
    KernelManaged(=child, family) => {
      let KernelChildObservation(=remaining, id) = spawnKernel.observeChild(
        child: child,
      )
      produce OwnedProcessObservation(
        process: KernelManaged(child: remaining, family: family),
        id: id,
      )
    },
  }
}

function observedIdentityValue(identity: ProcessIdentity): Int {
  let =storage = makeProcessIdObservation()
  setObservedProcessIdentity(of: *storage, to: identity)
  let value = observedProcessIdentityValue(of: *storage).value
  releaseProcessIdObservation(of: storage)
  return value
}

function abortUnreleasedProcess(
  process: =Process,
  operation: String,
  id: Int,
  errors: List<SystemError>,
): Never {
  io.eprint(
    message: "fatal process cleanup failure in " + operation + " for pid "
      + int.toString(of: id) + "; process termination transfers remaining "
      + "orphan responsibility to the operating system; all errors: "
      + inspect(errors),
  )
  return match process {
    ManagedChild(_) => hostAbort(),
    ManagedGroup(_) => hostAbort(),
    KernelManaged(=child, _) => hostAbort(),
  }
}

function finishProcessCleanupWait(
  process: =Process,
  errors: List<SystemError>,
): =ProcessCleanupStep {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(error) => ProcessCleanupFailed(
      process: process,
      errors: list.prepend(item: error, onto: errors),
    ),
    Ok(started) => match started + processCleanupWaitMilliseconds {
      Err(_) => ProcessCleanupFailed(
        process: process,
        errors: list.prepend(
          item: SystemError(
            kind: ResourceLimit,
            operation: "process.cleanup",
            subject: None,
            code: None,
            message: "cleanup wait deadline exceeds Uno Int",
          ),
          onto: errors,
        ),
      ),
      Ok(deadline) => finishProcessCleanupUntil(
        process: process,
        errors: errors,
        deadline: deadline,
      ),
    },
  }
}

function finishProcessCleanupUntil(
  process: =Process,
  errors: List<SystemError>,
  deadline: Int,
): =ProcessCleanupStep {
  return match wait(process: process, mode: CheckWithoutBlocking) {
    Finished(_) => ProcessCleanupCompleted(errors: errors),
    StillRunning(=next) => match clock.monotonicMilliseconds(unused: 0) {
      Err(error) => ProcessCleanupFailed(
        process: next,
        errors: list.prepend(item: error, onto: errors),
      ),
      Ok(now) => if (now >= deadline) {
        produce ProcessCleanupFailed(
          process: next,
          errors: list.prepend(
            item: SystemError(
              kind: Other,
              operation: "process.cleanup",
              subject: None,
              code: None,
              message: "child remained live after the 1000ms cleanup wait",
            ),
            onto: errors,
          ),
        )
      } else {
        let remaining = match deadline - now {
          Ok(value) => value,
          Err(_) => 0,
        }
        let pause = if (remaining < processCleanupPollMilliseconds) {
          produce remaining
        } else {
          produce processCleanupPollMilliseconds
        }
        produce match clock.sleepMilliseconds(milliseconds: pause) {
          Err(error) => ProcessCleanupFailed(
            process: next,
            errors: list.prepend(item: error, onto: errors),
          ),
          Ok(_) => finishProcessCleanupUntil(
            process: next,
            errors: errors,
            deadline: deadline,
          ),
        }
      },
    },
    WaitFailed(=next, error) => ProcessCleanupFailed(
      process: next,
      errors: list.prepend(item: error, onto: errors),
    ),
  }
}

function closeReadRegistration(
  reactor: =Reactor,
  channel: ReadChannel,
  errors: List<SystemError>,
): =ReactiveCloseStep {
  return match net.closeReadChannel(reactor: reactor, channel: channel) {
    RegistrationClosed(=next) => ReactiveCloseStep(
      reactor: next,
      errors: errors,
    ),
    RegistrationCloseFailed(=next, error) => ReactiveCloseStep(
      reactor: next,
      errors: list.prepend(item: error, onto: errors),
    ),
  }
}

function finishReactiveCleanup(
  reactor: =Reactor,
  process: =Process,
  errors: List<SystemError>,
): =ReactiveSpawnStep {
  return match cleanupProcess(process: process, errors: errors) {
    ProcessCleanupCompleted(allErrors) => ReactiveSpawnFailed(
      reactor: reactor,
      error: SystemError(
        kind: Other,
        operation: "process.spawnReactive.cleanup",
        subject: None,
        code: None,
        message: "reactive spawn failed and cleanup completed: " + inspect(allErrors),
      ),
    ),
    ProcessCleanupFailed(=remaining, allErrors) => ReactiveSpawnCleanupFailed(
      reactor: reactor,
      process: remaining,
      errors: allErrors,
    ),
  }
}

function reactiveAdoptInput(
  reactor: =Reactor,
  process: =Process,
  id: ProcessId,
  stdin: =WriteStream,
  stdout: ReadChannel,
  stderr: ReadChannel,
): =ReactiveSpawnStep {
  return match net.adoptWrite(reactor: reactor, stream: stdin) {
    WriteChannelAdopted(=next, input) => ReactiveSpawned(
      reactor: next,
      process: ReactiveProcess(
        process: process,
        id: id,
        stdin: input,
        stdout: stdout,
        stderr: stderr,
      ),
    ),
    WriteChannelAdoptFailed(=next, =remaining, error) => {
      let closeErrors = closeWriteStream(childStream: remaining, errors: [error])
      let ReactiveCloseStep(=afterStdout, stdoutErrors) = closeReadRegistration(
        reactor: next,
        channel: stdout,
        errors: closeErrors,
      )
      let ReactiveCloseStep(=afterStderr, allErrors) = closeReadRegistration(
        reactor: afterStdout,
        channel: stderr,
        errors: stdoutErrors,
      )
      produce finishReactiveCleanup(
        reactor: afterStderr,
        process: process,
        errors: allErrors,
      )
    },
  }
}

function reactiveAdoptStderr(
  reactor: =Reactor,
  process: =Process,
  id: ProcessId,
  stdin: =WriteStream,
  stdout: ReadChannel,
  stderr: =ReadStream,
): =ReactiveSpawnStep {
  return match net.adoptRead(reactor: reactor, stream: stderr) {
    ReadChannelAdopted(=next, errorOutput) => reactiveAdoptInput(
      reactor: next,
      process: process,
      id: id,
      stdin: stdin,
      stdout: stdout,
      stderr: errorOutput,
    ),
    ReadChannelAdoptFailed(=next, =remaining, error) => {
      let readErrors = closeReadStream(childStream: remaining, errors: [error])
      let streamErrors = closeWriteStream(childStream: stdin, errors: readErrors)
      let ReactiveCloseStep(=afterStdout, allErrors) = closeReadRegistration(
        reactor: next,
        channel: stdout,
        errors: streamErrors,
      )
      produce finishReactiveCleanup(
        reactor: afterStdout,
        process: process,
        errors: allErrors,
      )
    },
  }
}

function reactiveAdoptStdout(
  reactor: =Reactor,
  process: =Process,
  id: ProcessId,
  stdin: =WriteStream,
  stdout: =ReadStream,
  stderr: =ReadStream,
): =ReactiveSpawnStep {
  return match net.adoptRead(reactor: reactor, stream: stdout) {
    ReadChannelAdopted(=next, output) => reactiveAdoptStderr(
      reactor: next,
      process: process,
      id: id,
      stdin: stdin,
      stdout: output,
      stderr: stderr,
    ),
    ReadChannelAdoptFailed(=next, =remaining, error) => {
      let stdoutErrors = closeReadStream(childStream: remaining, errors: [error])
      let stderrErrors = closeReadStream(childStream: stderr, errors: stdoutErrors)
      let allErrors = closeWriteStream(childStream: stdin, errors: stderrErrors)
      produce finishReactiveCleanup(
        reactor: next,
        process: process,
        errors: allErrors,
      )
    },
  }
}

/// Spawn a conventional three-pipe child and atomically transfer all parent
/// endpoints into the reactor. Every partial failure closes acquired channels,
/// closes remaining streams, and terminates/reaps the child before returning.
export function spawnReactive(
  reactor: =Reactor,
  command: Command,
  environment: Environment,
  workingDirectory: WorkingDirectory,
  family: ProcessFamily,
): =ReactiveSpawnStep {
  return match spawnInteractive(
    command: command,
    environment: environment,
    workingDirectory: workingDirectory,
    family: family,
  ) {
    InteractiveSpawnRejected(error) => ReactiveSpawnFailed(
      reactor: reactor,
      error: error,
    ),
    InteractiveSpawned(=interactive) => {
      let InteractiveProcess(
        process: =child,
        id: id,
        stdin: =stdin,
        stdout: =stdout,
        stderr: =stderr,
      ) = interactive
      produce reactiveAdoptStdout(
        reactor: reactor,
        process: child,
        id: id,
        stdin: stdin,
        stdout: stdout,
        stderr: stderr,
      )
    },
    InteractiveSpawnedWithCleanupErrors(=interactive, errors) => {
      let InteractiveProcess(
        process: =child,
        id: _,
        stdin: =stdin,
        stdout: =stdout,
        stderr: =stderr,
      ) = interactive
      let afterInput = closeWriteStream(childStream: stdin, errors: errors)
      let afterOutput = closeReadStream(childStream: stdout, errors: afterInput)
      let afterError = closeReadStream(childStream: stderr, errors: afterOutput)
      produce finishReactiveCleanup(
        reactor: reactor,
        process: child,
        errors: afterError,
      )
    },
  }
}

function closeWriteStream(
  childStream: =WriteStream,
  errors: List<SystemError>,
): List<SystemError> {
  return match streamModule.close(stream: childStream) {
    StreamClosed => errors,
    StreamCloseFailed(error) => list.prepend(item: error, onto: errors),
  }
}

function closeReadStream(
  childStream: =ReadStream,
  errors: List<SystemError>,
): List<SystemError> {
  return match streamModule.close(stream: childStream) {
    StreamClosed => errors,
    StreamCloseFailed(error) => list.prepend(item: error, onto: errors),
  }
}

/// Terminate the process with the given exit code. Does not return.
export function exit(code: Int): Never {
  return hostExit(code: HostExitCode(value: code))
}

/// Terminate abnormally after writing the explicit reason to stderr.
export function abort(reason: String): Never {
  io.eprint(message: "uno process abort: " + reason)
  return hostAbort()
}

/// Spawn `cmd` with `args`, capture stdout/stderr, wait for exit.
export function runLegacy(cmd: String, args: List<String>): Result<=RunResult, IoError> {
  return legacyRun(cmd: cmd, args: args, input: bytes.empty)
}

/// Spawn `cmd` with `args`, provide all of `input` on stdin, capture both
/// output streams, and wait for exit. Input/output storage is file-backed so
/// a child cannot deadlock by filling a pipe while its parent is writing.
export function runWithInputLegacy(
  cmd: String,
  args: List<String>,
  input: String,
): Result<=RunResult, IoError> {
  return legacyRun(cmd: cmd, args: args, input: bytes.fromUtf8(of: input))
}

/// Spawn with inherited stdin/stdout/stderr (shebang / `uno run` child programs).
export function runInheritLegacy(cmd: String, args: List<String>): Result<=RunResult, IoError> {
  return match legacyCommand(program: cmd, arguments: args) {
    Err(error) => Err(IoError(message: error.message)),
    Ok(command) => match runInherited(
      command: command,
      environment: InheritEnvironment,
      workingDirectory: InheritWorkingDirectory,
      family: ChildProcess,
    ) {
      Err(error) => Err(IoError(message: error.message)),
      Ok(=step) => legacyInheritedResult(step: step),
    },
  }
}

function legacyRun(
  cmd: String,
  args: List<String>,
  input: Bytes,
): Result<=RunResult, IoError> {
  return match legacyCommand(program: cmd, arguments: args) {
    Err(error) => Err(IoError(message: error.message)),
    Ok(command) => match run(request: RunRequest(
      command: command,
      environment: InheritEnvironment,
      workingDirectory: InheritWorkingDirectory,
      input: RunInput(bytes: input),
      timeout: RunTimeout(milliseconds: 86400000),
      stdoutLimit: OutputLimit(bytes: 67108864),
      stderrLimit: OutputLimit(bytes: 67108864),
    )) {
      Err(error) => Err(IoError(message: error.message)),
      Ok(Completed(Capture(status, stdout, stderr))) => legacyCapturedResult(
        status: status,
        stdout: stdout,
        stderr: stderr,
      ),
      Ok(CompletedWithCleanupErrors(Capture(status, stdout, stderr), errors)) => match legacyCapturedResult(
        status: status,
        stdout: stdout,
        stderr: stderr,
      ) {
        Err(error) => Err(error),
        Ok(RunResult(exitCode, output, errorOutput)) => Err(IoError(
          message: "process completed but cleanup failed: " + inspect(errors)
            + "; exit=" + int.toString(of: exitCode)
            + "; stdout=" + output
            + "; stderr=" + errorOutput,
        )),
        Ok(LegacyCleanupFailed(=process, errors)) => Ok(LegacyCleanupFailed(
          process: process,
          errors: errors,
        )),
      },
      Ok(LimitExceeded(limit, _, _)) => Err(IoError(
        message: "legacy process compatibility limit exceeded: " + match limit {
          TimeLimitExceeded => "time",
          StdoutLimitExceeded => "stdout",
          StderrLimitExceeded => "stderr",
        },
      )),
      Ok(LimitExceededWithCleanupErrors(limit, _, _, errors)) => Err(IoError(
        message: "legacy process compatibility limit exceeded with cleanup errors: "
          + match limit {
            TimeLimitExceeded => "time",
            StdoutLimitExceeded => "stdout",
            StderrLimitExceeded => "stderr",
          }
          + "; cleanup: " + inspect(errors),
      )),
      Ok(BoundedCleanupFailed(=process, errors)) => Ok(LegacyCleanupFailed(
        process: process,
        errors: errors,
      )),
    },
  }
}

function legacyCapturedResult(
  status: ExitStatus,
  stdout: Bytes,
  stderr: Bytes,
): Result<=RunResult, IoError> {
  return match [bytes.toUtf8(of: stdout), bytes.toUtf8(of: stderr)] {
    [Some(output), Some(errorOutput)] => Ok(RunResult(
      exitCode: legacyExitCode(status: status),
      stdout: output,
      stderr: errorOutput,
    )),
    _ => Err(IoError(message: "captured process output is not valid UTF-8")),
  }
}

function legacyInheritedResult(step: =RunStatusStep): Result<=RunResult, IoError> {
  return match step {
    RunStatusFinished(status) => Ok(RunResult(
      exitCode: legacyExitCode(status: status),
      stdout: "",
      stderr: "",
    )),
    RunStatusWaitFailed(=process, error) => {
      produce match cleanupProcess(process: process, errors: [error]) {
        ProcessCleanupCompleted(errors) => Err(IoError(
          message: "inherited process wait failed; cleanup: " + inspect(errors),
        )),
        ProcessCleanupFailed(=remaining, errors) => Ok(LegacyCleanupFailed(
          process: remaining,
          errors: errors,
        )),
      }
    },
    RunStatusFinishedWithCleanupErrors(status, errors) => Err(IoError(
      message: "inherited process finished with cleanup errors: "
        + inspect(errors) + "; status: " + inspect(status),
    )),
    RunStatusWaitFailedWithCleanupErrors(=process, error, cleanupErrors) => match cleanupProcess(
      process: process,
      errors: list.prepend(item: error, onto: cleanupErrors),
    ) {
      ProcessCleanupCompleted(errors) => Err(IoError(
        message: "inherited process wait failed; cleanup: " + inspect(errors),
      )),
      ProcessCleanupFailed(=remaining, errors) => Ok(LegacyCleanupFailed(
        process: remaining,
        errors: errors,
      )),
    },
  }
}

function legacyExitCode(status: ExitStatus): Int {
  return match status {
    Exited(code) => code,
    Signaled(signal) => match 128 + signal {
      Ok(code) => code,
      Err(_) => 1,
    },
  }
}

function legacyCommand(
  program: String,
  arguments: List<String>,
): Result<Command, SystemError> {
  let resolved = if (string.contains(of: program, substring: "/")) {
    produce match path.fromString(value: program) {
      Err(error) => Err(error),
      Ok(executablePath) => Ok(Executable(path: executablePath)),
    }
  } else {
    produce searchPath(name: program)
  }
  return match resolved {
    Err(error) => Err(error),
    Ok(executableProgram) => match legacyArguments(rest: arguments, acc: []) {
      Err(error) => Err(error),
      Ok(validated) => Ok(Command(
        program: executableProgram,
        arguments: list.reverse(of: validated),
      )),
    },
  }
}

function legacyArguments(
  rest: List<String>,
  acc: List<Argument>,
): Result<List<Argument>, SystemError> {
  return match rest {
    [] => Ok(acc),
    [value, ...remaining] => match argument(value: value) {
      Err(error) => Err(error),
      Ok(validated) => legacyArguments(
        rest: remaining,
        acc: list.prepend(item: validated, onto: acc),
      ),
    },
  }
}
