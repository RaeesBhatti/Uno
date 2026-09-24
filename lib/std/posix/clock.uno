// posix:clock — POSIX wall time, monotonic time, and bounded sleeping.
// The extern surface exposes raw host facts only. Uno owns storage lifetime,
// checked conversion, interruption handling, and public errors.

import "uno:int" as int
import "posix:system" as system
import {
  type SystemError,
  SystemError,
  InvalidData,
  InvalidInput,
  ResourceLimit,
} from "posix:system"

export type Slept = | Slept

extern "<time.h>" for posix {
  type "int" as CInt(value: Int)
  type "long" as CLong(value: Int)
  type "time_t" as HostTime(value: Int)
  type "clockid_t" as ClockIdentity(value: Int)

  constant "CLOCK_REALTIME" as realtimeConstant: CInt
  constant "CLOCK_MONOTONIC" as monotonicConstant: CInt

  storage "struct timespec" as =TimespecStorage {
    zeroed as makeTimespec(): =TimespecStorage
    get "tv_sec" as seconds(of: *TimespecStorage): HostTime
    get "tv_nsec" as nanoseconds(of: *TimespecStorage): CLong
    end as releaseTimespec(of: =TimespecStorage): void
  }

  function "clock_gettime" as hostReadClock(
    clock: ClockIdentity,
    output: *TimespecStorage,
  ): CInt
}

extern "<poll.h>" for posix {
  type "int" as PollInt(value: Int)
  type "struct pollfd *" as PollDescriptors
  type "nfds_t" as DescriptorCount(value: Int)

  constant "NULL" as noPollDescriptors: PollDescriptors

  function "poll" as hostPoll(
    descriptors: PollDescriptors,
    count: DescriptorCount,
    timeoutMilliseconds: PollInt,
  ): PollInt
}

extern "<errno.h>" for posix {
  type "int" as ErrnoInt(value: Int)
  variable "errno" as hostErrno: ErrnoInt
  constant "EINTR" as interrupted: ErrnoInt
}

export function unixMilliseconds(unused: Int): Result<Int, SystemError> {
  return if (unused != 0) {
    produce Err(invalidUnused(operation: "clock.unixMilliseconds", value: unused))
  } else {
    produce readClock(
      clock: ClockIdentity(value: realtimeConstant.value),
      operation: "clock.unixMilliseconds",
    )
  }
}

export function monotonicMilliseconds(unused: Int): Result<Int, SystemError> {
  return if (unused != 0) {
    produce Err(invalidUnused(operation: "clock.monotonicMilliseconds", value: unused))
  } else {
    produce readClock(
      clock: ClockIdentity(value: monotonicConstant.value),
      operation: "clock.monotonicMilliseconds",
    )
  }
}

/// Sleep for 0 through 24 hours. EINTR handling uses a monotonic deadline, so
/// repeated signals cannot silently restart the complete requested duration.
export function sleepMilliseconds(milliseconds: Int): Result<Slept, SystemError> {
  if (milliseconds < 0 || milliseconds > 86400000) {
    return Err(SystemError(
      kind: InvalidInput,
      operation: "clock.sleepMilliseconds",
      subject: None,
      code: None,
      message: "milliseconds must be between 0 and 86400000",
    ))
  }
  if (milliseconds == 0) {
    return Ok(Slept)
  }
  return match monotonicMilliseconds(unused: 0) {
    Err(error) => Err(error),
    Ok(startedAt) => match addChecked(
      left: startedAt,
      right: milliseconds,
      operation: "clock.sleepMilliseconds",
    ) {
      Err(error) => Err(error),
      Ok(deadline) => sleepUntil(deadline: deadline, remaining: milliseconds),
    },
  }
}

function readClock(
  clock: ClockIdentity,
  operation: String,
): Result<Int, SystemError> {
  let =instant = makeTimespec()
  let status = hostReadClock(clock: clock, output: *instant).value
  let code = hostErrno.value
  if (status != 0) {
    releaseTimespec(of: instant)
    return Err(hostError(operation: operation, code: code))
  }
  let wholeSeconds = seconds(of: *instant).value
  let subsecondNanoseconds = nanoseconds(of: *instant).value
  releaseTimespec(of: instant)
  if (subsecondNanoseconds < 0 || subsecondNanoseconds >= 1000000000) {
    return Err(SystemError(
      kind: InvalidData,
      operation: operation,
      subject: None,
      code: None,
      message: "clock_gettime returned tv_nsec outside 0..<1000000000",
    ))
  }
  return match multiplyChecked(
    left: wholeSeconds,
    right: 1000,
    operation: operation,
  ) {
    Err(error) => Err(error),
    Ok(wholeMilliseconds) => match subsecondNanoseconds / 1000000 {
      Err(_) => Err(limitError(
        operation: operation,
        message: "host nanosecond conversion overflowed",
      )),
      Ok(fraction) => addChecked(
        left: wholeMilliseconds,
        right: fraction,
        operation: operation,
      ),
    },
  }
}

function sleepUntil(deadline: Int, remaining: Int): Result<Slept, SystemError> {
  if (remaining < 0 || remaining > 86400000) {
    return Err(SystemError(
      kind: InvalidData,
      operation: "clock.sleepMilliseconds",
      subject: None,
      code: None,
      message: "monotonic clock produced an invalid remaining duration",
    ))
  }
  let status = hostPoll(
    descriptors: noPollDescriptors,
    count: DescriptorCount(value: 0),
    timeoutMilliseconds: PollInt(value: remaining),
  ).value
  let code = hostErrno.value
  if (status == 0) {
    return Ok(Slept)
  }
  if (status > 0) {
    return Err(limitError(
      operation: "clock.sleepMilliseconds",
      message: "poll reported readiness without descriptors",
    ))
  }
  if (code != interrupted.value) {
    return Err(hostError(operation: "clock.sleepMilliseconds", code: code))
  }
  return match monotonicMilliseconds(unused: 0) {
    Err(error) => Err(error),
    Ok(now) => if (now >= deadline) {
      produce Ok(Slept)
    } else {
      produce match deadline - now {
        Err(_) => Err(limitError(
          operation: "clock.sleepMilliseconds",
          message: "monotonic deadline subtraction overflowed",
        )),
        Ok(nextRemaining) => sleepUntil(
          deadline: deadline,
          remaining: nextRemaining,
        ),
      }
    },
  }
}

function addChecked(
  left: Int,
  right: Int,
  operation: String,
): Result<Int, SystemError> {
  return match left + right {
    Ok(value) => Ok(value),
    Err(_) => Err(limitError(
      operation: operation,
      message: "host time is outside Uno's integer range",
    )),
  }
}

function multiplyChecked(
  left: Int,
  right: Int,
  operation: String,
): Result<Int, SystemError> {
  return match left * right {
    Ok(value) => Ok(value),
    Err(_) => Err(limitError(
      operation: operation,
      message: "host time is outside Uno's integer range",
    )),
  }
}

function invalidUnused(operation: String, value: Int): SystemError {
  return SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: Some(int.toString(of: value)),
    code: None,
    message: "unused must be 0",
  )
}

function limitError(operation: String, message: String): SystemError {
  return SystemError(
    kind: ResourceLimit,
    operation: operation,
    subject: None,
    code: None,
    message: message,
  )
}

function hostError(operation: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: operation + " failed with errno " + int.toString(of: code),
  )
}
