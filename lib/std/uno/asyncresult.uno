// uno:asyncresult — async AsyncResult helpers (pure Uno; no JS shim).

export async function map<T, U, E>(
  of: AsyncResult<T, E>,
  transform: (value: T) => U,
): AsyncResult<U, E> {
  let r = await of
  return match r {
    Ok(v) => Ok(transform(v)),
    Err(e) => Err(e),
  }
}

export async function mapErr<T, E, F>(
  of: AsyncResult<T, E>,
  to: (error: E) => F,
): AsyncResult<T, F> {
  let r = await of
  return match r {
    Ok(v) => Ok(v),
    Err(e) => Err(to(e)),
  }
}
