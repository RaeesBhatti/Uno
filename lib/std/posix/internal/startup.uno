// posix:internal/startup — the executable's one managed Uno thread.
//
// The pthread objects and callback context are Uno-owned fixed storage. The
// compiler supplies only two executable-specific leaves: the address of the
// one generated C-ABI trampoline and the call to the selected program entry.
// Thread lifecycle, stack policy, ownership, and every error decision are Uno.

import "uno:int" as int
import "posix:env" as env
import "posix:internal/signal_policy" as signalPolicy
import {
  ManagedIoEstablished,
  ManagedIoFailed,
} from "posix:internal/signal_policy"

extern "<stdint.h>" for posix {}
extern "<stddef.h>" for posix {}

extern "<stdlib.h>" for posix {
  type "int" as HostExitCode(value: Int)
  function "_Exit" as terminateProcess(code: HostExitCode): Never
}

extern "<unistd.h>" for posix {
  type "int" as RawDescriptor(value: Int)
  constant "STDERR_FILENO" as standardError: RawDescriptor
}

extern "<stdio.h>" for posix {
  type "int" as CInt(value: Int)

  // This is deliberately a raw reporting leaf. In particular, a failed join
  // leaves the program thread's liveness unknown, so the parent must not run
  // allocating Uno formatting code before terminating the process.
  variadic function "dprintf" as reportStatus(
    descriptor: RawDescriptor,
    format: *String,
    operation: *String,
    code: CInt,
  ): CInt

  variadic function "dprintf" as reportInvalidStack(
    descriptor: RawDescriptor,
    format: *String,
    configured: *String,
  ): CInt
}

extern "<pthread.h>" for posix {
  type "size_t" as HostSize(value: Int)
  export type "void *" as VoidPointer
  type "const pthread_attr_t *" as AttributesView
  type "pthread_t" as ThreadIdentity
  type "void **" as ThreadOutputPointer

  constant "NULL" as nullPointer: VoidPointer
  constant "NULL" as noThreadOutput: ThreadOutputPointer

  function type "void *(*)(void *)" as MainThreadCallback {
    call as callMainThread(
      callback: MainThreadCallback,
      context: VoidPointer,
    ): VoidPointer
  }

  mutable view "struct uno_program_context *" as ProgramContextView {
    interpret as programContextView(of: VoidPointer): ProgramContextView
    set "exit_code" as storeProgramExitCode(
      of: ProgramContextView,
      to: CInt,
    ): void
  }

  storage "struct uno_program_context" as =ProgramContextStorage {
    layout {
      "exit_code": CInt,
    }
    zeroed as makeProgramContext(): =ProgramContextStorage
    address as programContextAddress(of: *ProgramContextStorage): VoidPointer
    set "exit_code" as initializeProgramExitCode(
      of: *ProgramContextStorage,
      to: CInt,
    ): void
    get "exit_code" as completedProgramExitCode(
      of: *ProgramContextStorage,
    ): CInt
    end as endProgramContext(of: =ProgramContextStorage): void
  }

  storage "pthread_attr_t" as =AttributesStorage {
    zeroed as makeAttributesStorage(): =AttributesStorage
    address as attributesView(of: *AttributesStorage): AttributesView
    end as endAttributesStorage(of: =AttributesStorage): void
  }

  storage "pthread_t" as =ThreadStorage {
    zeroed as makeThreadStorage(): =ThreadStorage
    get value as createdThread(of: *ThreadStorage): ThreadIdentity
    end as endThreadStorage(of: =ThreadStorage): void
  }

  function "pthread_attr_init" as initializeAttributes(
    attributes: *AttributesStorage,
  ): CInt
  function "pthread_attr_setstacksize" as setStackSize(
    attributes: *AttributesStorage,
    bytes: HostSize,
  ): CInt
  function "pthread_attr_destroy" as destroyAttributes(
    attributes: *AttributesStorage,
  ): CInt
  function "pthread_create" as createThread(
    thread: *ThreadStorage,
    attributes: AttributesView,
    start: MainThreadCallback,
    context: VoidPointer,
  ): CInt
  function "pthread_join" as joinThread(
    thread: ThreadIdentity,
    output: ThreadOutputPointer,
  ): CInt
}

// These are executable-specialized compiler leaves, not a general managed
// callback facility. `programMainThreadCallback` is the address of exactly the
// generated `void *(*)(void *)` trampoline. `programExitCode` directly invokes
// the selected Uno entry and consumes/normalizes its allowed main result.
extern "rt:compiler/startup" {
  function mainThreadCallback as programMainThreadCallback(
    unused: Int,
  ): MainThreadCallback
  function programExitCode as programExitCode(unused: Int): Int
}

type =InitializedAttributes = InitializedAttributes(
  storage: =AttributesStorage,
)

// A successful pthread_create transfers the context's asynchronous borrow
// into this sole owner. No source operation can observe or release the context
// until pthread_join has established completion.
type =RunningProgram = RunningProgram(
  thread: ThreadIdentity,
  context: =ProgramContextStorage,
  attributes: =InitializedAttributes,
)

function configuredStackSize(unused: Int): HostSize {
  if (unused != 0) {
    return panic("configuredStackSize unused must be 0")
  }
  return match env.get(name: "UNO_STACK_SIZE") {
    None => defaultStackSize(),
    Some(configured) => if (configured == "") {
      produce defaultStackSize()
    } else {
      produce match int.fromString(of: configured) {
        Ok(bytes) => if (bytes > 0) {
          produce HostSize(value: bytes)
        } else {
          produce invalidStackSize(configured: configured)
        },
        Err(_) => invalidStackSize(configured: configured),
      }
    },
  }
}

function defaultStackSize(): HostSize {
  return HostSize(value: 67108864)
}

/// Every caller terminates the process with its failure code next, so a report
/// that cannot be written has nowhere left to go.
function attemptReport(written: CInt): void {
  return match written.value >= 0 {
    true => void,
    false => void,
  }
}

function invalidStackSize(configured: String): Never {
  let format = "uno startup: invalid UNO_STACK_SIZE `%s` (expected positive integer)\n"
  attemptReport(written: reportInvalidStack(
    descriptor: standardError,
    format: *format,
    configured: *configured,
  ))
  return terminateProcess(code: HostExitCode(value: 70))
}

function fatalStatus(operation: String, code: CInt): Never {
  let format = "uno startup: %s failed with code %d\n"
  attemptReport(written: reportStatus(
    descriptor: standardError,
    format: *format,
    operation: *operation,
    code: code,
  ))
  return terminateProcess(code: HostExitCode(value: 70))
}

function fatalTwoStatuses(
  firstOperation: String,
  firstCode: CInt,
  secondOperation: String,
  secondCode: CInt,
): Never {
  let format = "uno startup: %s failed with code %d\n"
  attemptReport(written: reportStatus(
    descriptor: standardError,
    format: *format,
    operation: *firstOperation,
    code: firstCode,
  ))
  attemptReport(written: reportStatus(
    descriptor: standardError,
    format: *format,
    operation: *secondOperation,
    code: secondCode,
  ))
  return terminateProcess(code: HostExitCode(value: 70))
}

function destroyAfterFailure(
  storage: =AttributesStorage,
  failedOperation: String,
  failedCode: CInt,
): Never {
  let destroyed = destroyAttributes(attributes: *storage)
  endAttributesStorage(of: storage)
  return if (destroyed.value == 0) {
    produce fatalStatus(operation: failedOperation, code: failedCode)
  } else {
    produce fatalTwoStatuses(
      firstOperation: failedOperation,
      firstCode: failedCode,
      secondOperation: "pthread_attr_destroy",
      secondCode: destroyed,
    )
  }
}

// This is the only managed function entered by the generated pthread C-ABI
// trampoline. The context contains no UnoVal and no managed owner crosses the
// pthread boundary. pthread_join is the publication barrier for exit_code.
export function managedProgramThread(context: VoidPointer): VoidPointer {
  let exitCode = programExitCode(unused: 0)
  storeProgramExitCode(
    of: programContextView(of: context),
    to: CInt(value: exitCode),
  )
  return nullPointer
}

function runInitialized(
  attributes: =InitializedAttributes,
  stackSize: HostSize,
): Int {
  let InitializedAttributes(=attributeStorage) = attributes
  let configured = setStackSize(
    attributes: *attributeStorage,
    bytes: stackSize,
  )
  if (configured.value != 0) {
    return destroyAfterFailure(
      storage: attributeStorage,
      failedOperation: "pthread_attr_setstacksize",
      failedCode: configured,
    )
  }

  let =context = makeProgramContext()
  // A loud sentinel makes an accidentally non-writing callback fail closed.
  initializeProgramExitCode(
    of: *context,
    to: CInt(value: 70),
  )
  let =threadStorage = makeThreadStorage()
  let created = createThread(
    thread: *threadStorage,
    attributes: attributesView(of: *attributeStorage),
    start: programMainThreadCallback(unused: 0),
    context: programContextAddress(of: *context),
  )
  if (created.value != 0) {
    endThreadStorage(of: threadStorage)
    endProgramContext(of: context)
    return destroyAfterFailure(
      storage: attributeStorage,
      failedOperation: "pthread_create",
      failedCode: created,
    )
  }

  let identity = createdThread(of: *threadStorage)
  endThreadStorage(of: threadStorage)
  return finishRunningProgram(running: RunningProgram(
    thread: identity,
    context: context,
    attributes: InitializedAttributes(storage: attributeStorage),
  ))
}

function finishRunningProgram(running: =RunningProgram): Int {
  let RunningProgram(identity, =context, =attributes) = running
  let joined = joinThread(thread: identity, output: noThreadOutput)
  if (joined.value != 0) {
    // The callback may still access context. Keeping both linear owners live
    // until _Exit is the only truthful response; releasing either can UAF.
    let InitializedAttributes(=attributeStorage) = attributes
    return fatalJoinWithLiveOwners(
      context: context,
      attributes: attributeStorage,
      code: joined,
    )
  }

  let exitCode = completedProgramExitCode(of: *context).value
  endProgramContext(of: context)
  let InitializedAttributes(=attributeStorage) = attributes
  let destroyed = destroyAttributes(attributes: *attributeStorage)
  endAttributesStorage(of: attributeStorage)
  if (destroyed.value != 0) {
    return fatalStatus(
      operation: "pthread_attr_destroy",
      code: destroyed,
    )
  }
  return exitCode
}

function fatalJoinWithLiveOwners(
  context: =ProgramContextStorage,
  attributes: =AttributesStorage,
  code: CInt,
): Never {
  // Destructuring is intentionally absent: both authorities must remain live
  // while the worker liveness is unknown. A Never edge may end with live
  // linear authorities because _Exit terminates the process, not a scope.
  let format = "uno startup: %s failed with code %d\n"
  let operation = "pthread_join"
  attemptReport(written: reportStatus(
    descriptor: standardError,
    format: *format,
    operation: *operation,
    code: code,
  ))
  return terminateProcess(code: HostExitCode(value: 70))
}

// Only the compiler-generated native `main` calls this symbol.
export function run(unused: Int): Int {
  if (unused != 0) {
    return panic("startup.run unused must be 0")
  }
  // Install before validation/reporting and before any managed thread can
  // write a pipe, socket, or inherited stdio descriptor.
  match signalPolicy.establishManagedIo() {
    ManagedIoEstablished => void,
    ManagedIoFailed(code) => fatalStatus(
      operation: "signal(SIGPIPE, SIG_IGN)",
      code: CInt(value: code.value),
    ),
  }
  let stackSize = configuredStackSize(unused: 0)
  let =storage = makeAttributesStorage()
  let initialized = initializeAttributes(attributes: *storage)
  if (initialized.value != 0) {
    endAttributesStorage(of: storage)
    return fatalStatus(
      operation: "pthread_attr_init",
      code: initialized,
    )
  }
  return runInitialized(
    attributes: InitializedAttributes(storage: storage),
    stackSize: stackSize,
  )
}
