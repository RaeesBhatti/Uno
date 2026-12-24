// End-to-end validation for a subprocess whose three pipes are owned by the
// shared reactor. The test must leave no descriptor or child behind.
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "posix:net" as net
import {
  type =Reactor,
  type ReadChannel,
  type WriteChannel,
  type WaitTimeout,
  ChannelReadData,
  ChannelReadEnd,
  ChannelReadWouldBlock,
  ChannelReadFailed,
  ChannelWriteProgress,
  ChannelWriteWouldBlock,
  ChannelWriteFailed,
  Watching,
  WatchFailed,
  Ready,
  WaitTimedOut,
  ReactorWaitFailed,
  RegistrationClosed,
  RegistrationCloseFailed,
  ReactorClosed,
  WatchActive,
} from "posix:net"
import "posix:path" as path
import "posix:process" as process
import {
  type =Process,
  type =ReactiveProcess,
  type Command,
  Command,
  ReactiveProcess,
  ReactiveSpawned,
  ReactiveSpawnFailed,
  ReactiveSpawnCleanupFailed,
  InheritEnvironment,
  InheritWorkingDirectory,
  NewProcessGroup,
  ForceTermination,
  BlockUntilExit,
  Exited,
} from "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function failTest(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

function closeReactor(reactor: =Reactor): void {
  return match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => failTest(message: "reactor close failed: " + error.message),
  }
}

function closeRead(reactor: =Reactor, channel: ReadChannel): =Reactor {
  return match net.closeReadChannel(reactor: reactor, channel: channel) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
}

function closeWrite(reactor: =Reactor, channel: WriteChannel): =Reactor {
  return match net.closeWriteChannel(reactor: reactor, channel: channel) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
}

function terminateAndConsume(child: =Process): Int {
  let =controlled = match process.signal(
    process: child,
    signal: ForceTermination,
  ) {
    ControlAccepted(=next) => next,
    ControlFailed(=next, _) => next,
  }
  return match process.wait(process: controlled, mode: BlockUntilExit) {
    Finished(_) => 0,
    StillRunning(=next) => terminateAndConsume(child: next),
    WaitFailed(=next, _) => terminateAndConsume(child: next),
  }
}

function consumeNormally(child: =Process): Int {
  return match process.wait(process: child, mode: BlockUntilExit) {
    Finished(Exited(0)) => 0,
    Finished(_) => 1,
    StillRunning(=next) => consumeNormally(child: next),
    WaitFailed(=next, _) => {
      let cleanupCode = terminateAndConsume(child: next)
      produce if (cleanupCode == 0) { produce 1 } else { produce 2 }
    },
  }
}

function fail(
  reactor: =Reactor,
  child: =Process,
  stdin: WriteChannel,
  stdout: ReadChannel,
  stderr: ReadChannel,
  code: Int,
): Int {
  let =afterInput = closeWrite(reactor: reactor, channel: stdin)
  let =afterOutput = closeRead(reactor: afterInput, channel: stdout)
  let =afterError = closeRead(reactor: afterOutput, channel: stderr)
  closeReactor(reactor: afterError)
  let cleanupCode = terminateAndConsume(child: child)
  return if (cleanupCode == 0) { produce code } else { produce code }
}

function finish(
  reactor: =Reactor,
  child: =Process,
  stdout: ReadChannel,
  stderr: ReadChannel,
  output: Bytes,
): Int {
  let =afterOutput = closeRead(reactor: reactor, channel: stdout)
  let =afterError = closeRead(reactor: afterOutput, channel: stderr)
  let reactorCode = match net.close(reactor: afterError) {
    Ok(ReactorClosed) => 0,
    Err(_) => 1,
  }
  let processCode = consumeNormally(child: child)
  return if (reactorCode != 0) {
    produce 31
  } else if (processCode != 0) {
    produce 32
  } else if (bytes.toUtf8(of: output) == Some("reactive-process-ok")) {
    produce 0
  } else {
    produce 33
  }
}

function drainOutput(
  reactor: =Reactor,
  child: =Process,
  stdout: ReadChannel,
  stderr: ReadChannel,
  timeout: WaitTimeout,
  output: Bytes,
): Int {
  return match net.readChannel(
    reactor: reactor,
    channel: stdout,
    maximumBytes: 64,
  ) {
    ChannelReadData(=next, found) => drainOutput(
      reactor: next,
      child: child,
      stdout: stdout,
      stderr: stderr,
      timeout: timeout,
      output: bytes.concat(left: output, right: found),
    ),
    ChannelReadEnd(=next) => finish(
      reactor: next,
      child: child,
      stdout: stdout,
      stderr: stderr,
      output: output,
    ),
    ChannelReadWouldBlock(=next) => match net.wait(
      reactor: next,
      timeout: timeout,
    ) {
      Ready(=afterWait, _) => drainOutput(
        reactor: afterWait,
        child: child,
        stdout: stdout,
        stderr: stderr,
        timeout: timeout,
        output: output,
      ),
      WaitTimedOut(=afterWait) => failAfterInput(
        reactor: afterWait,
        child: child,
        stdout: stdout,
        stderr: stderr,
        code: 21,
      ),
      ReactorWaitFailed(=afterWait, _) => failAfterInput(
        reactor: afterWait,
        child: child,
        stdout: stdout,
        stderr: stderr,
        code: 22,
      ),
    },
    ChannelReadFailed(=next, _) => failAfterInput(
      reactor: next,
      child: child,
      stdout: stdout,
      stderr: stderr,
      code: 23,
    ),
  }
}

function failAfterInput(
  reactor: =Reactor,
  child: =Process,
  stdout: ReadChannel,
  stderr: ReadChannel,
  code: Int,
): Int {
  let =afterOutput = closeRead(reactor: reactor, channel: stdout)
  let =afterError = closeRead(reactor: afterOutput, channel: stderr)
  closeReactor(reactor: afterError)
  let cleanupCode = terminateAndConsume(child: child)
  return if (cleanupCode == 0) { produce code } else { produce code }
}

function afterInput(
  reactor: =Reactor,
  child: =Process,
  stdin: WriteChannel,
  stdout: ReadChannel,
  stderr: ReadChannel,
  timeout: WaitTimeout,
): Int {
  let =afterInput = closeWrite(reactor: reactor, channel: stdin)
  return drainOutput(
    reactor: afterInput,
    child: child,
    stdout: stdout,
    stderr: stderr,
    timeout: timeout,
    output: bytes.empty,
  )
}

function writeInput(
  reactor: =Reactor,
  child: =Process,
  stdin: WriteChannel,
  stdout: ReadChannel,
  stderr: ReadChannel,
  timeout: WaitTimeout,
  remaining: Bytes,
): Int {
  return if (bytes.length(of: remaining) == 0) {
    produce afterInput(
      reactor: reactor,
      child: child,
      stdin: stdin,
      stdout: stdout,
      stderr: stderr,
      timeout: timeout,
    )
  } else {
    produce match net.writeChannel(
      reactor: reactor,
      channel: stdin,
      contents: remaining,
    ) {
      ChannelWriteProgress(=next, count) => writeInput(
        reactor: next,
        child: child,
        stdin: stdin,
        stdout: stdout,
        stderr: stderr,
        timeout: timeout,
        remaining: bytes.slice(
          of: remaining,
          from: count,
          to: bytes.length(of: remaining),
        ),
      ),
      ChannelWriteWouldBlock(=next) => match net.wait(
        reactor: next,
        timeout: timeout,
      ) {
        Ready(=afterWait, _) => writeInput(
          reactor: afterWait,
          child: child,
          stdin: stdin,
          stdout: stdout,
          stderr: stderr,
          timeout: timeout,
          remaining: remaining,
        ),
        WaitTimedOut(=afterWait) => fail(
          reactor: afterWait,
          child: child,
          stdin: stdin,
          stdout: stdout,
          stderr: stderr,
          code: 15,
        ),
        ReactorWaitFailed(=afterWait, _) => fail(
          reactor: afterWait,
          child: child,
          stdin: stdin,
          stdout: stdout,
          stderr: stderr,
          code: 16,
        ),
      },
      ChannelWriteFailed(=next, _) => fail(
        reactor: next,
        child: child,
        stdin: stdin,
        stdout: stdout,
        stderr: stderr,
        code: 17,
      ),
    }
  }
}

function runProcess(
  reactor: =Reactor,
  child: =ReactiveProcess,
  timeout: WaitTimeout,
): Int {
  let ReactiveProcess(
    process: =authority,
    id: _,
    stdin: stdin,
    stdout: stdout,
    stderr: stderr,
  ) = child
  return match net.watchWriteChannel(
    reactor: reactor,
    channel: stdin,
    watch: WatchActive,
  ) {
    Watching(=next) => writeInput(
      reactor: next,
      child: authority,
      stdin: stdin,
      stdout: stdout,
      stderr: stderr,
      timeout: timeout,
      remaining: bytes.fromUtf8(of: "reactive-process-ok"),
    ),
    WatchFailed(=next, _) => fail(
      reactor: next,
      child: authority,
      stdin: stdin,
      stdout: stdout,
      stderr: stderr,
      code: 12,
    ),
  }
}

export function main(): Int {
  return match path.fromString(value: "/bin/cat") {
    Err(_) => 1,
    Ok(cat) => match net.capacity(maximumRegistrations: 3) {
      Err(_) => 2,
      Ok(capacity) => match net.waitTimeout(milliseconds: 1000) {
        Err(_) => 3,
        Ok(timeout) => match net.create(capacity: capacity) {
          Err(_) => 4,
          Ok(=reactor) => match process.spawnReactive(
            reactor: reactor,
            command: Command(
              program: process.executable(path: cat),
              arguments: [],
            ),
            environment: InheritEnvironment,
            workingDirectory: InheritWorkingDirectory,
            family: NewProcessGroup,
          ) {
            ReactiveSpawnFailed(=next, _) => {
              closeReactor(reactor: next)
              produce 5
            },
            ReactiveSpawnCleanupFailed(=next, =child, errors) => {
              closeReactor(reactor: next)
              produce process.abortAfterCleanupFailure(
                process: child,
                errors: errors,
                operation: "reactive_process.spawn",
              )
            },
            ReactiveSpawned(=next, =child) => runProcess(
              reactor: next,
              child: child,
              timeout: timeout,
            ),
          },
        },
      },
    },
  }
}
