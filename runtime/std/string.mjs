export function length(of) {
  // Unicode scalar count (approx via Array.from code points).
  return Array.from(of).length;
}

export function utf16Length(of) {
  return of.length;
}

export function slice(of, from, to) {
  const chars = Array.from(of);
  return chars.slice(from, to).join("");
}

export function compare(left, right) {
  if (left < right) return -1;
  if (left > right) return 1;
  return 0;
}

export function concat(left, right) {
  return left + right;
}

export function isEmpty(of) {
  return of.length === 0;
}
