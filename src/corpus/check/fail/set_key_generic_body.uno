import "uno:set" as set
import "uno:list" as list

function count<T>(key: T): Int {
  let s = set.insert(set: set.from(items: []), item: key)
  return match list.length(of: set.toList(set: s)) | Ok(n) => n | Err(_) => 0
}

export function main(): Int {
  return count(key: 1.5)
}
