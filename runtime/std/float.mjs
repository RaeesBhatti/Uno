export const nan = Number.NaN;
export const infinity = Number.POSITIVE_INFINITY;

export function toString(of) {
  if (Number.isNaN(of)) return "NaN";
  if (of === Infinity) return "Infinity";
  if (of === -Infinity) return "-Infinity";
  return String(of);
}

export function isNaN(of) {
  return Number.isNaN(of);
}
