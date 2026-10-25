// A user field named tag must coexist with the backend's ADT identity.
type Tagged = WithoutTag | Tagged(tag: String, constructor: String)

function createTagged(tag: String, constructor: String): Tagged {
  return Tagged(tag: tag, constructor: constructor)
}

export function main(): Int {
  let value = createTagged(tag: "user value", constructor: "ordinary data")
  let projected = match value {
    Tagged(tag: text, constructor: constructorValue) => if (constructorValue == "ordinary data") {
      produce text
    } else {
      produce panic("constructor field changed its value")
    },
    WithoutTag => panic("the tagged value changed constructor"),
  }
  if (projected != "user value") {
    return 1
  }
  return 0
}
