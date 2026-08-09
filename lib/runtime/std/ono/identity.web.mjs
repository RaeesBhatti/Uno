import { nullaryCtor } from "../../ono_runtime.mjs";

const SameIdentity = nullaryCtor("SameIdentity");
const DifferentIdentity = nullaryCtor("DifferentIdentity");

export function rawFresh(_unused) {
  // Generic Ono equality structurally compares objects. A private Symbol
  // keeps two otherwise empty opaque identities observably distinct there as
  // well as through rawSame, without exposing an address or numeric counter.
  return Object.freeze({ token: Symbol("OnoIdentity") });
}

export function rawSame(left, right) {
  return left === right;
}

export function fresh() {
  return rawFresh(0);
}

export function compare(left, right) {
  return rawSame(left, right) ? SameIdentity : DifferentIdentity;
}
