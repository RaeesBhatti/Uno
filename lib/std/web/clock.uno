// web:clock — bounded browser scheduling. The host owns the timer handle;
// Uno owns validation and observes an explicit asynchronous result.

export type ClockError = ClockError(message: String)

extern "./clock_shim.mjs" {
  function sleepMilliseconds as rawSleepMilliseconds(
    milliseconds: Int,
  ): AsyncResult<void, ClockError>
}

export async function sleepMilliseconds(
  milliseconds: Int,
): AsyncResult<void, ClockError> {
  if (milliseconds < 0 || milliseconds > 3600000) {
    return Err(ClockError(message: "milliseconds must be between 0 and 3600000"))
  }
  return await rawSleepMilliseconds(milliseconds: milliseconds)
}
