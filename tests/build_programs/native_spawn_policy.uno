// The runner supplies deliberately inheritable descriptors and an external
// child that inspects actual descriptors, signal dispositions and masks.
import "posix:env" as env
import "posix:path" as path
import "posix:process" as process
import {
  type =Process,
  type ProcessFamily,
  type Program,
  Command,
  SpawnRequest,
  StandardIo,
  InheritEnvironment,
  InheritWorkingDirectory,
  InheritInput,
  InheritOutput,
  ChildProcess,
  NewProcessGroup,
  SpawnSucceeded,
  SpawnSucceededWithCleanupErrors,
  SpawnRejected,
  Spawned,
  BlockUntilExit,
  StillRunning,
  Finished,
  WaitFailed,
  Exited,
  Signaled,
} from "posix:process"
import { type RawDescriptor } from "posix:ffi/descriptor"
import { type HostInt } from "posix:ffi/memory"
import "uno:log"

type TestFailure = TestFailure(message: String)

extern "<fcntl.h>" for posix {
  constant "F_GETFD" as getDescriptorFlags: HostInt
  constant "3" as inheritedDescriptor: RawDescriptor
  constant "200" as highInheritedDescriptor: RawDescriptor
  variadic function "fcntl" as getFlags(
    descriptor: RawDescriptor,
    command: HostInt,
  ): HostInt
}

extern "<signal.h>" for posix {
  constant "SIGPIPE" as brokenPipeSignal: HostInt
}

function checks(): Result<Int, TestFailure> {
  let probePath = match env.get(name: "UNO_SPAWN_POLICY_PROBE") {
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(None) => try Err(TestFailure(message: "native spawn policy probe path is required")),
    Ok(Some(value)) => value,
  }
  let probe = process.executable(path: match path.fromString(value: probePath) {
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(value) => value,
  })
  let lowFlags = getFlags(descriptor: inheritedDescriptor, command: getDescriptorFlags).value
  let highFlags = getFlags(descriptor: highInheritedDescriptor, command: getDescriptorFlags).value
  if (lowFlags != 0 || highFlags != 0) {
    return Ok(10)
  }
  let ordinary = try spawnProbe(program: probe, mode: "ordinary", family: ChildProcess)
  if (ordinary != 0) { return Ok(ordinary) }
  let group = try spawnProbe(program: probe, mode: "group", family: NewProcessGroup)
  if (group != 0) { return Ok(group) }
  let signal = try spawnProbe(program: probe, mode: "signal", family: ChildProcess)
  if (signal != 0) { return Ok(signal) }
  return Ok(if (
    getFlags(descriptor: inheritedDescriptor, command: getDescriptorFlags).value == lowFlags
    && getFlags(descriptor: highInheritedDescriptor, command: getDescriptorFlags).value == highFlags
  ) { produce 0 } else { produce 11 })
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}

function spawnProbe(program: Program, mode: String, family: ProcessFamily): Result<Int, TestFailure> {
  let argument = match process.argument(value: mode) {
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(value) => value,
  }
  return Ok(match process.spawn(request: SpawnRequest(
    command: Command(program: program, arguments: [argument]),
    environment: InheritEnvironment,
    workingDirectory: InheritWorkingDirectory,
    standardIo: StandardIo(
      stdin: InheritInput,
      stdout: InheritOutput,
      stderr: InheritOutput,
    ),
    family: family,
  )) {
    SpawnRejected(error) => try Err(TestFailure(message: error.message)),
    SpawnSucceededWithCleanupErrors(=spawned, errors) => {
      let Spawned(process: =child, id: _) = spawned
      produce process.abortAfterCleanupFailure(
        process: child,
        errors: errors,
        operation: "native_spawn_policy.spawn",
      )
    },
    SpawnSucceeded(=spawned) => {
      let Spawned(process: =child, id: _) = spawned
      produce finish(child: child, mode: mode)
    },
  })
}

function finish(child: =Process, mode: String): Int {
  return match process.wait(process: child, mode: BlockUntilExit) {
    StillRunning(=next) => process.abortAfterCleanupFailure(
      process: next,
      errors: [],
      operation: "native_spawn_policy.blocking wait returned StillRunning",
    ),
    WaitFailed(=next, error) => process.abortAfterCleanupFailure(
      process: next,
      errors: [error],
      operation: "native_spawn_policy.wait",
    ),
    Finished(Exited(code)) => if (mode == "signal") { produce 12 } else { produce code },
    Finished(Signaled(signal)) => if (mode == "signal" && signal == brokenPipeSignal.value) {
      produce 0
    } else { produce 13 },
  }
}
