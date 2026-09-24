function f(o: Option<Int>): Result<Int, Unit> {
  return match o
    | Some(r) => Ok(r)
    | None => Err(Unit)
}
