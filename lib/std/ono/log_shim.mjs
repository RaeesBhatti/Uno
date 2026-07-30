import { nullaryCtor } from "../../runtime/ono_runtime.mjs";

const Logged = nullaryCtor("Logged");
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
