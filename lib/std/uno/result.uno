// uno:result — Result helpers.

export function map<T, U, E>(of: Result<T, E>, transform: (T) => U): Result<U, E> {
  let v = try of
  return Ok(transform(v))
}

export function mapErr<T, E, F>(of: Result<T, E>, to: (E) => F): Result<T, F> {
  return match of | Ok(v) => Ok(v) | Err(e) => Err(to(e))
}
