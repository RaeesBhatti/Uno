// uno:option — Option helpers.

export function map<T, U>(of: Option<T>, transform: (value: T) => U): Option<U> {
  return match of | None => None | Some(v) => Some(transform(value: v))
}

/// Presence as Bool — used by `if` / `!` / `&&` / `||` (R-TOBOOL).
/// `Some` is true; `None` is false.
export function toBool<T>(of: Option<T>): Bool {
  return match of {
    Some(_) => true,
    None => false,
  }
}
