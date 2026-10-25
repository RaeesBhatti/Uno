import "uno:list" as list

export function prefix(of: String, prefix: String): Option<String> {
  return if (of == prefix) { produce Some(of) } else { produce None }
}

export function nestedMatch(of: Option<String>, flag: Bool): List<String> {
  return match of {
    None => [],
    Some(value) => {
      let prefix = if (flag) { produce value } else { produce "other" }
      produce list.prepend(item: prefix, onto: [])
    },
  }
}

export function conditional(flag: Bool): List<String> {
  return if (flag) {
    let prefix = "first"
    produce list.prepend(item: prefix, onto: [])
  } else {
    let prefix = "second"
    produce list.prepend(item: prefix, onto: [])
  }
}

export function destructured(of: Option<String>): List<String> {
  return match of {
    None => [],
    Some(value) => {
      let Some(prefix) = Some(value)
      produce list.prepend(item: prefix, onto: [])
    },
  }
}

export function callback(over: List<String>): List<String> {
  return list.map(over: over, transform: (value) => {
    let prefix = value
    produce prefix
  })
}

export function patternArms(of: Option<String>): List<String> {
  let result = {
    match of {
      None => { produce "empty" },
      Some(prefix) => { produce prefix },
    }
  }
  return list.prepend(item: result, onto: [])
}

export function callable(of: String): List<String> {
  let result = {
    let prefix = (value: String) => value
    produce prefix(value: of)
  }
  return list.prepend(item: result, onto: [])
}
