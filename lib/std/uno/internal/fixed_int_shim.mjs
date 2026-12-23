// Representation bridges used only by portable fixed-width fallbacks. Web
// public APIs are replaced by their optimized `*.web.mjs` implementations,
// but keeping these identities valid makes the fallback module self-contained.
export function narrow(of) { return of; }
export function widen(of) { return of; }
export function toString(of) { return String(of); }
