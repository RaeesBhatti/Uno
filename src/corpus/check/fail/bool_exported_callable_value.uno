// An exported function value has the same parameters as an exported function.
function firstOf<T>(enabled: T): List<T> {
  return [enabled]
}

export let configure: (enabled: Bool) => List<Bool> = firstOf
