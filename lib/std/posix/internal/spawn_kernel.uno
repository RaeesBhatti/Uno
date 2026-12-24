// posix:internal/spawn_kernel — private caller-owned posix_spawn state.
//
// This module is the sole owner of host spawn storage. Other POSIX modules
// contribute validated values through linear transitions; they never receive
// a pointer to file-actions or attribute storage.

import { type RawDescriptor } from "posix:ffi/descriptor"
import {
  type CStringStorage,
  type HostInt,
  type HostSize,
} from "posix:ffi/memory"
import { type ProcessIdentity } from "posix:internal/process_identity"
import "uno:list" as list
import "uno:result" as resultLib
import "uno:string" as stringLib
import { type U32 } from "uno:u32"
import "uno:u32" as u32

// Darwin wait status layout. A future extern surface for function-like C
// macros can bind WIFEXITED/WEXITSTATUS directly and remove these constants.
let waitSignalMask: Int = 127
let waitStoppedSignal: Int = 127
let waitExitCodeMask: Int = 255
let waitExitCodeShift: Int = 8

extern "<errno.h>" for posix {
  constant "EINVAL" as invalidArgument: HostInt
  variable "errno" as hostErrno: HostInt
}

extern "<signal.h>" for posix {
  constant "SIGINT" as interruptSignal: HostInt
  constant "SIGTERM" as terminateSignal: HostInt
  constant "SIGKILL" as forceTerminateSignal: HostInt
  constant "SIGPIPE" as brokenPipeSignal: HostInt

  storage "sigset_t" as =DefaultSignalsStorage {
    zeroed as makeDefaultSignalsStorage(): =DefaultSignalsStorage
    end as releaseDefaultSignalsStorage(of: =DefaultSignalsStorage): void
  }

  function "sigemptyset" as rawEmptyDefaultSignals(
    signals: *DefaultSignalsStorage,
  ): HostInt
  function "sigaddset" as rawAddDefaultSignal(
    signals: *DefaultSignalsStorage,
    signal: HostInt,
  ): HostInt

  function "kill" as rawSignalChild(
    identity: ProcessIdentity,
    signal: HostInt,
  ): HostInt
  function "killpg" as rawSignalGroup(
    identity: ProcessIdentity,
    signal: HostInt,
  ): HostInt
}

extern "<fcntl.h>" for posix {
  constant "O_RDONLY" as readOnly: HostInt
  constant "O_WRONLY" as writeOnly: HostInt
  constant "O_RDWR" as readWrite: HostInt
  constant "F_DUPFD_CLOEXEC" as duplicateCloseOnExec: HostInt
  constant "3" as firstNonStandardDescriptor: HostInt
  constant "-1" as invalidDescriptor: RawDescriptor

  variadic function "fcntl" as rawDuplicateDescriptorAtLeast(
    descriptor: RawDescriptor,
    command: HostInt,
    minimum: HostInt,
  ): RawDescriptor
}

extern "<unistd.h>" for posix {
  type "long" as HostLong(value: Int)

  constant "STDIN_FILENO" as standardInputDescriptor: RawDescriptor
  constant "STDOUT_FILENO" as standardOutputDescriptor: RawDescriptor
  constant "STDERR_FILENO" as standardErrorDescriptor: RawDescriptor
  constant "_SC_ARG_MAX" as argumentLimitName: HostInt

  function "close" as rawCloseDescriptor(
    descriptor: RawDescriptor,
  ): HostInt
  function "dup" as rawDuplicateDescriptor(
    descriptor: RawDescriptor,
  ): RawDescriptor
  function "sysconf" as rawSystemConfiguration(
    name: HostInt,
  ): HostLong
}

extern "rt:posix/host" for posix {
  type "struct termios *" as NullTerminalSettings
  type "unsigned short" as HostUnsignedShort(value: Int)
  constant "NULL" as noTerminalSettings: NullTerminalSettings

  storage "int" as =TerminalMasterStorage {
    zeroed as makeTerminalMasterStorage(): =TerminalMasterStorage
    get value as terminalMasterValue(
      of: *TerminalMasterStorage,
    ): RawDescriptor
    end as releaseTerminalMasterStorage(
      of: =TerminalMasterStorage,
    ): void
  }

  storage "int" as =TerminalSlaveStorage {
    zeroed as makeTerminalSlaveStorage(): =TerminalSlaveStorage
    get value as terminalSlaveValue(
      of: *TerminalSlaveStorage,
    ): RawDescriptor
    end as releaseTerminalSlaveStorage(
      of: =TerminalSlaveStorage,
    ): void
  }

  storage "char[1024]" as =TerminalNameStorage {
    zeroed as makeTerminalNameStorage(): =TerminalNameStorage
    end as releaseTerminalNameStorage(
      of: =TerminalNameStorage,
    ): void
  }

  storage "struct winsize" as =TerminalWindowStorage {
    zeroed as makeTerminalWindowStorage(): =TerminalWindowStorage
    set "ws_col" as setTerminalColumns(
      of: *TerminalWindowStorage,
      to: HostUnsignedShort,
    ): void
    set "ws_row" as setTerminalRows(
      of: *TerminalWindowStorage,
      to: HostUnsignedShort,
    ): void
    end as releaseTerminalWindowStorage(
      of: =TerminalWindowStorage,
    ): void
  }

  function "openpty" as rawOpenTerminal(
    master: *TerminalMasterStorage,
    slave: *TerminalSlaveStorage,
    name: *TerminalNameStorage,
    settings: NullTerminalSettings,
    window: *TerminalWindowStorage,
  ): HostInt
}

extern "<stdlib.h>" for posix {
  constant "NULL" as nullCString: CStringStorage

  function "free" as rawFreeCString(
    storage: CStringStorage,
  ): void

  /// Non-owning pointer table. Its ordinary linear Uno wrapper separately
  /// retains every duplicated string owner until the synchronous spawn ends.
  storage "char *" array as =CStringArrayStorage {
    zeroed as makeCStringArray(
      capacity: Int,
    ): =CStringArrayStorage
    set index as setCStringArrayEntry(
      of: *CStringArrayStorage,
      index: Int,
      value: CStringStorage,
    ): void
    end as releaseCStringArray(
      of: =CStringArrayStorage,
    ): void
  }
}

extern "<string.h>" for posix {
  function "strdup" as rawDuplicateUnoString(
    value: *String,
  ): CStringStorage
  function "strdup" as rawDuplicateHostString(
    value: CStringStorage,
  ): CStringStorage
  function "strnlen" as rawBoundedCStringLength(
    value: CStringStorage,
    maximum: HostSize,
  ): HostSize
  function "strncmp" as rawCStringPrefixEqual(
    left: CStringStorage,
    right: *String,
    count: HostSize,
  ): HostInt
}

// The generated exact host adapter observes the live environment through
// the host's supported interface. The view is borrowed and read-only.
extern "rt:posix/host" for posix {
  view "char **" as EnvironmentView {
    get index as environmentEntry(
      of: EnvironmentView,
      index: Int,
    ): CStringStorage
  }

  constant "NULL" as nullEnvironment: EnvironmentView
  function "uno_host_environment" as rawEnvironment(): EnvironmentView
}

extern "<spawn.h>" for posix {
  type "mode_t" as HostMode(value: Int)
  type "short" as HostShort(value: Int)
  type "pid_t" as HostProcessId(value: Int)

  storage "posix_spawn_file_actions_t" as =FileActionsStorage {
    zeroed as makeFileActionsStorage(): =FileActionsStorage
    end as releaseFileActionsStorage(of: =FileActionsStorage): void
  }

  storage "posix_spawnattr_t" as =AttributesStorage {
    zeroed as makeAttributesStorage(): =AttributesStorage
    end as releaseAttributesStorage(of: =AttributesStorage): void
  }

  storage "short" as =AttributeFlagsStorage {
    zeroed as makeAttributeFlagsStorage(): =AttributeFlagsStorage
    get value as attributeFlagsValue(of: *AttributeFlagsStorage): HostShort
    end as releaseAttributeFlagsStorage(of: =AttributeFlagsStorage): void
  }

  storage "pid_t" as =ProcessIdentityStorage {
    zeroed as makeProcessIdentityStorage(): =ProcessIdentityStorage
    get value as processIdentityValue(
      of: *ProcessIdentityStorage,
    ): ProcessIdentity
    get value as processIdValue(
      of: *ProcessIdentityStorage,
    ): HostProcessId
    end as releaseProcessIdentityStorage(
      of: =ProcessIdentityStorage,
    ): void
  }

  function "posix_spawn_file_actions_init" as rawInitializeActions(
    actions: *FileActionsStorage,
  ): HostInt
  function "posix_spawn_file_actions_destroy" as rawDestroyActions(
    actions: *FileActionsStorage,
  ): HostInt
  function "posix_spawn_file_actions_adddup2" as rawAddDuplicate(
    actions: *FileActionsStorage,
    source: RawDescriptor,
    target: HostInt,
  ): HostInt
  function "posix_spawn_file_actions_addclose" as rawAddClose(
    actions: *FileActionsStorage,
    descriptor: RawDescriptor,
  ): HostInt
  function "posix_spawn_file_actions_addopen" as rawAddOpen(
    actions: *FileActionsStorage,
    target: HostInt,
    path: *String,
    flags: HostInt,
    mode: HostMode,
  ): HostInt
  function "posix_spawn_file_actions_addopen" as rawAddTerminalOpen(
    actions: *FileActionsStorage,
    target: HostInt,
    path: *TerminalNameStorage,
    flags: HostInt,
    mode: HostMode,
  ): HostInt
  function "posix_spawn_file_actions_addchdir_np" as rawAddWorkingDirectory(
    actions: *FileActionsStorage,
    path: *String,
  ): HostInt

  function "posix_spawnattr_init" as rawInitializeAttributes(
    attributes: *AttributesStorage,
  ): HostInt
  function "posix_spawnattr_destroy" as rawDestroyAttributes(
    attributes: *AttributesStorage,
  ): HostInt
  function "posix_spawnattr_setflags" as rawSetAttributeFlags(
    attributes: *AttributesStorage,
    flags: HostShort,
  ): HostInt
  function "posix_spawnattr_getflags" as rawGetAttributeFlags(
    attributes: *AttributesStorage,
    flags: *AttributeFlagsStorage,
  ): HostInt
  function "posix_spawnattr_setsigdefault" as rawSetDefaultSignals(
    attributes: *AttributesStorage,
    signals: *DefaultSignalsStorage,
  ): HostInt
  function "posix_spawnattr_setpgroup" as rawSetProcessGroup(
    attributes: *AttributesStorage,
    group: ProcessIdentity,
  ): HostInt

  function "posix_spawn" as rawSpawnExactInherited(
    identity: *ProcessIdentityStorage,
    executable: *String,
    actions: *FileActionsStorage,
    attributes: *AttributesStorage,
    arguments: *CStringArrayStorage,
    environment: EnvironmentView,
  ): HostInt
  function "posix_spawn" as rawSpawnExactOwned(
    identity: *ProcessIdentityStorage,
    executable: *String,
    actions: *FileActionsStorage,
    attributes: *AttributesStorage,
    arguments: *CStringArrayStorage,
    environment: *CStringArrayStorage,
  ): HostInt
  function "posix_spawnp" as rawSpawnSearchInherited(
    identity: *ProcessIdentityStorage,
    executable: *String,
    actions: *FileActionsStorage,
    attributes: *AttributesStorage,
    arguments: *CStringArrayStorage,
    environment: EnvironmentView,
  ): HostInt
  function "posix_spawnp" as rawSpawnSearchOwned(
    identity: *ProcessIdentityStorage,
    executable: *String,
    actions: *FileActionsStorage,
    attributes: *AttributesStorage,
    arguments: *CStringArrayStorage,
    environment: *CStringArrayStorage,
  ): HostInt

  constant "POSIX_SPAWN_SETSIGDEF" as setDefaultSignalsFlag: HostInt
  constant "POSIX_SPAWN_SETPGROUP" as setProcessGroupFlag: HostInt
  constant "POSIX_SPAWN_SETSID" as createSessionFlag: HostInt
  constant "0" as zeroProcessIdentity: ProcessIdentity
}

// The selected target supplies only its exact host closing primitive. Uno
// appends it after every validated stdio/PTY action and owns all failures.
extern "rt:posix/host" for posix {
  function "uno_host_configure_spawn_closing" as rawConfigureSpawnClosing(
    actions: *FileActionsStorage,
    attributes: *AttributesStorage,
  ): HostInt
}

extern "<sys/wait.h>" for posix {
  storage "int" as =WaitStatusStorage {
    zeroed as makeWaitStatusStorage(): =WaitStatusStorage
    get value as waitStatusStorageValue(
      of: *WaitStatusStorage,
    ): HostInt
    end as releaseWaitStatusStorage(
      of: =WaitStatusStorage,
    ): void
  }

  constant "-1" as invalidWaitIdentity: ProcessIdentity
  constant "0" as runningWaitIdentity: ProcessIdentity
  constant "WNOHANG" as noHangWait: HostInt

  function "waitpid" as rawWaitChild(
    identity: ProcessIdentity,
    status: *WaitStatusStorage,
    options: HostInt,
  ): ProcessIdentity
}

export type ChildDescriptor =
  | ChildStandardInput
  | ChildStandardOutput
  | ChildStandardError

export type SpawnProgram =
  | SearchProgram(private executable: String)
  | ExactProgram(private executable: String)

export type SpawnEnvironmentEntry = SpawnEnvironmentEntry(
  private name: String,
  private value: String,
)

export type SpawnEnvironment =
  | InheritHostEnvironment
  | InheritHostEnvironmentWith(
    private overrides: List<SpawnEnvironmentEntry>,
  )
  | ExactHostEnvironment(
    private variables: List<SpawnEnvironmentEntry>,
  )

export type =KernelChild = KernelChild(
  private identity: ProcessIdentity,
  private id: Int,
)

export type =KernelSpawnStep =
  | KernelSpawned(child: =KernelChild)
  | KernelSpawnedWithCleanupErrors(
    child: =KernelChild,
    codes: List<Int>,
  )
  | KernelSpawnFailed(
    code: Int,
    cleanupCodes: List<Int>,
  )
  | KernelSpawnPreparationFailed(
    error: SpawnPreparationError,
    cleanupCodes: List<Int>,
  )

export type =KernelTerminalEndpoint = KernelTerminalEndpoint(
  private master: RawDescriptor,
  private name: =TerminalNameStorage,
)

export type =KernelTerminalOpenStep =
  | KernelTerminalOpened(endpoint: =KernelTerminalEndpoint)
  | KernelTerminalOpenFailed(code: Int, cleanupCodes: List<Int>)

export type =TerminalActionsStep =
  | TerminalActionsConfigured(
    actions: =SpawnFileActions,
    endpoint: =KernelTerminalEndpoint,
  )
  | TerminalActionsFailed(
    actions: =SpawnFileActions,
    endpoint: =KernelTerminalEndpoint,
    code: Int,
  )

export type =KernelTerminalDescriptorsStep =
  | KernelTerminalDescriptors(
    output: RawDescriptor,
    input: RawDescriptor,
    control: RawDescriptor,
  )
  | KernelTerminalDescriptorsFailed(
    code: Int,
    cleanupCodes: List<Int>,
  )

/// Failures produced while Uno prepares bounded host-owned argv/env storage
/// are not POSIX errno values. Keeping them distinct prevents policy code
/// from inventing E2BIG for an indeterminate host limit or invalid input.
export type SpawnPreparationError =
  | SpawnInputInvalid
  | SpawnArgumentSpaceUnavailable
  | SpawnArgumentLimitExceeded
  | SpawnHostPreparationFailed(code: Int)

/// Raw host failures stay nominal until process policy deliberately turns
/// them into a public SystemError. This prevents errno-shaped integers from
/// flowing through ordinary Result error channels.
export type KernelError = KernelError(private code: Int)

export function kernelErrorCode(error: KernelError): Int {
  let KernelError(code) = error
  return code
}

type NulStatus = | NulPresent | NulAbsent
type EnvironmentNameStatus = | EnvironmentNamesUnique | EnvironmentNameRepeated
type EnvironmentEntrySelection = | HostEntrySelected | HostEntryOverridden

export type KernelWaitMode =
  | KernelBlockUntilExit
  | KernelCheckWithoutBlocking

export type KernelExitStatus =
  | KernelExited(code: Int)
  | KernelSignaled(signal: Int)

export type =KernelWaitStep =
  | KernelStillRunning(child: =KernelChild)
  | KernelFinished(status: KernelExitStatus)
  | KernelWaitFailed(child: =KernelChild, code: Int)

export type KernelSignal =
  | KernelInterrupt
  | KernelRequestTermination
  | KernelForceTermination

export type =KernelControlStep =
  | KernelControlAccepted(child: =KernelChild)
  | KernelControlFailed(child: =KernelChild, code: Int)

export type =KernelChildObservation = KernelChildObservation(
  child: =KernelChild,
  identity: Int,
)

export type =SpawnFileActions = SpawnFileActions(
  private storage: =FileActionsStorage,
  private temporaryDescriptors: =OwnedDescriptors,
)

export type =SpawnAttributes = SpawnAttributes(
  private storage: =AttributesStorage,
)

// `CStringStorage` itself is a copyable raw observation so it can represent
// NULL. This ordinary linear wrapper is the ownership fact created only after
// a successful `strdup` and consumed only by `free`.
type =OwnedCString = OwnedCString(storage: CStringStorage)

type =OwnedDescriptor = OwnedDescriptor(descriptor: RawDescriptor)

type =OwnedDescriptors =
  | NoOwnedDescriptors
  | MoreOwnedDescriptors(
    descriptor: =OwnedDescriptor,
    rest: =OwnedDescriptors,
  )

// Linear resources cannot be placed in an ordinary List. This recursive owner
// keeps every duplicate alive while the pointer table is borrowed by spawn.
type =OwnedCStrings =
  | NoOwnedCStrings
  | MoreOwnedCStrings(
    string: =OwnedCString,
    rest: =OwnedCStrings,
  )

// The pointer table is deliberately non-owning. `next` is the first empty
// slot and `capacity` includes the final explicit NULL terminator.
type =CStringTable = CStringTable(
  storage: =CStringArrayStorage,
  next: Int,
  capacity: Int,
)

type =CStringInsertStep =
  | CStringInserted(
    table: =CStringTable,
    string: =OwnedCString,
  )
  | CStringInsertFailed(
    table: =CStringTable,
    string: =OwnedCString,
    error: SpawnPreparationError,
  )

type =PreparedCStringTable = PreparedCStringTable(
  table: =CStringTable,
  owners: =OwnedCStrings,
)

type =PreparedEnvironment =
  | PreparedInheritedEnvironment(view: EnvironmentView, bytes: Int)
  | PreparedOwnedEnvironment(
    table: =PreparedCStringTable,
    bytes: Int,
  )

type HostEnvironmentScan = HostEnvironmentScan(
  environment: EnvironmentView,
  entries: List<CStringStorage>,
  selectedCount: Int,
  selectedBytes: Int,
)

type ProgramSelection = ProgramSelection(
  executable: String,
  searchPath: Bool,
)

type KernelHostWaitStatus = KernelHostWaitStatus(
  state: Int,
  value: Int,
)

export type =ActionsStep =
  | ActionsChanged(actions: =SpawnFileActions)
  | ActionsChangeFailed(actions: =SpawnFileActions, code: Int)

export type =AttributesStep =
  | AttributesChanged(attributes: =SpawnAttributes)
  | AttributesChangeFailed(attributes: =SpawnAttributes, code: Int)

export type ActionsEnded = | ActionsEnded
export type AttributesEnded = | AttributesEnded
export type ActionsEndError =
  | ActionsDestroyFailed(code: Int)
  | TemporaryDescriptorsCloseFailed(codes: List<Int>)
  | ActionsDestroyAndCloseFailed(
    destroyCode: Int,
    closeCodes: List<Int>,
  )

export function searchProgram(executable: String): Result<SpawnProgram, KernelError> {
  return if (
    executable == ""
    || hasNul(value: executable) == NulPresent
    || stringLib.contains(of: executable, substring: "/")
  ) {
    produce Err(KernelError(code: invalidArgument.value))
  } else {
    produce Ok(SearchProgram(executable: executable))
  }
}

export function exactProgram(executable: String): Result<SpawnProgram, KernelError> {
  return if (executable == "" || hasNul(value: executable) == NulPresent) {
    produce Err(KernelError(code: invalidArgument.value))
  } else {
    produce Ok(ExactProgram(executable: executable))
  }
}

export function environmentEntryValue(
  name: String,
  value: String,
): Result<SpawnEnvironmentEntry, KernelError> {
  return if (
    name == ""
    || hasNul(value: name) == NulPresent
    || stringLib.contains(of: name, substring: "=")
    || hasNul(value: value) == NulPresent
  ) {
    produce Err(KernelError(code: invalidArgument.value))
  } else {
    produce Ok(SpawnEnvironmentEntry(name: name, value: value))
  }
}

export function inheritEnvironmentWith(
  overrides: List<SpawnEnvironmentEntry>,
): Result<SpawnEnvironment, KernelError> {
  return if (environmentNamesUnique(entries: overrides, seen: []) == EnvironmentNameRepeated) {
    produce Err(KernelError(code: invalidArgument.value))
  } else {
    produce Ok(InheritHostEnvironmentWith(overrides: overrides))
  }
}

export function exactEnvironment(
  variables: List<SpawnEnvironmentEntry>,
): Result<SpawnEnvironment, KernelError> {
  return if (environmentNamesUnique(entries: variables, seen: []) == EnvironmentNameRepeated) {
    produce Err(KernelError(code: invalidArgument.value))
  } else {
    produce Ok(ExactHostEnvironment(variables: variables))
  }
}

/// Execute one fully described spawn. File actions and attributes are always
/// destroyed, every temporary descriptor and C string is ended, and cleanup
/// failures remain explicit even when the child was created successfully.
export function spawn(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  program: SpawnProgram,
  arguments: List<String>,
  environment: SpawnEnvironment,
): =KernelSpawnStep {
  let SpawnFileActions(=actionStorage, =temporaryDescriptors) = actions
  let SpawnAttributes(=attributeStorage) = attributes
  let =defaultSignals = makeDefaultSignalsStorage()
  let =attributeFlags = makeAttributeFlagsStorage()
  // Managed Uno ignores SIGPIPE so writes report EPIPE. External children
  // recover its default disposition; other dispositions and masks survive.
  let emptyStatus = rawEmptyDefaultSignals(signals: *defaultSignals).value
  let emptyCode = hostErrno.value
  let policyStatus = if (emptyStatus != 0) {
    produce emptyCode
  } else {
    let addStatus = rawAddDefaultSignal(
      signals: *defaultSignals,
      signal: brokenPipeSignal,
    ).value
    let addCode = hostErrno.value
    produce if (addStatus != 0) {
      produce addCode
    } else {
      let defaultStatus = rawSetDefaultSignals(
        attributes: *attributeStorage,
        signals: *defaultSignals,
      ).value
      produce if (defaultStatus != 0) {
        produce defaultStatus
      } else {
        let flagsStatus = rawGetAttributeFlags(
          attributes: *attributeStorage,
          flags: *attributeFlags,
        ).value
        produce if (flagsStatus != 0) {
          produce flagsStatus
        } else {
          let setStatus = rawSetAttributeFlags(
            attributes: *attributeStorage,
            flags: HostShort(value: addFlags(
              left: attributeFlagsValue(of: *attributeFlags).value,
              right: setDefaultSignalsFlag.value,
            )),
          ).value
          produce if (setStatus != 0) {
            produce setStatus
          } else {
            // Linux closes descriptors >=3 after the explicit mappings;
            // macOS marks unmentioned descriptors close-on-exec instead.
            produce rawConfigureSpawnClosing(
              actions: *actionStorage,
              attributes: *attributeStorage,
            ).value
          }
        }
      }
    }
  }
  releaseAttributeFlagsStorage(of: attributeFlags)
  releaseDefaultSignalsStorage(of: defaultSignals)
  let =readyActions = SpawnFileActions(
    storage: actionStorage,
    temporaryDescriptors: temporaryDescriptors,
  )
  let =readyAttributes = SpawnAttributes(storage: attributeStorage)
  if (policyStatus != 0) {
    return finishSpawnFailure(
      actions: readyActions,
      attributes: readyAttributes,
      code: policyStatus,
      cleanupCodes: [],
    )
  }
  return match argumentByteLimit(unused: 0) {
    Err(error) => finishSpawnPreparationFailure(
      actions: readyActions,
      attributes: readyAttributes,
      error: error,
      cleanupCodes: [],
    ),
    Ok(maximumBytes) => {
      let ProgramSelection(executable, _) = programSelection(program: program)
      let argv = list.prepend(item: executable, onto: arguments)
      produce match prepareEnvironment(
        environment: environment,
        maximumBytes: maximumBytes,
      ) {
        Err(error) => finishSpawnPreparationFailure(
          actions: readyActions,
          attributes: readyAttributes,
          error: error,
          cleanupCodes: [],
        ),
        Ok(=preparedEnvironment) => match preparedEnvironment {
          PreparedInheritedEnvironment(view, environmentBytes) => match maximumBytes - environmentBytes {
            Err(_) => finishSpawnPreparationFailure(
              actions: readyActions,
              attributes: readyAttributes,
              error: SpawnArgumentLimitExceeded,
              cleanupCodes: [],
            ),
            Ok(remaining) => match prepareCStringTable(
              values: argv,
              maximumBytes: remaining,
            ) {
              Err(error) => finishSpawnPreparationFailure(
                actions: readyActions,
                attributes: readyAttributes,
                error: error,
                cleanupCodes: [],
              ),
              Ok(=preparedArguments) => invokeSpawnInherited(
                actions: readyActions,
                attributes: readyAttributes,
                program: program,
                arguments: preparedArguments,
                environment: view,
              ),
            },
          },
          PreparedOwnedEnvironment(=environmentTable, environmentBytes) => match maximumBytes - environmentBytes {
            Err(_) => {
              releasePreparedCStringTable(prepared: environmentTable)
              produce finishSpawnPreparationFailure(
                actions: readyActions,
                attributes: readyAttributes,
                error: SpawnArgumentLimitExceeded,
                cleanupCodes: [],
              )
            },
            Ok(remaining) => match prepareCStringTable(
              values: argv,
              maximumBytes: remaining,
            ) {
              Err(error) => {
                releasePreparedCStringTable(prepared: environmentTable)
                produce finishSpawnPreparationFailure(
                  actions: readyActions,
                  attributes: readyAttributes,
                  error: error,
                  cleanupCodes: [],
                )
              },
              Ok(=preparedArguments) => invokeSpawnOwned(
                actions: readyActions,
                attributes: readyAttributes,
                program: program,
                arguments: preparedArguments,
                environment: environmentTable,
              ),
            },
          },
        },
      }
    },
  }
}

export function observeChild(
  child: =KernelChild,
): =KernelChildObservation {
  let KernelChild(identity, id) = child
  return KernelChildObservation(
    child: KernelChild(identity: identity, id: id),
    identity: id,
  )
}

export function wait(
  child: =KernelChild,
  mode: KernelWaitMode,
): =KernelWaitStep {
  let KernelChild(identity, id) = child
  let blocking = match mode {
    KernelBlockUntilExit => true,
    KernelCheckWithoutBlocking => false,
  }
  return match waitIdentity(identity: identity, blocking: blocking) {
    Err(error) => KernelWaitFailed(
      child: KernelChild(identity: identity, id: id),
      code: kernelErrorCode(error: error),
    ),
    Ok(KernelHostWaitStatus(state, value)) => if (state == 0) {
      produce KernelStillRunning(
        child: KernelChild(identity: identity, id: id),
      )
    } else if (state == 1) {
      produce KernelFinished(status: KernelExited(code: value))
    } else if (state == 2) {
      produce KernelFinished(status: KernelSignaled(signal: value))
    } else {
      produce panic("spawn kernel decoded an invalid wait state")
    },
  }
}

export function signal(
  child: =KernelChild,
  processGroup: Bool,
  signal: KernelSignal,
): =KernelControlStep {
  let KernelChild(identity, id) = child
  let hostSignal = match signal {
    KernelInterrupt => interruptSignal,
    KernelRequestTermination => terminateSignal,
    KernelForceTermination => forceTerminateSignal,
  }
  let status = if (processGroup) {
    produce rawSignalGroup(identity: identity, signal: hostSignal).value
  } else {
    produce rawSignalChild(identity: identity, signal: hostSignal).value
  }
  let code = hostErrno.value
  return if (status == 0) {
    produce KernelControlAccepted(
      child: KernelChild(identity: identity, id: id),
    )
  } else {
    produce KernelControlFailed(
      child: KernelChild(identity: identity, id: id),
      code: code,
    )
  }
}

export function createActions(unused: Int): Result<=SpawnFileActions, KernelError> {
  if (unused != 0) {
    return Err(KernelError(code: invalidArgument.value))
  }
  let =storage = makeFileActionsStorage()
  let status = rawInitializeActions(actions: *storage).value
  if (status != 0) {
    releaseFileActionsStorage(of: storage)
    return Err(KernelError(code: status))
  }
  return Ok(SpawnFileActions(
    storage: storage,
    temporaryDescriptors: NoOwnedDescriptors,
  ))
}

function addDuplicate(
  actions: =SpawnFileActions,
  source: RawDescriptor,
  target: ChildDescriptor,
): =ActionsStep {
  let SpawnFileActions(=storage, =temporaryDescriptors) = actions
  let status = rawAddDuplicate(
    actions: *storage,
    source: source,
    target: childDescriptor(of: target),
  ).value
  return actionStatus(
    storage: storage,
    temporaryDescriptors: temporaryDescriptors,
    status: status,
  )
}

/// Add one child redirection without exposing the stream's descriptor. When
/// source and target are equal, make a private close-on-exec duplicate in the
/// parent and dup that temporary over the child target. This preserves the
/// parent's descriptor flags while child-side dup2 clears close-on-exec. The
/// actions owner retains and later closes the temporary descriptor.
export function addChildStream(
  actions: =SpawnFileActions,
  source: RawDescriptor,
  target: ChildDescriptor,
): =ActionsStep {
  let targetDescriptor = childRawDescriptor(of: target)
  if (source == targetDescriptor) {
    let duplicate = rawDuplicateDescriptorAtLeast(
      descriptor: source,
      command: duplicateCloseOnExec,
      minimum: firstNonStandardDescriptor,
    )
    let duplicateErrno = hostErrno.value
    if (duplicate == invalidDescriptor) {
      let SpawnFileActions(=storage, =temporaryDescriptors) = actions
      return ActionsChangeFailed(
        actions: SpawnFileActions(
          storage: storage,
          temporaryDescriptors: temporaryDescriptors,
        ),
        code: duplicateErrno,
      )
    }
    let SpawnFileActions(=storage, =temporaryDescriptors) = actions
    let =withTemporary = SpawnFileActions(
      storage: storage,
      temporaryDescriptors: MoreOwnedDescriptors(
        descriptor: OwnedDescriptor(descriptor: duplicate),
        rest: temporaryDescriptors,
      ),
    )
    return match addDuplicate(
      actions: withTemporary,
      source: duplicate,
      target: target,
    ) {
      ActionsChangeFailed(=actions, code) => ActionsChangeFailed(
        actions: actions,
        code: code,
      ),
      ActionsChanged(=actions) => addClose(
        actions: actions,
        descriptor: duplicate,
      ),
    }
  }
  return match addDuplicate(actions: actions, source: source, target: target) {
    ActionsChangeFailed(=actions, code) => ActionsChangeFailed(
      actions: actions,
      code: code,
    ),
    ActionsChanged(=actions) => addClose(actions: actions, descriptor: source),
  }
}

export function addInheritedStandard(
  actions: =SpawnFileActions,
  target: ChildDescriptor,
): =ActionsStep {
  return addChildStream(
    actions: actions,
    source: childRawDescriptor(of: target),
    target: target,
  )
}

function addClose(
  actions: =SpawnFileActions,
  descriptor: RawDescriptor,
): =ActionsStep {
  let SpawnFileActions(=storage, =temporaryDescriptors) = actions
  let status = rawAddClose(actions: *storage, descriptor: descriptor).value
  return actionStatus(
    storage: storage,
    temporaryDescriptors: temporaryDescriptors,
    status: status,
  )
}

export function addNullDevice(
  actions: =SpawnFileActions,
  target: ChildDescriptor,
): =ActionsStep {
  let SpawnFileActions(=storage, =temporaryDescriptors) = actions
  let nullPath = "/dev/null"
  let status = rawAddOpen(
    actions: *storage,
    target: childDescriptor(of: target),
    path: *nullPath,
    flags: match target {
      ChildStandardInput => readOnly,
      ChildStandardOutput => writeOnly,
      ChildStandardError => writeOnly,
    },
    mode: HostMode(value: 0),
  ).value
  return actionStatus(
    storage: storage,
    temporaryDescriptors: temporaryDescriptors,
    status: status,
  )
}

/// Allocate a bounded pseudo-terminal endpoint. The slave descriptor is
/// closed immediately after `openpty`; the retained name buffer is the exact
/// path later borrowed by the child-side addopen action.
export function openTerminal(
  columns: Int,
  rows: Int,
): =KernelTerminalOpenStep {
  let =masterStorage = makeTerminalMasterStorage()
  let =slaveStorage = makeTerminalSlaveStorage()
  let =nameStorage = makeTerminalNameStorage()
  let =windowStorage = makeTerminalWindowStorage()
  setTerminalColumns(
    of: *windowStorage,
    to: HostUnsignedShort(value: columns),
  )
  setTerminalRows(
    of: *windowStorage,
    to: HostUnsignedShort(value: rows),
  )
  let status = rawOpenTerminal(
    master: *masterStorage,
    slave: *slaveStorage,
    name: *nameStorage,
    settings: noTerminalSettings,
    window: *windowStorage,
  ).value
  let openCode = hostErrno.value
  let master = terminalMasterValue(of: *masterStorage)
  let slave = terminalSlaveValue(of: *slaveStorage)
  releaseTerminalMasterStorage(of: masterStorage)
  releaseTerminalSlaveStorage(of: slaveStorage)
  releaseTerminalWindowStorage(of: windowStorage)
  if (status != 0) {
    releaseTerminalNameStorage(of: nameStorage)
    return KernelTerminalOpenFailed(code: openCode, cleanupCodes: [])
  }
  let closeSlaveStatus = rawCloseDescriptor(descriptor: slave).value
  let closeSlaveCode = hostErrno.value
  if (closeSlaveStatus != 0) {
    let closeMaster = rawCloseDescriptor(descriptor: master).value
    let closeMasterCode = hostErrno.value
    releaseTerminalNameStorage(of: nameStorage)
    return KernelTerminalOpenFailed(
      code: closeSlaveCode,
      cleanupCodes: if (closeMaster == 0) { produce [] } else { produce [closeMasterCode] },
    )
  }
  let elevated = rawDuplicateDescriptorAtLeast(
    descriptor: master,
    command: duplicateCloseOnExec,
    minimum: firstNonStandardDescriptor,
  )
  let duplicateCode = hostErrno.value
  let closeMasterStatus = rawCloseDescriptor(descriptor: master).value
  let closeMasterCode = hostErrno.value
  if (elevated == invalidDescriptor) {
    releaseTerminalNameStorage(of: nameStorage)
    return KernelTerminalOpenFailed(
      code: duplicateCode,
      cleanupCodes: if (closeMasterStatus == 0) { produce [] } else { produce [closeMasterCode] },
    )
  }
  if (closeMasterStatus != 0) {
    let closeElevated = rawCloseDescriptor(descriptor: elevated).value
    let closeElevatedCode = hostErrno.value
    releaseTerminalNameStorage(of: nameStorage)
    return KernelTerminalOpenFailed(
      code: closeMasterCode,
      cleanupCodes: if (closeElevated == 0) { produce [] } else { produce [closeElevatedCode] },
    )
  }
  return KernelTerminalOpened(endpoint: KernelTerminalEndpoint(
    master: elevated,
    name: nameStorage,
  ))
}

/// Configure the controlling-terminal child actions. The child becomes a
/// session leader through `configureSession`; opening the named slave as
/// stdin after that transition acquires it as the controlling terminal.
export function addTerminalActions(
  actions: =SpawnFileActions,
  endpoint: =KernelTerminalEndpoint,
): =TerminalActionsStep {
  let KernelTerminalEndpoint(master, =name) = endpoint
  let SpawnFileActions(=storage, =temporaryDescriptors) = actions
  let closeMaster = rawAddClose(
    actions: *storage,
    descriptor: master,
  ).value
  if (closeMaster != 0) {
    return TerminalActionsFailed(
      actions: SpawnFileActions(
        storage: storage,
        temporaryDescriptors: temporaryDescriptors,
      ),
      endpoint: KernelTerminalEndpoint(master: master, name: name),
      code: closeMaster,
    )
  }
  let openSlave = rawAddTerminalOpen(
    actions: *storage,
    target: childDescriptor(of: ChildStandardInput),
    path: *name,
    flags: readWrite,
    mode: HostMode(value: 0),
  ).value
  if (openSlave != 0) {
    return TerminalActionsFailed(
      actions: SpawnFileActions(
        storage: storage,
        temporaryDescriptors: temporaryDescriptors,
      ),
      endpoint: KernelTerminalEndpoint(master: master, name: name),
      code: openSlave,
    )
  }
  let stdoutStatus = rawAddDuplicate(
    actions: *storage,
    source: standardInputDescriptor,
    target: childDescriptor(of: ChildStandardOutput),
  ).value
  if (stdoutStatus != 0) {
    return TerminalActionsFailed(
      actions: SpawnFileActions(
        storage: storage,
        temporaryDescriptors: temporaryDescriptors,
      ),
      endpoint: KernelTerminalEndpoint(master: master, name: name),
      code: stdoutStatus,
    )
  }
  let stderrStatus = rawAddDuplicate(
    actions: *storage,
    source: standardInputDescriptor,
    target: childDescriptor(of: ChildStandardError),
  ).value
  let =nextActions = SpawnFileActions(
    storage: storage,
    temporaryDescriptors: temporaryDescriptors,
  )
  let =nextEndpoint = KernelTerminalEndpoint(master: master, name: name)
  return if (stderrStatus == 0) {
    produce TerminalActionsConfigured(
      actions: nextActions,
      endpoint: nextEndpoint,
    )
  } else {
    produce TerminalActionsFailed(
      actions: nextActions,
      endpoint: nextEndpoint,
      code: stderrStatus,
    )
  }
}

export function endTerminal(
  endpoint: =KernelTerminalEndpoint,
): Result<void, KernelError> {
  let KernelTerminalEndpoint(master, =name) = endpoint
  releaseTerminalNameStorage(of: name)
  let status = rawCloseDescriptor(descriptor: master).value
  let code = hostErrno.value
  return if (status == 0) {
    produce Ok(void)
  } else {
    produce Err(KernelError(code: code))
  }
}

/// Split one successfully spawned master into three independently owned
/// descriptors. All duplicates are close-on-exec. On failure every descriptor
/// and the retained slave-name storage is ended before returning.
export function finishTerminal(
  endpoint: =KernelTerminalEndpoint,
): =KernelTerminalDescriptorsStep {
  let KernelTerminalEndpoint(master, =name) = endpoint
  releaseTerminalNameStorage(of: name)
  let input = rawDuplicateDescriptorAtLeast(
    descriptor: master,
    command: duplicateCloseOnExec,
    minimum: firstNonStandardDescriptor,
  )
  let inputCode = hostErrno.value
  if (input == invalidDescriptor) {
    let closeMaster = rawCloseDescriptor(descriptor: master).value
    let closeMasterCode = hostErrno.value
    return KernelTerminalDescriptorsFailed(
      code: inputCode,
      cleanupCodes: if (closeMaster == 0) { produce [] } else { produce [closeMasterCode] },
    )
  }
  let control = rawDuplicateDescriptorAtLeast(
    descriptor: master,
    command: duplicateCloseOnExec,
    minimum: firstNonStandardDescriptor,
  )
  let controlCode = hostErrno.value
  if (control == invalidDescriptor) {
    let closeInput = rawCloseDescriptor(descriptor: input).value
    let closeInputCode = hostErrno.value
    let closeMaster = rawCloseDescriptor(descriptor: master).value
    let closeMasterCode = hostErrno.value
    let cleanupCodes = if (closeInput == 0) { produce [] } else { produce [closeInputCode] }
    return KernelTerminalDescriptorsFailed(
      code: controlCode,
      cleanupCodes: if (closeMaster == 0) {
        produce cleanupCodes
      } else {
        produce list.prepend(item: closeMasterCode, onto: cleanupCodes)
      },
    )
  }
  return KernelTerminalDescriptors(
    output: master,
    input: input,
    control: control,
  )
}

export function addWorkingDirectory(
  actions: =SpawnFileActions,
  path: String,
): =ActionsStep {
  let SpawnFileActions(=storage, =temporaryDescriptors) = actions
  let status = rawAddWorkingDirectory(actions: *storage, path: *path).value
  return actionStatus(
    storage: storage,
    temporaryDescriptors: temporaryDescriptors,
    status: status,
  )
}

export function endActions(
  actions: =SpawnFileActions,
): Result<ActionsEnded, ActionsEndError> {
  let SpawnFileActions(=storage, =temporaryDescriptors) = actions
  let status = rawDestroyActions(actions: *storage).value
  releaseFileActionsStorage(of: storage)
  let closeErrors = releaseOwnedDescriptors(
    descriptors: temporaryDescriptors,
    errors: [],
  )
  return if (status == 0) {
    produce match closeErrors {
      [] => Ok(ActionsEnded),
      _ => Err(TemporaryDescriptorsCloseFailed(codes: closeErrors)),
    }
  } else {
    produce match closeErrors {
      [] => Err(ActionsDestroyFailed(code: status)),
      _ => Err(ActionsDestroyAndCloseFailed(
        destroyCode: status,
        closeCodes: closeErrors,
      )),
    }
  }
}

export function createAttributes(unused: Int): Result<=SpawnAttributes, KernelError> {
  if (unused != 0) {
    return Err(KernelError(code: invalidArgument.value))
  }
  let =storage = makeAttributesStorage()
  let status = rawInitializeAttributes(attributes: *storage).value
  if (status != 0) {
    releaseAttributesStorage(of: storage)
    return Err(KernelError(code: status))
  }
  return Ok(SpawnAttributes(storage: storage))
}

export function configureChild(
  attributes: =SpawnAttributes,
): =AttributesStep {
  return setAttributeFlags(
    attributes: attributes,
    // Ordinary child family is explicit. Mandatory signal and descriptor
    // policy is finalized only after all caller file actions in `spawn`.
    flags: 0,
  )
}

export function configureGroup(
  attributes: =SpawnAttributes,
): =AttributesStep {
  let SpawnAttributes(=storage) = attributes
  let groupStatus = rawSetProcessGroup(
    attributes: *storage,
    group: zeroProcessIdentity,
  ).value
  if (groupStatus != 0) {
    return AttributesChangeFailed(
      attributes: SpawnAttributes(storage: storage),
      code: groupStatus,
    )
  }
  return setAttributeFlags(
    attributes: SpawnAttributes(storage: storage),
    flags: setProcessGroupFlag.value,
  )
}

export function configureSession(
  attributes: =SpawnAttributes,
): =AttributesStep {
  return setAttributeFlags(
    attributes: attributes,
    flags: createSessionFlag.value,
  )
}

export function endAttributes(
  attributes: =SpawnAttributes,
): Result<AttributesEnded, KernelError> {
  let SpawnAttributes(=storage) = attributes
  let status = rawDestroyAttributes(attributes: *storage).value
  releaseAttributesStorage(of: storage)
  return if (status == 0) {
    produce Ok(AttributesEnded)
  } else {
    produce Err(KernelError(code: status))
  }
}

function invokeSpawnInherited(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  program: SpawnProgram,
  arguments: =PreparedCStringTable,
  environment: EnvironmentView,
): =KernelSpawnStep {
  let ProgramSelection(executable, searchPath) = programSelection(program: program)
  let SpawnFileActions(=actionStorage, =temporaryDescriptors) = actions
  let SpawnAttributes(=attributeStorage) = attributes
  let PreparedCStringTable(=argumentTable, =argumentOwners) = arguments
  let CStringTable(=argumentStorage, argumentNext, argumentCapacity) = argumentTable
  let =identityStorage = makeProcessIdentityStorage()
  let status = if (searchPath) {
    produce rawSpawnSearchInherited(
      identity: *identityStorage,
      executable: *executable,
      actions: *actionStorage,
      attributes: *attributeStorage,
      arguments: *argumentStorage,
      environment: environment,
    ).value
  } else {
    produce rawSpawnExactInherited(
      identity: *identityStorage,
      executable: *executable,
      actions: *actionStorage,
      attributes: *attributeStorage,
      arguments: *argumentStorage,
      environment: environment,
    ).value
  }
  let identity = processIdentityValue(of: *identityStorage)
  let id = processIdValue(of: *identityStorage).value
  releaseProcessIdentityStorage(of: identityStorage)
  releasePreparedCStringTable(prepared: PreparedCStringTable(
    table: CStringTable(
      storage: argumentStorage,
      next: argumentNext,
      capacity: argumentCapacity,
    ),
    owners: argumentOwners,
  ))
  let cleanupCodes = endSpawnResources(
    actions: SpawnFileActions(
      storage: actionStorage,
      temporaryDescriptors: temporaryDescriptors,
    ),
    attributes: SpawnAttributes(storage: attributeStorage),
    codes: [],
  )
  return finishSpawnResult(
    status: status,
    identity: identity,
    id: id,
    cleanupCodes: cleanupCodes,
  )
}

function invokeSpawnOwned(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  program: SpawnProgram,
  arguments: =PreparedCStringTable,
  environment: =PreparedCStringTable,
): =KernelSpawnStep {
  let ProgramSelection(executable, searchPath) = programSelection(program: program)
  let SpawnFileActions(=actionStorage, =temporaryDescriptors) = actions
  let SpawnAttributes(=attributeStorage) = attributes
  let PreparedCStringTable(=argumentTable, =argumentOwners) = arguments
  let CStringTable(=argumentStorage, argumentNext, argumentCapacity) = argumentTable
  let PreparedCStringTable(=environmentTable, =environmentOwners) = environment
  let CStringTable(
    =environmentStorage,
    environmentNext,
    environmentCapacity,
  ) = environmentTable
  let =identityStorage = makeProcessIdentityStorage()
  let status = if (searchPath) {
    produce rawSpawnSearchOwned(
      identity: *identityStorage,
      executable: *executable,
      actions: *actionStorage,
      attributes: *attributeStorage,
      arguments: *argumentStorage,
      environment: *environmentStorage,
    ).value
  } else {
    produce rawSpawnExactOwned(
      identity: *identityStorage,
      executable: *executable,
      actions: *actionStorage,
      attributes: *attributeStorage,
      arguments: *argumentStorage,
      environment: *environmentStorage,
    ).value
  }
  let identity = processIdentityValue(of: *identityStorage)
  let id = processIdValue(of: *identityStorage).value
  releaseProcessIdentityStorage(of: identityStorage)
  releasePreparedCStringTable(prepared: PreparedCStringTable(
    table: CStringTable(
      storage: argumentStorage,
      next: argumentNext,
      capacity: argumentCapacity,
    ),
    owners: argumentOwners,
  ))
  releasePreparedCStringTable(prepared: PreparedCStringTable(
    table: CStringTable(
      storage: environmentStorage,
      next: environmentNext,
      capacity: environmentCapacity,
    ),
    owners: environmentOwners,
  ))
  let cleanupCodes = endSpawnResources(
    actions: SpawnFileActions(
      storage: actionStorage,
      temporaryDescriptors: temporaryDescriptors,
    ),
    attributes: SpawnAttributes(storage: attributeStorage),
    codes: [],
  )
  return finishSpawnResult(
    status: status,
    identity: identity,
    id: id,
    cleanupCodes: cleanupCodes,
  )
}

function finishSpawnFailure(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  code: Int,
  cleanupCodes: List<Int>,
): =KernelSpawnStep {
  return KernelSpawnFailed(
    code: code,
    cleanupCodes: endSpawnResources(
      actions: actions,
      attributes: attributes,
      codes: cleanupCodes,
    ),
  )
}

function finishSpawnPreparationFailure(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  error: SpawnPreparationError,
  cleanupCodes: List<Int>,
): =KernelSpawnStep {
  return KernelSpawnPreparationFailed(
    error: error,
    cleanupCodes: endSpawnResources(
      actions: actions,
      attributes: attributes,
      codes: cleanupCodes,
    ),
  )
}

function endSpawnResources(
  actions: =SpawnFileActions,
  attributes: =SpawnAttributes,
  codes: List<Int>,
): List<Int> {
  let afterActions = match endActions(actions: actions) {
    Ok(_) => codes,
    Err(error) => prependActionEndCodes(error: error, onto: codes),
  }
  return match endAttributes(attributes: attributes) {
    Ok(_) => afterActions,
    Err(error) => list.prepend(item: kernelErrorCode(error: error), onto: afterActions),
  }
}

function prependActionEndCodes(
  error: ActionsEndError,
  onto: List<Int>,
): List<Int> {
  return match error {
    ActionsDestroyFailed(code) => list.prepend(item: code, onto: onto),
    TemporaryDescriptorsCloseFailed(codes) => prependCodes(
      values: codes,
      onto: onto,
    ),
    ActionsDestroyAndCloseFailed(destroyCode, closeCodes) => prependCodes(
      values: closeCodes,
      onto: list.prepend(item: destroyCode, onto: onto),
    ),
  }
}

function prependCodes(values: List<Int>, onto: List<Int>): List<Int> {
  return match values {
    [] => onto,
    [value, ...rest] => prependCodes(
      values: rest,
      onto: list.prepend(item: value, onto: onto),
    ),
  }
}

function finishSpawnResult(
  status: Int,
  identity: ProcessIdentity,
  id: Int,
  cleanupCodes: List<Int>,
): =KernelSpawnStep {
  if (status != 0) {
    return KernelSpawnFailed(code: status, cleanupCodes: cleanupCodes)
  }
  let =child = KernelChild(identity: identity, id: id)
  return match cleanupCodes {
    [] => KernelSpawned(child: child),
    _ => KernelSpawnedWithCleanupErrors(
      child: child,
      codes: cleanupCodes,
    ),
  }
}

function actionStatus(
  storage: =FileActionsStorage,
  temporaryDescriptors: =OwnedDescriptors,
  status: Int,
): =ActionsStep {
  return if (status == 0) {
    produce ActionsChanged(actions: SpawnFileActions(
      storage: storage,
      temporaryDescriptors: temporaryDescriptors,
    ))
  } else {
    produce ActionsChangeFailed(
      actions: SpawnFileActions(
        storage: storage,
        temporaryDescriptors: temporaryDescriptors,
      ),
      code: status,
    )
  }
}

function setAttributeFlags(
  attributes: =SpawnAttributes,
  flags: Int,
): =AttributesStep {
  let SpawnAttributes(=storage) = attributes
  let status = rawSetAttributeFlags(
    attributes: *storage,
    flags: HostShort(value: flags),
  ).value
  return if (status == 0) {
    produce AttributesChanged(attributes: SpawnAttributes(storage: storage))
  } else {
    produce AttributesChangeFailed(
      attributes: SpawnAttributes(storage: storage),
      code: status,
    )
  }
}

function childDescriptor(of: ChildDescriptor): HostInt {
  return HostInt(value: match of {
    ChildStandardInput => 0,
    ChildStandardOutput => 1,
    ChildStandardError => 2,
  })
}

function childRawDescriptor(of: ChildDescriptor): RawDescriptor {
  return match of {
    ChildStandardInput => standardInputDescriptor,
    ChildStandardOutput => standardOutputDescriptor,
    ChildStandardError => standardErrorDescriptor,
  }
}

function programSelection(program: SpawnProgram): ProgramSelection {
  return match program {
    SearchProgram(executable) => ProgramSelection(
      executable: executable,
      searchPath: true,
    ),
    ExactProgram(executable) => ProgramSelection(
      executable: executable,
      searchPath: false,
    ),
  }
}

function waitIdentity(
  identity: ProcessIdentity,
  blocking: Bool,
): Result<KernelHostWaitStatus, KernelError> {
  let =statusStorage = makeWaitStatusStorage()
  let result = rawWaitChild(
    identity: identity,
    status: *statusStorage,
    options: if (blocking) { produce HostInt(value: 0) } else { produce noHangWait },
  )
  let code = hostErrno.value
  if (result == invalidWaitIdentity) {
    releaseWaitStatusStorage(of: statusStorage)
    return Err(KernelError(code: code))
  }
  if (result == runningWaitIdentity) {
    releaseWaitStatusStorage(of: statusStorage)
    return Ok(KernelHostWaitStatus(state: 0, value: 0))
  }
  let encoded = waitStatusBits(
    value: waitStatusStorageValue(of: *statusStorage).value,
  )
  releaseWaitStatusStorage(of: statusStorage)
  let terminalSignal = u32.toInt(of: u32.bitAnd(
    left: encoded,
    right: waitStatusBits(value: waitSignalMask),
  ))
  if (terminalSignal == 0) {
    return Ok(KernelHostWaitStatus(
      state: 1,
      value: u32.toInt(of: u32.bitAnd(
        left: u32.logicalShiftRight(of: encoded, by: waitExitCodeShift),
        right: waitStatusBits(value: waitExitCodeMask),
      )),
    ))
  }
  return Ok(KernelHostWaitStatus(
    state: 2,
    value: if (terminalSignal == waitStoppedSignal) {
      produce 0
    } else {
      produce terminalSignal
    },
  ))
}

function waitStatusBits(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(bits) => bits,
    Err(_) => panic("spawn kernel host returned an invalid wait status"),
  }
}

function addFlags(left: Int, right: Int): Int {
  let leftBits = match u32.fromInt(of: left) {
    Ok(value) => value,
    Err(_) => panic("spawn host returned an invalid left flag"),
  }
  let rightBits = match u32.fromInt(of: right) {
    Ok(value) => value,
    Err(_) => panic("spawn host returned an invalid right flag"),
  }
  let different = u32.bitXor(left: leftBits, right: rightBits)
  let shared = u32.bitAnd(left: leftBits, right: rightBits)
  return u32.toInt(of: u32.bitXor(left: different, right: shared))
}

function prepareCStringTable(
  values: List<String>,
  maximumBytes: Int,
): Result<=PreparedCStringTable, SpawnPreparationError> {
  if (maximumBytes < 1) {
    return Err(SpawnArgumentLimitExceeded)
  }
  return match cStringBytes(values: values, total: 0, maximum: maximumBytes) {
    Err(error) => Err(error),
    Ok(_) => buildCStringTable(values: values),
  }
}

/// `prepareCStringTable` has already checked every value and the total size.
function buildCStringTable(values: List<String>): Result<=PreparedCStringTable, SpawnPreparationError> {
  let count = try list.length(of: values) |> resultLib.mapErr(to: toArgumentLimitError)
  let capacity = try count + 1 |> resultLib.mapErr(to: toArgumentLimitError)
  let =storage = makeCStringArray(capacity: capacity)
  return fillCStringTable(
    values: values,
    table: CStringTable(storage: storage, next: 0, capacity: capacity),
    owners: NoOwnedCStrings,
  )
}

function argumentByteLimit(unused: Int): Result<Int, SpawnPreparationError> {
  if (unused != 0) {
    return Err(SpawnInputInvalid)
  }
  let limit = rawSystemConfiguration(name: argumentLimitName).value
  return if (limit < 1) {
    // Uno cannot distinguish an indeterminate limit from sysconf failure
    // without first clearing errno, which extern variables cannot yet write.
    // Report exactly the information observed instead of inventing E2BIG.
    produce Err(SpawnArgumentSpaceUnavailable)
  } else {
    produce Ok(limit)
  }
}

function prepareEnvironment(
  environment: SpawnEnvironment,
  maximumBytes: Int,
): Result<=PreparedEnvironment, SpawnPreparationError> {
  return match environment {
    InheritHostEnvironment => match scanInheritedEnvironment(
      overrides: [],
      maximumBytes: maximumBytes,
    ) {
      Err(error) => Err(error),
      Ok(HostEnvironmentScan(environment, _, _, selectedBytes)) => Ok(
        PreparedInheritedEnvironment(
          view: environment,
          bytes: selectedBytes,
        ),
      ),
    },
    ExactHostEnvironment(variables) => {
      let encoded = encodeEnvironmentEntries(entries: variables, reversed: [])
      let encodedBytes = try cStringBytes(
        values: encoded,
        total: 0,
        maximum: maximumBytes,
      )
      produce match prepareCStringTable(
        values: encoded,
        maximumBytes: maximumBytes,
      ) {
        Err(error) => Err(error),
        Ok(=table) => Ok(PreparedOwnedEnvironment(
          table: table,
          bytes: encodedBytes,
        )),
      }
    },
    InheritHostEnvironmentWith(overrides) => match scanInheritedEnvironment(
      overrides: overrides,
      maximumBytes: maximumBytes,
    ) {
      Err(error) => Err(error),
      Ok(HostEnvironmentScan(_, entries, selectedCount, selectedBytes)) => {
        let encoded = encodeEnvironmentEntries(entries: overrides, reversed: [])
        let remaining = try maximumBytes - selectedBytes |> resultLib.mapErr(
          to: toArgumentLimitError,
        )
        let encodedBytes = try cStringBytes(
          values: encoded,
          total: 0,
          maximum: remaining,
        )
        let totalBytes = try selectedBytes + encodedBytes |> resultLib.mapErr(
          to: toArgumentLimitError,
        )
        produce match prepareMixedCStringTable(
          hostValues: entries,
          hostCount: selectedCount,
          unoValues: encoded,
          maximumBytes: maximumBytes,
        ) {
          Err(error) => Err(error),
          Ok(=table) => Ok(PreparedOwnedEnvironment(
            table: table,
            bytes: totalBytes,
          )),
        }
      },
    },
  }
}

function prepareMixedCStringTable(
  hostValues: List<CStringStorage>,
  hostCount: Int,
  unoValues: List<String>,
  maximumBytes: Int,
): Result<=PreparedCStringTable, SpawnPreparationError> {
  let unoCount = try list.length(of: unoValues) |> resultLib.mapErr(to: toArgumentLimitError)
  let valueCount = try hostCount + unoCount |> resultLib.mapErr(to: toArgumentLimitError)
  let capacity = try valueCount + 1 |> resultLib.mapErr(to: toArgumentLimitError)
  if (capacity < 1 || maximumBytes < 1) {
    return Err(SpawnArgumentLimitExceeded)
  }
  let =storage = makeCStringArray(capacity: capacity)
  return fillHostCStringTable(
    hostValues: hostValues,
    unoValues: unoValues,
    table: CStringTable(storage: storage, next: 0, capacity: capacity),
    owners: NoOwnedCStrings,
  )
}

function fillHostCStringTable(
  hostValues: List<CStringStorage>,
  unoValues: List<String>,
  table: =CStringTable,
  owners: =OwnedCStrings,
): Result<=PreparedCStringTable, SpawnPreparationError> {
  return match hostValues {
    [] => fillCStringTable(
      values: unoValues,
      table: table,
      owners: owners,
    ),
    [value, ...rest] => match duplicateHostCString(value: value) {
      Err(error) => {
        releaseCStringTable(table: table)
        releaseOwnedCStrings(strings: owners)
        produce Err(error)
      },
      Ok(=string) => match insertCString(table: table, string: string) {
        CStringInsertFailed(=table, =string, error) => {
          releaseOwnedCString(string: string)
          releaseCStringTable(table: table)
          releaseOwnedCStrings(strings: owners)
          produce Err(error)
        },
        CStringInserted(=table, =string) => fillHostCStringTable(
          hostValues: rest,
          unoValues: unoValues,
          table: table,
          owners: MoreOwnedCStrings(string: string, rest: owners),
        ),
      },
    },
  }
}

function encodeEnvironmentEntries(
  entries: List<SpawnEnvironmentEntry>,
  reversed: List<String>,
): List<String> {
  return match entries {
    [] => list.reverse(of: reversed),
    [SpawnEnvironmentEntry(name, value), ...rest] => encodeEnvironmentEntries(
      entries: rest,
      reversed: list.prepend(item: name + "=" + value, onto: reversed),
    ),
  }
}

/// Validate and total the exact host allocation before the first `strdup`.
/// This bounds memory outside Uno's managed allocator and independently
/// rejects embedded NUL at the final private host boundary.
function cStringBytes(
  values: List<String>,
  total: Int,
  maximum: Int,
): Result<Int, SpawnPreparationError> {
  return match values {
    [] => Ok(total),
    [value, ...rest] => {
      if (hasNul(value: value) == NulPresent) {
        produce Err(SpawnInputInvalid)
      } else {
        let withContents = try total + stringLib.utf8ByteLength(of: value) |> resultLib.mapErr(
          to: toArgumentLimitError,
        )
        let withTerminator = try withContents + 1 |> resultLib.mapErr(to: toArgumentLimitError)
        produce if (withTerminator > maximum) {
          produce Err(SpawnArgumentLimitExceeded)
        } else {
          produce cStringBytes(
            values: rest,
            total: withTerminator,
            maximum: maximum,
          )
        }
      }
    },
  }
}

function scanInheritedEnvironment(
  overrides: List<SpawnEnvironmentEntry>,
  maximumBytes: Int,
): Result<HostEnvironmentScan, SpawnPreparationError> {
  if (maximumBytes < 1) {
    return Err(SpawnArgumentLimitExceeded)
  }
  let environment = rawEnvironment()
  if (environment == nullEnvironment) {
    return Err(SpawnInputInvalid)
  }
  return scanEnvironmentEntries(
    environment: environment,
    overrides: overrides,
    index: 0,
    scannedBytes: 0,
    selectedCount: 0,
    selectedBytes: 0,
    reversedEntries: [],
    maximumBytes: maximumBytes,
  )
}

function scanEnvironmentEntries(
  environment: EnvironmentView,
  overrides: List<SpawnEnvironmentEntry>,
  index: Int,
  scannedBytes: Int,
  selectedCount: Int,
  selectedBytes: Int,
  reversedEntries: List<CStringStorage>,
  maximumBytes: Int,
): Result<HostEnvironmentScan, SpawnPreparationError> {
  // Even a sequence of empty C strings consumes at least one terminator per
  // entry, so the byte limit is also a strict entry-count limit.
  if (index < 0 || index >= maximumBytes) {
    return Err(SpawnArgumentLimitExceeded)
  }
  let entry = environmentEntry(of: environment, index: index)
  if (entry == nullCString) {
    return Ok(HostEnvironmentScan(
      environment: environment,
      entries: list.reverse(of: reversedEntries),
      selectedCount: selectedCount,
      selectedBytes: selectedBytes,
    ))
  }
  let remaining = try maximumBytes - scannedBytes |> resultLib.mapErr(to: toArgumentLimitError)
  if (remaining < 1) {
    return Err(SpawnArgumentLimitExceeded)
  }
  let length = rawBoundedCStringLength(
    value: entry,
    maximum: HostSize(value: remaining),
  ).value
  // `strnlen == remaining` means the host entry has no terminator within the
  // explicit bound; never call an unbounded string primitive in that case.
  if (length < 0 || length >= remaining) {
    return Err(SpawnArgumentLimitExceeded)
  }
  let occupied = try length + 1 |> resultLib.mapErr(to: toArgumentLimitError)
  let nextScanned = try scannedBytes + occupied |> resultLib.mapErr(to: toArgumentLimitError)
  let overridden = hostEntryOverridden(entry: entry, overrides: overrides)
  let nextSelectedBytes = if (overridden == HostEntryOverridden) {
    produce selectedBytes
  } else {
    produce try selectedBytes + occupied |> resultLib.mapErr(to: toArgumentLimitError)
  }
  let nextSelectedCount = if (overridden == HostEntryOverridden) {
    produce selectedCount
  } else {
    produce try selectedCount + 1 |> resultLib.mapErr(to: toArgumentLimitError)
  }
  let nextIndex = try index + 1 |> resultLib.mapErr(to: toArgumentLimitError)
  return scanEnvironmentEntries(
    environment: environment,
    overrides: overrides,
    index: nextIndex,
    scannedBytes: nextScanned,
    selectedCount: nextSelectedCount,
    selectedBytes: nextSelectedBytes,
    reversedEntries: if (overridden == HostEntryOverridden) {
      produce reversedEntries
    } else {
      produce list.prepend(item: entry, onto: reversedEntries)
    },
    maximumBytes: maximumBytes,
  )
}

function hostEntryOverridden(
  entry: CStringStorage,
  overrides: List<SpawnEnvironmentEntry>,
): EnvironmentEntrySelection {
  return match overrides {
    [] => HostEntrySelected,
    [SpawnEnvironmentEntry(name, _), ...rest] => {
      let prefix = name + "="
      let matches = rawCStringPrefixEqual(
        left: entry,
        right: *prefix,
        count: HostSize(value: stringLib.utf8ByteLength(of: prefix)),
      ).value == 0
      produce if (matches) {
        produce HostEntryOverridden
      } else {
        produce hostEntryOverridden(entry: entry, overrides: rest)
      }
    },
  }
}

function fillCStringTable(
  values: List<String>,
  table: =CStringTable,
  owners: =OwnedCStrings,
): Result<=PreparedCStringTable, SpawnPreparationError> {
  return match values {
    [] => finishCStringTable(table: table, owners: owners),
    [value, ...rest] => match duplicateUnoCString(value: value) {
      Err(error) => {
        releaseCStringTable(table: table)
        releaseOwnedCStrings(strings: owners)
        produce Err(error)
      },
      Ok(=string) => match insertCString(table: table, string: string) {
        CStringInsertFailed(=table, =string, error) => {
          releaseOwnedCString(string: string)
          releaseCStringTable(table: table)
          releaseOwnedCStrings(strings: owners)
          produce Err(error)
        },
        CStringInserted(=table, =string) => fillCStringTable(
          values: rest,
          table: table,
          owners: MoreOwnedCStrings(string: string, rest: owners),
        ),
      },
    },
  }
}

/// Insert one pointer without transferring its pointee to the array. The
/// owner is consumed, destructured, and reconstructed explicitly, so both the
/// non-owning table and the exact same ownership fact are returned.
function insertCString(
  table: =CStringTable,
  string: =OwnedCString,
): =CStringInsertStep {
  let CStringTable(=storage, next, capacity) = table
  let OwnedCString(raw) = string
  if (next < 0 || next >= capacity) {
    return CStringInsertFailed(
      table: CStringTable(storage: storage, next: next, capacity: capacity),
      string: OwnedCString(storage: raw),
      error: SpawnArgumentLimitExceeded,
    )
  }
  setCStringArrayEntry(of: *storage, index: next, value: raw)
  let following = match next + 1 {
    Ok(value) => value,
    Err(_) => panic("CString table index overflow after checked capacity"),
  }
  return CStringInserted(
    table: CStringTable(
      storage: storage,
      next: following,
      capacity: capacity,
    ),
    string: OwnedCString(storage: raw),
  )
}

function finishCStringTable(
  table: =CStringTable,
  owners: =OwnedCStrings,
): Result<=PreparedCStringTable, SpawnPreparationError> {
  let CStringTable(=storage, next, capacity) = table
  if (next < 0 || next >= capacity) {
    releaseCStringArray(of: storage)
    releaseOwnedCStrings(strings: owners)
    return Err(SpawnArgumentLimitExceeded)
  }
  // Although allocation is zero-filled, write the terminator explicitly so
  // the source states the complete host contract.
  setCStringArrayEntry(
    of: *storage,
    index: next,
    value: nullCString,
  )
  return Ok(PreparedCStringTable(
    table: CStringTable(storage: storage, next: next, capacity: capacity),
    owners: owners,
  ))
}

function duplicateUnoCString(
  value: String,
): Result<=OwnedCString, SpawnPreparationError> {
  let raw = rawDuplicateUnoString(value: *value)
  let code = hostErrno.value
  return if (raw == nullCString) {
    produce Err(SpawnHostPreparationFailed(code: code))
  } else {
    produce Ok(OwnedCString(storage: raw))
  }
}

function duplicateHostCString(
  value: CStringStorage,
): Result<=OwnedCString, SpawnPreparationError> {
  let raw = rawDuplicateHostString(value: value)
  let code = hostErrno.value
  return if (raw == nullCString) {
    produce Err(SpawnHostPreparationFailed(code: code))
  } else {
    produce Ok(OwnedCString(storage: raw))
  }
}

function releasePreparedCStringTable(
  prepared: =PreparedCStringTable,
): void {
  let PreparedCStringTable(=table, =owners) = prepared
  releaseCStringTable(table: table)
  return releaseOwnedCStrings(strings: owners)
}

function releaseCStringTable(table: =CStringTable): void {
  let CStringTable(=storage, _, _) = table
  return releaseCStringArray(of: storage)
}

function releaseOwnedCString(string: =OwnedCString): void {
  let OwnedCString(storage) = string
  return rawFreeCString(storage: storage)
}

function releaseOwnedDescriptors(
  descriptors: =OwnedDescriptors,
  errors: List<Int>,
): List<Int> {
  return match descriptors {
    NoOwnedDescriptors => errors,
    MoreOwnedDescriptors(=descriptor, =rest) => {
      let OwnedDescriptor(raw) = descriptor
      let status = rawCloseDescriptor(descriptor: raw).value
      let code = hostErrno.value
      produce releaseOwnedDescriptors(
        descriptors: rest,
        errors: if (status == 0) {
          produce errors
        } else {
          produce list.prepend(item: code, onto: errors)
        },
      )
    },
  }
}

function releaseOwnedCStrings(strings: =OwnedCStrings): void {
  return match strings {
    NoOwnedCStrings => void,
    MoreOwnedCStrings(=string, =rest) => {
      releaseOwnedCString(string: string)
      produce releaseOwnedCStrings(strings: rest)
    },
  }
}

function hasNul(value: String): NulStatus {
  return if (stringLib.contains(
    of: value,
    substring: stringLib.fromCodePoint(of: 0),
  )) {
    produce NulPresent
  } else {
    produce NulAbsent
  }
}

function environmentNamesUnique(
  entries: List<SpawnEnvironmentEntry>,
  seen: List<String>,
): EnvironmentNameStatus {
  return match entries {
    [] => EnvironmentNamesUnique,
    [SpawnEnvironmentEntry(name, _), ...rest] => match stringIn(
      values: seen,
      wanted: name,
    ) {
      Some(_) => EnvironmentNameRepeated,
      None => environmentNamesUnique(
          entries: rest,
          seen: list.prepend(item: name, onto: seen),
        ),
    },
  }
}

function stringIn(values: List<String>, wanted: String): Option<String> {
  return match values {
    [] => None,
    [value, ...rest] => if (value == wanted) {
      produce Some(value)
    } else {
      produce stringIn(values: rest, wanted: wanted)
    },
  }
}

function toArgumentLimitError(error: ArithError): SpawnPreparationError {
  return match error {
    Overflow | DivisionByZero => SpawnArgumentLimitExceeded,
  }
}
