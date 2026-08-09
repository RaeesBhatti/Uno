import { nullaryCtor } from "../../ono_runtime.mjs";

// Logged is a nullary ADT (R-NO-PROP), not a Bool brand.
export const Logged = nullaryCtor("Logged");

export function info(message) {
  console.log(message);
  return Logged;
}

export function warn(message) {
  console.warn(message);
  return Logged;
}

export function error(message) {
  console.error(message);
  return Logged;
}

export function debug(message) {
  console.debug(message);
  return Logged;
}
