// E0401: the expected Int input must also constrain the annotated lambda body.
export function wrong(seed: Int): String {
  let identity: (Int) => String = (value) => value
  return identity(value: seed)
}
