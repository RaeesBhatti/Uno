import "uno:bytes" as bytes
import "uno:time/date" as date
import { Components, type Date } from "uno:time/date"
import "posix:clock" as clock
import "posix:io/fd" as stream
import { type CloseStep, StreamClosed, StreamCloseFailed } from "posix:io/fd"
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

function requireClosed(step: CloseStep): void {
  return match step {
    StreamClosed => void,
    StreamCloseFailed(error) => fail(message: "stream close failed: " + error.message),
  }
}

function streamProbe(unused: Int): Int {
  if (unused != 0) {
    return 1
  }

  return match stream.waitTimeout(milliseconds: 1000) {
    Err(_) => 2,
    Ok(timeout) => match stream.pipe(unused: 0) {
      Err(_) => 3,
      Ok(=pair) => {
        let Pipe(=read, =write) = pair
        let =duplicated = stream.duplicateWrite(stream: write)

        produce match duplicated {
          DuplicateWriteFailed(=remaining, _) => {
            requireClosed(step: stream.close(stream: remaining))
            requireClosed(step: stream.close(stream: read))

            produce 4
          },
          DuplicatedWrite(=remaining, =copy) => {
            requireClosed(step: stream.close(stream: copy))
            let =written = stream.write(stream: remaining, contents: bytes.fromUtf8(of: "x"))

            produce match written {
              StreamWriteProgress(=nextWrite, count) => {
                requireClosed(step: stream.close(stream: nextWrite))
                let =waited = stream.waitReadable(stream: read, timeout)

                produce match waited {
                  ReadStreamReady(=nextRead) => {
                    let =step = stream.read(stream: nextRead, maximumBytes: 1)
                    produce match step {
                      StreamData(=finalRead, contents) => {
                        requireClosed(step: stream.close(stream: finalRead))
                        produce count == 1 && bytes.toIntList(of: contents) == [120] ? 0 : 5
                      },
                      StreamEnd(=finalRead) => {
                        requireClosed(step: stream.close(stream: finalRead))
                        produce 6
                      },
                      StreamReadWouldBlock(=finalRead) => {
                        requireClosed(step: stream.close(stream: finalRead))
                        produce 7
                      },
                      StreamReadFailed(=finalRead, _) => {
                        requireClosed(step: stream.close(stream: finalRead))
                        produce 8
                      },
                    }
                  },
                  ReadStreamWaitTimedOut(=nextRead) => {
                    requireClosed(step: stream.close(stream: nextRead))
                    produce 9
                  },
                  ReadStreamWaitFailed(=nextRead, _) => {
                    requireClosed(step: stream.close(stream: nextRead))
                    produce 10
                  },
                }
              },
              StreamWriteWouldBlock(=nextWrite) => {
                requireClosed(step: stream.close(stream: nextWrite))
                requireClosed(step: stream.close(stream: read))

                produce 11
              },
              StreamWriteFailed(=nextWrite, _) => {
                requireClosed(step: stream.close(stream: nextWrite))
                requireClosed(step: stream.close(stream: read))

                produce 12
              },
            }
          },
        }
      },
    },
  }
}

function dateAndClockProbe(unused: Int): Int {
  if (unused != 0) {
    return 13
  }

  return match date.fromLocal(
    parts: Components(year: 2024, month: 0, day: 2, hour: 3, minute: 4, second: 5, millisecond: 6),
  ) {
    Err(_) => 17,
    Ok(local) => dateParts(local: local),
  }
}

function dateParts(local: Date): Int {
  return match clock.monotonicMilliseconds(unused: 0) {
    Err(_) => 14,
    Ok(_) => match clock.sleepMilliseconds(milliseconds: 0) {
      Err(_) => 15,
      Ok(_) => date.getFullYear(date: local) == 2024 && date.getMonth(date: local) == 0 && date.getDate(date: local) == 2 && date.getMilliseconds(date: local) == 6 ? 0 : 16,
    },
  }
}

export function main(): Int {
  let streamCode = streamProbe(unused: 0)
  if (streamCode != 0) {
    return streamCode
  }

  let dateCode = dateAndClockProbe(unused: 0)
  return dateCode == 0 ? 42 : dateCode
}
