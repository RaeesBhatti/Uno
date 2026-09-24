// Home module: construction and field access remain legal here.
export type Handle = Handle(private raw: Int)

export function create(raw: Int): Handle {
  return Handle(raw: raw)
}

export function value(of: Handle): Int {
  return of.raw
}
