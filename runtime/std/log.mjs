// Logged brand erases to true (R-ALIGN-8).
export function info(message) {
  console.log(message);
  return true;
}

export function warn(message) {
  console.warn(message);
  return true;
}

export function error(message) {
  console.error(message);
  return true;
}

export function debug(message) {
  console.debug(message);
  return true;
}
