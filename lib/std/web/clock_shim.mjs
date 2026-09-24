import { Ok, Err, shapeCtor } from "../../runtime/uno_runtime.mjs";

export function sleepMilliseconds(milliseconds) {
  const delay = Number(milliseconds);
  if (!Number.isSafeInteger(delay) || delay < 0 || delay > 3_600_000) {
    return Promise.resolve(Err(shapeCtor("ClockError", {
      message: "invalid browser timer duration",
    })));
  }
  return new Promise((resolve) => {
    globalThis.setTimeout(() => resolve(Ok(undefined)), delay);
  });
}
