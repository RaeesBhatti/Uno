// A Uno `void` result is `null` in the web representation.
export function info(message) {
  console.log(message);
  return null;
}

export function warn(message) {
  console.warn(message);
  return null;
}

export function error(message) {
  console.error(message);
  return null;
}

export function debug(message) {
  console.debug(message);
  return null;
}
