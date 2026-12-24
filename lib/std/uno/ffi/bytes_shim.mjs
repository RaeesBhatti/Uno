// Web counterpart of the storage module's `rt:compiler/bytes` declaration, which
// native code calls only to report that `malloc` returned NULL. A web
// allocation throws instead of returning NULL, so nothing there calls it.
import { runtimeTrap } from "../../../runtime/uno_runtime.mjs";

export function adoptMallocStorage() {
  runtimeTrap("managed storage allocation failed");
}
