// E0311: the published signature cannot infer a return from a later declaration.
function first(seed: Int) { return later(seed: seed) }
function later(seed: Int): Int { return seed }
export function wrong(seed: Int): String { return first(seed: seed) }
