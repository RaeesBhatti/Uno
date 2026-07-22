import { Ok } from "../ono_runtime.mjs";

// Timer handle: { id } where id is a Node timeout handle.

export function sleep(ms) {
  return new Promise((resolve) => {
    setTimeout(() => resolve(Ok(true)), ms);
  });
}

export function after(ms, run) {
  const id = setTimeout(() => {
    Promise.resolve(run()).catch(() => {});
  }, ms);
  return { id };
}

export function cancel(of) {
  if (of && of.id !== undefined) {
    clearTimeout(of.id);
  }
  return true;
}
