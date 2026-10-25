import "uno:list" as list

export function prefix(of: String): String {
  return of
}

export function wrong(of: String): List<String> {
  return {
    let prefix = of
    produce list.prepend(item: prefix, onto: [1])
  }
}
