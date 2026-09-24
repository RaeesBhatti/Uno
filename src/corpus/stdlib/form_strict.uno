import "uno:form" as form

export function main(): Int {
  let unicode = form.decodeComponentStrict(s: "caf%C3%A9+au+lait")
  let malformed = form.decodeComponentStrict(s: "broken%2")
  let nonHex = form.decodeComponentStrict(s: "broken%GG")
  return match unicode {
    Ok(value) => if (value == "café au lait" &&
      match malformed | Err(_) => true | Ok(_) => false &&
      match nonHex | Err(_) => true | Ok(_) => false) {
      produce 0
    } else {
      produce 1
    },
    Err(_) => 2,
  }
}
