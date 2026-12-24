// End-to-end POSIX process and stream lifecycle coverage.
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:string"
import "uno:list"
import "posix:path"
import {
  type SystemError,
  SystemError,
  InvalidInput,
  PermissionDenied,
} from "posix:system"
import "posix:io/fd" as stream
import {
  type =ReadStream,
  type =WriteStream,
  type =Pipe,
  type =ChildOutputPipe,
  type =ChildPipeline,
  type WaitTimeout,
  StreamClosed,
  StreamCloseFailed,
  DuplicatedChildWrite,
  DuplicateChildWriteFailed,
  type CloseStep,
} from "posix:io/fd"
import "posix:process"
import {
  type =Process,
  type =Spawned,
  type ExitStatus,
  type Command,
  type Program,
  type Argument,
  type EnvironmentVariable,
  type RunTimeout,
  type OutputLimit,
  Command,
  BlockUntilExit,
  CheckWithoutBlocking,
  ChildProcess,
  ClosedInput,
  DiscardOutput,
  ExactEnvironment,
  AtDirectory,
  StandardIo,
  SpawnRequest,
  RunRequest,
  RunClosedInput,
  RunInput,
  WriteTo,
  ReadFrom,
  SpawnSucceeded,
  SpawnSucceededWithCleanupErrors,
  SpawnRejected,
  InteractiveSpawned,
  InteractiveSpawnedWithCleanupErrors,
  InteractiveSpawnRejected,
  Exited,
  ForceTermination,
  InheritEnvironment,
  InheritEnvironmentWith,
  InheritWorkingDirectory,
  NewProcessGroup,
} from "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

type ProbeError = | ProbeError

function requireClosed(step: CloseStep): void {
  return match step {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "stream close failed: " + error.message),
  }
}

function invalidInputResult<T>(
  result: Result<T, SystemError>,
  operation: String,
  subject: String,
): Int {
  return match result {
    Err(SystemError(InvalidInput, actualOperation, Some(actualSubject), None, _)) => {
      produce if (actualOperation == operation && actualSubject == subject) {
        produce 0
      } else {
        produce 1
      }
    },
    Err(_) => 1,
    Ok(_) => 1,
  }
}

function validationProbe(unused: Int): Int {
  if (unused != 0) { return 141 }
  let nul = "\u{0}"

  let emptyPath = invalidInputResult(
    result: path.fromString(value: ""),
    operation: "path.fromString",
    subject: "",
  )
  if (emptyPath != 0) { return 142 }

  let nulPathValue = "left" + nul + "right"
  let nulPath = invalidInputResult(
    result: path.fromString(value: nulPathValue),
    operation: "path.fromString",
    subject: nulPathValue,
  )
  if (nulPath != 0) { return 143 }

  let joined = match path.fromString(value: "/tmp") {
    Err(_) => 144,
    Ok(base) => match path.fromString(value: "uno-child") {
      Err(_) => 145,
      Ok(child) => match path.join(base: base, child: child) {
        Err(_) => 146,
        Ok(value) => if (path.display(path: value) == "/tmp/uno-child") {
          produce 0
        } else {
          produce 147
        },
      },
    },
  }
  if (joined != 0) { return joined }

  let absoluteJoin = match path.fromString(value: "/tmp") {
    Err(_) => 148,
    Ok(base) => match path.fromString(value: "/absolute") {
      Err(_) => 149,
      Ok(child) => invalidInputResult(
        result: path.join(base: base, child: child),
        operation: "path.join",
        subject: "/absolute",
      ),
    },
  }
  if (absoluteJoin != 0) { return 150 }

  let emptyProgram = invalidInputResult(
    result: process.searchPath(name: ""),
    operation: "process.searchPath",
    subject: "",
  )
  if (emptyProgram != 0) { return 151 }

  let separatedProgram = invalidInputResult(
    result: process.searchPath(name: "bin/tool"),
    operation: "process.searchPath",
    subject: "bin/tool",
  )
  if (separatedProgram != 0) { return 152 }

  let nulProgramValue = "to" + nul + "ol"
  let nulProgram = invalidInputResult(
    result: process.searchPath(name: nulProgramValue),
    operation: "process.searchPath",
    subject: nulProgramValue,
  )
  if (nulProgram != 0) { return 153 }

  let emptyArgument = match process.argument(value: "") {
    Err(_) => 154,
    Ok(_) => 0,
  }
  if (emptyArgument != 0) { return emptyArgument }

  let nulArgumentValue = "arg" + nul
  let nulArgument = invalidInputResult(
    result: process.argument(value: nulArgumentValue),
    operation: "process.argument",
    subject: nulArgumentValue,
  )
  if (nulArgument != 0) { return 155 }

  let emptyEnvironmentName = invalidInputResult(
    result: process.environmentVariable(name: "", value: "value"),
    operation: "process.environmentVariable",
    subject: "",
  )
  if (emptyEnvironmentName != 0) { return 156 }

  let equalsEnvironmentName = invalidInputResult(
    result: process.environmentVariable(name: "BAD=NAME", value: "value"),
    operation: "process.environmentVariable",
    subject: "BAD=NAME",
  )
  if (equalsEnvironmentName != 0) { return 157 }

  let nulEnvironmentName = "BAD" + nul
  let invalidEnvironmentName = invalidInputResult(
    result: process.environmentVariable(name: nulEnvironmentName, value: "value"),
    operation: "process.environmentVariable",
    subject: nulEnvironmentName,
  )
  if (invalidEnvironmentName != 0) { return 158 }

  let nulEnvironmentValue = "value" + nul
  let invalidEnvironmentValue = invalidInputResult(
    result: process.environmentVariable(name: "VALID", value: nulEnvironmentValue),
    operation: "process.environmentVariable",
    subject: "VALID",
  )
  if (invalidEnvironmentValue != 0) { return 159 }

  return match process.environmentVariable(name: "VALID", value: "") {
    Err(_) => 160,
    Ok(_) => 0,
  }
}

function reap(processValue: =Process): ExitStatus {
  return match process.wait(process: processValue, mode: BlockUntilExit) {
    Finished(status) => status,
    StillRunning(=next) => reap(processValue: next),
    WaitFailed(=next, _) => reap(processValue: next),
  }
}

function terminateAndReap(processValue: =Process): ExitStatus {
  return match process.signal(process: processValue, signal: ForceTermination) {
    ControlAccepted(=next) => reap(processValue: next),
    ControlFailed(=next, _) => reap(processValue: next),
  }
}

/// Stop a child whose probe already failed; its exit status is not the result.
function abandon(child: =Process): void {
  return match terminateAndReap(processValue: child) {
    Exited(_) => void,
    Signaled(_) => void,
  }
}

function closeInteractiveStreams(
  stdin: =WriteStream,
  stdout: =ReadStream,
  stderr: =ReadStream,
): Int {
  return match stream.close(stream: stdin) {
    StreamClosed => match stream.close(stream: stdout) {
      StreamClosed => match stream.close(stream: stderr) | StreamClosed => 0 | StreamCloseFailed(_) => 1,
      StreamCloseFailed(_) => match stream.close(stream: stderr) | StreamClosed => 1 | StreamCloseFailed(_) => 1,
    },
    StreamCloseFailed(_) => match stream.close(stream: stdout) {
      StreamClosed => match stream.close(stream: stderr) | StreamClosed => 1 | StreamCloseFailed(_) => 1,
      StreamCloseFailed(_) => match stream.close(stream: stderr) | StreamClosed => 1 | StreamCloseFailed(_) => 1,
    },
  }
}

function closeStreamPair(pair: =Pipe): Int {
  let Pipe(read: =read, write: =write) = pair
  return match stream.close(stream: read) {
    StreamClosed => match stream.close(stream: write) | StreamClosed => 0 | StreamCloseFailed(_) => 1,
    StreamCloseFailed(_) => match stream.close(stream: write) | StreamClosed => 1 | StreamCloseFailed(_) => 1,
  }
}

function closeChildPipeline(pair: =ChildPipeline): Int {
  let ChildPipeline(read: =read, write: =write) = pair
  return match stream.closeChildRead(stream: read) {
    StreamClosed => match stream.closeChildWrite(stream: write) | StreamClosed => 0 | StreamCloseFailed(_) => 1,
    StreamCloseFailed(_) => match stream.closeChildWrite(stream: write) | StreamClosed => 1 | StreamCloseFailed(_) => 1,
  }
}

function catCommand(unused: Int): Result<Command, ProbeError> {
  if (unused != 0) { return Err(ProbeError) }
  return match path.fromString(value: "/bin/cat") {
    Err(_) => Err(ProbeError),
    Ok(catPath) => Ok(Command(
      program: process.executable(path: catPath),
      arguments: [],
    )),
  }
}

function interactiveProbe(unused: Int): Int {
  return match catCommand(unused: unused) {
    Err(_) => 10,
    Ok(command) => match process.spawnInteractive(
      command: command,
      environment: InheritEnvironment,
      workingDirectory: InheritWorkingDirectory,
      family: NewProcessGroup,
    ) {
      InteractiveSpawnRejected(_) => 11,
      InteractiveSpawnedWithCleanupErrors(=interactive, _) => {
        let InteractiveProcess(
          process: =child,
          id: _,
          stdin: =stdin,
          stdout: =stdout,
          stderr: =stderr,
        ) = interactive
        if (closeInteractiveStreams(
          stdin: stdin,
          stdout: stdout,
          stderr: stderr,
        ) != 0) {
          fail(message: "interactive stream close failed")
        }
        abandon(child: child)
        produce 11
      },
      InteractiveSpawned(=interactive) => {
        let InteractiveProcess(
          process: =child,
          id: _,
          stdin: =stdin,
          stdout: =stdout,
          stderr: =stderr,
        ) = interactive
        let =written = stream.write(
          stream: stdin,
          contents: bytes.fromUtf8(of: "hello"),
        )
        produce match written {
          StreamWriteProgress(=nextStdin, count) => if (count != 5) {
            if (closeInteractiveStreams(
              stdin: nextStdin,
              stdout: stdout,
              stderr: stderr,
            ) != 0) {
              fail(message: "interactive stream close failed")
            }
            abandon(child: child)
            produce 12
          } else {
            requireClosed(step: stream.close(stream: nextStdin))
            let status = reap(processValue: child)
            let =read = stream.read(stream: stdout, maximumBytes: 64)
            produce match read {
              StreamData(=nextStdout, output) => {
                requireClosed(step: stream.close(stream: nextStdout))
                requireClosed(step: stream.close(stream: stderr))
                produce match status {
                  Exited(0) => if (bytes.toIntList(of: output) == [104, 101, 108, 108, 111]) {
                    produce 0
                  } else {
                    produce 13
                  },
                  _ => 14,
                }
              },
              StreamEnd(=nextStdout) => {
                requireClosed(step: stream.close(stream: nextStdout))
                requireClosed(step: stream.close(stream: stderr))
                produce 15
              },
              StreamReadWouldBlock(=nextStdout) => {
                requireClosed(step: stream.close(stream: nextStdout))
                requireClosed(step: stream.close(stream: stderr))
                produce 16
              },
              StreamReadFailed(=nextStdout, _) => {
                requireClosed(step: stream.close(stream: nextStdout))
                requireClosed(step: stream.close(stream: stderr))
                produce 17
              },
            }
          },
          StreamWriteWouldBlock(=nextStdin) => {
            if (closeInteractiveStreams(
              stdin: nextStdin,
              stdout: stdout,
              stderr: stderr,
            ) != 0) {
              fail(message: "interactive stream close failed")
            }
            abandon(child: child)
            produce 18
          },
          StreamWriteFailed(=nextStdin, _) => {
            if (closeInteractiveStreams(
              stdin: nextStdin,
              stdout: stdout,
              stderr: stderr,
            ) != 0) {
              fail(message: "interactive stream close failed")
            }
            abandon(child: child)
            produce 19
          },
        }
      },
    },
  }
}

function directProbe(unused: Int): Int {
  if (unused != 0) { return 29 }
  return match path.fromString(value: "/bin/sh") {
    Err(_) => 30,
    Ok(shellPath) => match path.fromString(value: "/tmp") {
      Err(_) => 31,
      Ok(directory) => match process.argument(value: "-c") {
        Err(_) => 32,
        Ok(flag) => match process.argument(value: "printf \"$UNO_TEST\"; pwd") {
          Err(_) => 33,
          Ok(script) => match process.environmentVariable(name: "UNO_TEST", value: "ok") {
            Err(_) => 34,
            Ok(variable) => match stream.childOutputPipe(unused: 0) {
              Err(_) => 35,
              Ok(=outputPipe) => {
                let ChildOutputPipe(
                  parent: =output,
                  child: =outputWriter,
                ) = outputPipe
                let =duplicated = stream.duplicateChildWrite(stream: outputWriter)
                produce match duplicated {
                  DuplicateChildWriteFailed(=original, _) => {
                    requireClosed(step: stream.closeChildWrite(stream: original))
                    requireClosed(step: stream.close(stream: output))
                    produce 36
                  },
                  DuplicatedChildWrite(
                    original: =stdoutWriter,
                    duplicate: =stderrWriter,
                  ) => {
                    let =request = SpawnRequest(
                      command: Command(
                        program: process.executable(path: shellPath),
                        arguments: [flag, script],
                      ),
                      environment: ExactEnvironment(variables: [variable]),
                      workingDirectory: AtDirectory(path: directory),
                      standardIo: StandardIo(
                        stdin: ClosedInput,
                        stdout: WriteTo(stream: stdoutWriter),
                        stderr: WriteTo(stream: stderrWriter),
                      ),
                      family: ChildProcess,
                    )
                    produce match process.spawn(request: request) {
                      SpawnRejected(_) => {
                        requireClosed(step: stream.close(stream: output))
                        produce 37
                      },
                      SpawnSucceededWithCleanupErrors(=spawned, _) => {
                        let Spawned(process: =child, id: _) = spawned
                        abandon(child: child)
                        requireClosed(step: stream.close(stream: output))
                        produce 37
                      },
                      SpawnSucceeded(=spawned) => {
                        let Spawned(process: =child, id: _) = spawned
                        let status = reap(processValue: child)
                        let =read = stream.read(stream: output, maximumBytes: 64)
                        produce match read {
                          StreamData(=next, bytesRead) => {
                            requireClosed(step: stream.close(stream: next))
                            produce match status {
                              Exited(0) => if (
                                bytes.toIntList(of: bytesRead)
                                  == [111, 107, 47, 116, 109, 112, 10]
                                || bytes.toIntList(of: bytesRead)
                                  == [111, 107, 47, 112, 114, 105, 118, 97, 116, 101, 47, 116, 109, 112, 10]
                              ) {
                                produce 0
                              } else {
                                produce 38
                              },
                              _ => 39,
                            }
                          },
                          StreamEnd(=next) => {
                            requireClosed(step: stream.close(stream: next))
                            produce 40
                          },
                          StreamReadWouldBlock(=next) => {
                            requireClosed(step: stream.close(stream: next))
                            produce 41
                          },
                          StreamReadFailed(=next, _) => {
                            requireClosed(step: stream.close(stream: next))
                            produce 42
                          },
                        }
                      },
                    }
                  },
                }
              },
            },
          },
        },
      },
    },
  }
}

function controlProbe(unused: Int): Int {
  if (unused != 0) { return 49 }
  return match path.fromString(value: "/bin/sleep") {
    Err(_) => 50,
    Ok(sleepPath) => match process.argument(value: "5") {
      Err(_) => 51,
      Ok(seconds) => {
        let =request = SpawnRequest(
          command: Command(
            program: process.executable(path: sleepPath),
            arguments: [seconds],
          ),
          environment: InheritEnvironment,
          workingDirectory: InheritWorkingDirectory,
          standardIo: StandardIo(
            stdin: ClosedInput,
            stdout: DiscardOutput,
            stderr: DiscardOutput,
          ),
          family: NewProcessGroup,
        )
        produce match process.spawn(request: request) {
          SpawnRejected(_) => 52,
          SpawnSucceededWithCleanupErrors(=spawned, _) => {
            let Spawned(process: =child, id: _) = spawned
            abandon(child: child)
            produce 52
          },
          SpawnSucceeded(=spawned) => {
            let Spawned(process: =child, id: _) = spawned
            let =checked = process.wait(
              process: child,
              mode: CheckWithoutBlocking,
            )
            produce match checked {
              Finished(_) => 53,
              WaitFailed(=next, _) => {
                abandon(child: next)
                produce 54
              },
              StillRunning(=next) => match process.signal(
                process: next,
                signal: ForceTermination,
              ) {
                ControlFailed(=remaining, _) => {
                  abandon(child: remaining)
                  produce 55
                },
                ControlAccepted(=terminating) => match reap(processValue: terminating) {
                  Signaled(_) => 0,
                  _ => 56,
                },
              },
            }
          },
        }
      },
    },
  }
}

function streamProbe(unused: Int): Int {
  if (unused != 0) { return 59 }
  return match stream.waitTimeout(milliseconds: 1000) {
    Err(_) => 60,
    Ok(timeout) => match stream.pipe(unused: 0) {
      Err(_) => 61,
      Ok(=pair) => {
        let Pipe(read: =read, write: =write) = pair
        let =written = stream.write(stream: write, contents: bytes.fromUtf8(of: "x"))
        produce match written {
          StreamWriteWouldBlock(=nextWrite) => {
            requireClosed(step: stream.close(stream: nextWrite))
            requireClosed(step: stream.close(stream: read))
            produce 62
          },
          StreamWriteFailed(=nextWrite, _) => {
            requireClosed(step: stream.close(stream: nextWrite))
            requireClosed(step: stream.close(stream: read))
            produce 63
          },
          StreamWriteProgress(=nextWrite, count) => {
            requireClosed(step: stream.close(stream: nextWrite))
            let =ready = stream.waitReadable(stream: read, timeout: timeout)
            produce match ready {
              ReadStreamWaitTimedOut(=nextRead) => {
                requireClosed(step: stream.close(stream: nextRead))
                produce 64
              },
              ReadStreamWaitFailed(=nextRead, _) => {
                requireClosed(step: stream.close(stream: nextRead))
                produce 65
              },
              ReadStreamReady(=nextRead) => {
                let =step = stream.read(stream: nextRead, maximumBytes: 1)
                produce match step {
                  StreamData(=finalRead, output) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    if (count == 1 && bytes.toIntList(of: output) == [120]) {
                      produce 0
                    } else {
                      produce 66
                    }
                  },
                  StreamEnd(=finalRead) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 67
                  },
                  StreamReadWouldBlock(=finalRead) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 68
                  },
                  StreamReadFailed(=finalRead, _) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 69
                  },
                }
              },
            }
          },
        }
      },
    },
  }
}

function spawnFailureProbe(unused: Int): Int {
  if (unused != 0) { return 79 }
  return match stream.waitTimeout(milliseconds: 1000) {
    Err(_) => 80,
    Ok(timeout) => spawnFailureProbeWithTimeout(timeout: timeout),
  }
}

function spawnFailureProbeWithTimeout(timeout: WaitTimeout): Int {
  return match path.fromString(value: "/definitely/not/an/uno/executable") {
    Err(_) => 81,
    Ok(missingPath) => match stream.childOutputPipe(unused: 0) {
      Err(_) => 82,
      Ok(=pair) => {
        let ChildOutputPipe(parent: =parentRead, child: =childWrite) = pair
        let =request = SpawnRequest(
          command: Command(
            program: process.executable(path: missingPath),
            arguments: [],
          ),
          environment: InheritEnvironment,
          workingDirectory: InheritWorkingDirectory,
          standardIo: StandardIo(
            stdin: ClosedInput,
            stdout: WriteTo(stream: childWrite),
            stderr: DiscardOutput,
          ),
          family: ChildProcess,
        )
        produce match process.spawn(request: request) {
          SpawnSucceeded(=unexpected) => {
            let Spawned(process: =child, id: _) = unexpected
            abandon(child: child)
            requireClosed(step: stream.close(stream: parentRead))
            produce 83
          },
          SpawnSucceededWithCleanupErrors(=unexpected, _) => {
            let Spawned(process: =child, id: _) = unexpected
            abandon(child: child)
            requireClosed(step: stream.close(stream: parentRead))
            produce 83
          },
          SpawnRejected(_) => {
            let =ready = stream.waitReadable(stream: parentRead, timeout: timeout)
            produce match ready {
              ReadStreamWaitTimedOut(=next) => {
                requireClosed(step: stream.close(stream: next))
                produce 84
              },
              ReadStreamWaitFailed(=next, _) => {
                requireClosed(step: stream.close(stream: next))
                produce 85
              },
              ReadStreamReady(=next) => {
                let =step = stream.read(stream: next, maximumBytes: 1)
                produce match step {
                  StreamEnd(=finalRead) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 0
                  },
                  StreamData(=finalRead, _) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 86
                  },
                  StreamReadWouldBlock(=finalRead) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 87
                  },
                  StreamReadFailed(=finalRead, _) => {
                    requireClosed(step: stream.close(stream: finalRead))
                    produce 88
                  },
                }
              },
            }
          },
        }
      },
    },
  }
}

function runProbe(unused: Int): Int {
  if (unused != 0) { return 89 }
  return match path.fromString(value: "/bin/sh") {
    Err(_) => 90,
    Ok(shellPath) => match process.argument(value: "-c") {
      Err(_) => 91,
      Ok(flag) => match process.argument(value: "cat; printf xyz >&2") {
        Err(_) => 92,
        Ok(script) => match process.runTimeout(milliseconds: 2000) {
          Err(_) => 93,
          Ok(timeout) => match process.outputLimit(bytes: 64) {
            Err(_) => 94,
            Ok(limit) => match process.runWithInput(
              command: Command(
                program: process.executable(path: shellPath),
                arguments: [flag, script],
              ),
              environment: InheritEnvironment,
              workingDirectory: InheritWorkingDirectory,
              input: bytes.u8List(of: [97, 0, 98]),
              timeout: timeout,
              stdoutLimit: limit,
              stderrLimit: limit,
            ) {
              Err(_) => 95,
              Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
                process: child,
                errors: errors,
                operation: "posix_process_lifecycle.runProbe",
              ),
              Ok(CompletedWithCleanupErrors(_, _)) => 189,
              Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 189,
              Ok(LimitExceeded(_, _, _)) => 96,
              Ok(Completed(Capture(Exited(0), stdout, stderr))) => if (
                bytes.toIntList(of: stdout) == [97, 0, 98]
                && bytes.toIntList(of: stderr) == [120, 121, 122]
              ) {
                produce 0
              } else {
                produce 97
              },
              Ok(Completed(_)) => 98,
            },
          },
        },
      },
    },
  }
}

function runLimitProbe(unused: Int): Int {
  if (unused != 0) { return 99 }
  return match path.fromString(value: "/bin/sleep") {
    Err(_) => 100,
    Ok(sleepPath) => match process.argument(value: "2") {
      Err(_) => 101,
      Ok(seconds) => match process.runTimeout(milliseconds: 20) {
        Err(_) => 102,
        Ok(timeout) => match process.outputLimit(bytes: 0) {
          Err(_) => 103,
          Ok(limit) => match process.run(request: RunRequest(
            command: Command(
              program: process.executable(path: sleepPath),
              arguments: [seconds],
            ),
            environment: InheritEnvironment,
            workingDirectory: InheritWorkingDirectory,
            input: RunClosedInput,
            timeout: timeout,
            stdoutLimit: limit,
            stderrLimit: limit,
          )) {
            Err(_) => 104,
            Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
              process: child,
              errors: errors,
              operation: "posix_process_lifecycle.runLimitProbe",
            ),
            Ok(CompletedWithCleanupErrors(_, _)) => 190,
            Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 190,
            Ok(Completed(_)) => 105,
            Ok(LimitExceeded(TimeLimitExceeded, _, _)) => 0,
            Ok(LimitExceeded(_, _, _)) => 106,
          },
        },
      },
    },
  }
}

function doubledBytes(value: Bytes, remaining: Int): Bytes {
  return if (remaining == 0) {
    produce value
  } else {
    produce doubledBytes(
      value: bytes.concat(left: value, right: value),
      remaining: match remaining - 1 | Ok(next) => next | Err(_) => 0,
    )
  }
}

/// The child fills stdout and stderr beyond ordinary pipe capacity before it
/// consumes stdin. A parent which writes all input before draining output
/// deadlocks; the nonblocking run loop must advance all three directions.
function runDuplexProbe(unused: Int): Int {
  if (unused != 0) { return 161 }
  return match path.fromString(value: "/bin/sh") {
    Err(_) => 162,
    Ok(shellPath) => match process.argument(value: "-c") {
      Err(_) => 163,
      Ok(flag) => match process.argument(
        value: "head -c 131072 /dev/zero; head -c 131072 /dev/zero >&2; cat",
      ) {
        Err(_) => 164,
        Ok(script) => match process.runTimeout(milliseconds: 5000) {
          Err(_) => 165,
          Ok(timeout) => match process.outputLimit(bytes: 300000) {
            Err(_) => 166,
            Ok(limit) => match process.runWithInput(
              command: Command(
                program: process.executable(path: shellPath),
                arguments: [flag, script],
              ),
              environment: InheritEnvironment,
              workingDirectory: InheritWorkingDirectory,
              input: doubledBytes(value: bytes.u8(of: 120), remaining: 17),
              timeout: timeout,
              stdoutLimit: limit,
              stderrLimit: limit,
            ) {
              Err(_) => 167,
              Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
                process: child,
                errors: errors,
                operation: "posix_process_lifecycle.runDuplexProbe",
              ),
              Ok(CompletedWithCleanupErrors(_, _)) => 191,
              Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 191,
              Ok(LimitExceeded(_, _, _)) => 168,
              Ok(Completed(Capture(Exited(0), stdout, stderr))) => if (
                bytes.length(of: stdout) == 262144
                && bytes.length(of: stderr) == 131072
              ) {
                produce 0
              } else {
                produce 169
              },
              Ok(Completed(Capture(Exited(_), _, _))) => 170,
              Ok(Completed(Capture(Signaled(_), _, _))) => 171,
            },
          },
        },
      },
    },
  }
}

function runOutputLimitProbe(unused: Int): Int {
  if (unused != 0) { return 171 }
  return match path.fromString(value: "/bin/sh") {
    Err(_) => 172,
    Ok(shellPath) => match process.argument(value: "-c") {
      Err(_) => 173,
      Ok(flag) => match process.argument(value: "printf abcdef") {
        Err(_) => 174,
        Ok(script) => match process.runTimeout(milliseconds: 2000) {
          Err(_) => 175,
          Ok(timeout) => match process.outputLimit(bytes: 3) {
            Err(_) => 176,
            Ok(limit) => match process.run(request: RunRequest(
              command: Command(
                program: process.executable(path: shellPath),
                arguments: [flag, script],
              ),
              environment: InheritEnvironment,
              workingDirectory: InheritWorkingDirectory,
              input: RunClosedInput,
              timeout: timeout,
              stdoutLimit: limit,
              stderrLimit: limit,
            )) {
              Err(_) => 177,
              Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
                process: child,
                errors: errors,
                operation: "posix_process_lifecycle.runOutputLimitProbe",
              ),
              Ok(CompletedWithCleanupErrors(_, _)) => 192,
              // Darwin may report EPERM when the isolated process group
              // disappears between the output-limit observation and killpg.
              // The explicit warning remains visible while the bounded wait
              // below has still reaped the owned child successfully.
              Ok(LimitExceededWithCleanupErrors(
                StdoutLimitExceeded,
                stdout,
                stderr,
                [SystemError(PermissionDenied, "process.signal", None, Some(1), _)],
              )) => if (
                bytes.toIntList(of: stdout) == [97, 98, 99]
                && bytes.length(of: stderr) == 0
              ) {
                produce 0
              } else {
                produce 179
              },
              Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 192,
              Ok(Completed(_)) => 178,
              Ok(LimitExceeded(StdoutLimitExceeded, stdout, stderr)) => if (
                bytes.toIntList(of: stdout) == [97, 98, 99]
                && bytes.length(of: stderr) == 0
              ) {
                produce 0
              } else {
                produce 179
              },
              Ok(LimitExceeded(_, _, _)) => 180,
            },
          },
        },
      },
    },
  }
}

/// Exercise the race where a child exits before its readiness observer has
/// finished registering. WNOWAIT must still wake the reactor without stealing
/// the later process.wait reap.
function runShortExitProbe(unused: Int): Int {
  if (unused != 0) { return 181 }
  return match path.fromString(value: "/usr/bin/true") {
    Err(_) => 182,
    Ok(truePath) => match process.runTimeout(milliseconds: 1000) {
      Err(_) => 183,
      Ok(timeout) => match process.outputLimit(bytes: 0) {
        Err(_) => 184,
        Ok(limit) => match process.run(request: RunRequest(
          command: Command(
            program: process.executable(path: truePath),
            arguments: [],
          ),
          environment: InheritEnvironment,
          workingDirectory: InheritWorkingDirectory,
          input: RunClosedInput,
          timeout: timeout,
          stdoutLimit: limit,
          stderrLimit: limit,
        )) {
          Err(_) => 185,
          Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
            process: child,
            errors: errors,
            operation: "posix_process_lifecycle.runShortExitProbe",
          ),
          Ok(CompletedWithCleanupErrors(_, _)) => 193,
          Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 193,
          Ok(LimitExceeded(_, _, _)) => 186,
          Ok(Completed(Capture(Exited(0), stdout, stderr))) => if (
            bytes.length(of: stdout) == 0 && bytes.length(of: stderr) == 0
          ) {
            produce 0
          } else {
            produce 187
          },
          Ok(Completed(_)) => 188,
        },
      },
    },
  }
}

function inheritedProbe(unused: Int): Int {
  if (unused != 0) { return 109 }
  return match path.fromString(value: "/usr/bin/true") {
    Err(_) => 110,
    Ok(truePath) => match process.runInherited(
      command: Command(
        program: process.executable(path: truePath),
        arguments: [],
      ),
      environment: InheritEnvironment,
      workingDirectory: InheritWorkingDirectory,
      family: ChildProcess,
    ) {
      Err(_) => 111,
      Ok(=statusStep) => match statusStep {
        RunStatusFinished(Exited(0)) => 0,
        RunStatusFinished(_) => 112,
        RunStatusWaitFailed(=remaining, _) => {
          abandon(child: remaining)
          produce 113
        },
        RunStatusFinishedWithCleanupErrors(_, _) => 194,
        RunStatusWaitFailedWithCleanupErrors(=remaining, error, errors) => process.abortAfterCleanupFailure(
          process: remaining,
          errors: list.prepend(item: error, onto: errors),
          operation: "posix_process_lifecycle.inheritedProbe",
        ),
      },
    },
  }
}

function inheritedOverridesProbe(unused: Int): Int {
  if (unused != 0) { return 114 }
  return match process.searchPath(name: "sh") {
    Err(_) => 115,
    Ok(shell) => match process.argument(value: "-c") {
      Err(_) => 116,
      Ok(flag) => match process.argument(
        value: "printf '%s|%s' \"$UNO_OVERRIDE\" \"${PATH:+path}\"",
      ) {
        Err(_) => 117,
        Ok(script) => match process.environmentVariable(
          name: "UNO_OVERRIDE",
          value: "child",
        ) {
          Err(_) => 118,
          Ok(variable) => match process.runTimeout(milliseconds: 2000) {
            Err(_) => 133,
            Ok(timeout) => match process.outputLimit(bytes: 64) {
              Err(_) => 134,
              Ok(limit) => match process.run(request: RunRequest(
                command: Command(program: shell, arguments: [flag, script]),
                environment: InheritEnvironmentWith(overrides: [variable]),
                workingDirectory: InheritWorkingDirectory,
                input: RunClosedInput,
                timeout: timeout,
                stdoutLimit: limit,
                stderrLimit: limit,
              )) {
                Err(_) => 135,
                Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
                  process: child,
                  errors: errors,
                  operation: "posix_process_lifecycle.inheritedOverridesProbe",
                ),
                Ok(CompletedWithCleanupErrors(_, _)) => 195,
                Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 195,
                Ok(LimitExceeded(_, _, _)) => 136,
                Ok(Completed(Capture(Exited(0), stdout, stderr))) => if (
                  bytes.toIntList(of: stdout)
                    == [99, 104, 105, 108, 100, 124, 112, 97, 116, 104]
                  && bytes.toIntList(of: stderr) == []
                ) {
                  produce duplicateOverrideProbe(
                    shell: shell,
                    flag: flag,
                    script: script,
                    variable: variable,
                    timeout: timeout,
                    limit: limit,
                  )
                } else {
                  produce 137
                },
                Ok(Completed(_)) => 138,
              },
            },
          },
        },
      },
    },
  }
}

function duplicateOverrideProbe(
  shell: Program,
  flag: Argument,
  script: Argument,
  variable: EnvironmentVariable,
  timeout: RunTimeout,
  limit: OutputLimit,
): Int {
  return match process.environmentVariable(name: "UNO_OVERRIDE", value: "other") {
    Err(_) => 139,
    Ok(other) => match process.run(request: RunRequest(
      command: Command(program: shell, arguments: [flag, script]),
      environment: InheritEnvironmentWith(overrides: [variable, other]),
      workingDirectory: InheritWorkingDirectory,
      input: RunClosedInput,
      timeout: timeout,
      stdoutLimit: limit,
      stderrLimit: limit,
    )) {
      Err(_) => 0,
      Ok(BoundedCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
        process: child,
        errors: errors,
        operation: "posix_process_lifecycle.duplicateOverrideProbe",
      ),
      Ok(Completed(_)) => 140,
      Ok(CompletedWithCleanupErrors(_, _)) => 140,
      Ok(LimitExceeded(_, _, _)) => 140,
      Ok(LimitExceededWithCleanupErrors(_, _, _, _)) => 140,
    },
  }
}

function pipelineProbe(unused: Int): Int {
  if (unused != 0) { return 119 }
  return match path.fromString(value: "/bin/echo") {
    Err(_) => 120,
    Ok(echoPath) => match path.fromString(value: "/usr/bin/tr") {
      Err(_) => 121,
      Ok(trPath) => match process.argument(value: "abc") {
        Err(_) => 122,
        Ok(message) => match process.argument(value: "a-z") {
          Err(_) => 123,
          Ok(lower) => match process.argument(value: "A-Z") {
            Err(_) => 124,
            Ok(upper) => match stream.childPipeline(unused: 0) {
              Err(_) => 125,
              Ok(=between) => match stream.childOutputPipe(unused: 0) {
                Err(_) => {
                  produce closeChildPipeline(pair: between) == 0 ? 126 : 127
                },
                Ok(=outputPair) => {
                  let ChildPipeline(read: =secondInput, write: =firstOutput) = between
                  let ChildOutputPipe(
                    parent: =parentOutput,
                    child: =secondOutput,
                  ) = outputPair
                  let =firstRequest = SpawnRequest(
                    command: Command(
                      program: process.executable(path: echoPath),
                      arguments: [message],
                    ),
                    environment: InheritEnvironment,
                    workingDirectory: InheritWorkingDirectory,
                    standardIo: StandardIo(
                      stdin: ClosedInput,
                      stdout: WriteTo(stream: firstOutput),
                      stderr: DiscardOutput,
                    ),
                    family: ChildProcess,
                  )
                  produce match process.spawn(request: firstRequest) {
                    SpawnRejected(_) => {
                      requireClosed(step: stream.closeChildRead(stream: secondInput))
                      requireClosed(step: stream.close(stream: parentOutput))
                      requireClosed(step: stream.closeChildWrite(stream: secondOutput))
                      produce 127
                    },
                    SpawnSucceededWithCleanupErrors(=firstSpawned, _) => {
                      let Spawned(process: =first, id: _) = firstSpawned
                      abandon(child: first)
                      requireClosed(step: stream.closeChildRead(stream: secondInput))
                      requireClosed(step: stream.close(stream: parentOutput))
                      requireClosed(step: stream.closeChildWrite(stream: secondOutput))
                      produce 127
                    },
                    SpawnSucceeded(=firstSpawned) => {
                      let Spawned(process: =first, id: _) = firstSpawned
                      let =secondRequest = SpawnRequest(
                        command: Command(
                          program: process.executable(path: trPath),
                          arguments: [lower, upper],
                        ),
                        environment: InheritEnvironment,
                        workingDirectory: InheritWorkingDirectory,
                        standardIo: StandardIo(
                          stdin: ReadFrom(stream: secondInput),
                          stdout: WriteTo(stream: secondOutput),
                          stderr: DiscardOutput,
                        ),
                        family: ChildProcess,
                      )
                      produce match process.spawn(request: secondRequest) {
                        SpawnRejected(_) => {
                          abandon(child: first)
                          requireClosed(step: stream.close(stream: parentOutput))
                          produce 128
                        },
                        SpawnSucceededWithCleanupErrors(=secondSpawned, _) => {
                          let Spawned(process: =second, id: _) = secondSpawned
                          abandon(child: first)
                          abandon(child: second)
                          requireClosed(step: stream.close(stream: parentOutput))
                          produce 128
                        },
                        SpawnSucceeded(=secondSpawned) => {
                          let Spawned(process: =second, id: _) = secondSpawned
                          let firstStatus = reap(processValue: first)
                          let secondStatus = reap(processValue: second)
                          let =read = stream.read(stream: parentOutput, maximumBytes: 16)
                          produce match read {
                            StreamData(=next, output) => {
                              requireClosed(step: stream.close(stream: next))
                              if (
                                firstStatus == Exited(code: 0)
                                && secondStatus == Exited(code: 0)
                                && bytes.toIntList(of: output) == [65, 66, 67, 10]
                              ) {
                                produce 0
                              } else {
                                produce 129
                              }
                            },
                            StreamEnd(=next) => {
                              requireClosed(step: stream.close(stream: next))
                              produce 130
                            },
                            StreamReadWouldBlock(=next) => {
                              requireClosed(step: stream.close(stream: next))
                              produce 131
                            },
                            StreamReadFailed(=next, _) => {
                              requireClosed(step: stream.close(stream: next))
                              produce 132
                            },
                          }
                        },
                      }
                    },
                  }
                },
              },
            },
          },
        },
      },
    },
  }
}

export function main(): Int {
  let validation = validationProbe(unused: 0)
  if (validation != 0) {
    return validation
  } else {
    let interactive = interactiveProbe(unused: 0)
    if (interactive != 0) {
      return interactive
    } else {
      let direct = directProbe(unused: 0)
      if (direct != 0) {
        return direct
      } else {
        let control = controlProbe(unused: 0)
        if (control != 0) {
          return control
        } else {
          let streamCode = streamProbe(unused: 0)
          if (streamCode != 0) {
            return streamCode
          } else {
            let spawnFailure = spawnFailureProbe(unused: 0)
            if (spawnFailure != 0) {
              return spawnFailure
            } else {
              let runCode = runProbe(unused: 0)
              if (runCode != 0) {
                return runCode
              } else {
                let limitCode = runLimitProbe(unused: 0)
                if (limitCode != 0) {
                  return limitCode
                } else {
                  let duplex = runDuplexProbe(unused: 0)
                  if (duplex != 0) {
                    return duplex
                  } else {
                    let outputLimit = runOutputLimitProbe(unused: 0)
                    if (outputLimit != 0) {
                      return outputLimit
                    } else {
                      let shortExit = runShortExitProbe(unused: 0)
                      if (shortExit != 0) {
                        return shortExit
                      } else {
                        let inherited = inheritedProbe(unused: 0)
                        if (inherited != 0) {
                          return inherited
                        } else {
                          let overrides = inheritedOverridesProbe(unused: 0)
                          if (overrides != 0) {
                            return overrides
                          } else {
                            return pipelineProbe(unused: 0)
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
