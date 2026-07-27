// ono:list — prepend (cons) for rebuilding lists.

import { freeze } from "../../runtime/ono_runtime.mjs";

export function prepend(item, onto) {
  return freeze([item, ...onto]);
}
