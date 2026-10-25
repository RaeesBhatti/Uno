import "uno:list"
export function main(): Int {
  let items = [Some(1), None]
  let result = items |> list.map(transform: (item) => match item { None => 0, Some(value) => value })
  return match list.length(of: result) { Ok(value) => value, Err(_) => 0 }
}
