import "uno:json" as json
import "uno:codec" as codec
import "uno:schema" as schema
import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"
import { type Schema } from "uno:schema"
import "file:./schema_domain.uno" as domain
import { type NonEmptyString, type Email } from "file:./schema_domain.uno"

type User = User(id: Int, name: NonEmptyString, email: Option<Email>)
type Group = Group(users: List<User>)
type Registry = Registry(scores: Dict<String, Int>)
type Presence = Presence(omitted: Option<String>, explicit: Option<String>)

// Deliberately not constructor order: lowering must restore id/name/email so
// positional nominal patterns have the same meaning after decoding.
let user: Schema<User> = schema.shape({
  email: schema.optional(values: domain.email),
  name: schema.required(values: domain.nonEmptyString),
  id: schema.required(values: schema.int),
})

let group: Schema<Group> = schema.shape({
  users: schema.required(values: schema.list(of: user)),
})

let scores: Schema<Dict<String, Int>> = schema.dict(values: schema.int)
let registry: Schema<Registry> = schema.shape({
  scores: schema.required(values: scores),
})
let presence: Schema<Presence> = schema.shape({
  omitted: schema.optional(values: schema.string),
  explicit: schema.required(values: schema.nullable(values: schema.string)),
})
let userJson = json.codec(using: user)
let groupJson = json.codec(using: group)
let scoresJson = json.codec(using: scores)
let registryJson = json.codec(using: registry)
let presenceJson = json.codec(using: presence)
let nullableIntsJson = json.codec(
  using: schema.list(of: schema.nullable(values: schema.int)),
)

function roundTrip(input: String): Int {
  let decoded = codec.decode(
    input: input,
    using: userJson,
  )
  return match decoded {
    Err(_) => 0,
    Ok(value) => match codec.encode(value: value, using: userJson) {
      Ok("{\"id\":42,\"name\":\"Ada\"}") => 1,
      Ok(_) => 0,
      Err(_) => 0,
    },
  }
}

function rejects(input: String, path: String): Int {
  return match codec.decode(input: input, using: userJson) {
    Err(error) => if (error.path == path) { produce 1 } else { produce 0 },
    Ok(_) => 0,
  }
}

function nestedListRoundTrip(source: String): Int {
  return match codec.decode(input: source, using: groupJson) {
    Err(_) => 0,
    Ok(value) => match codec.encode(value: value, using: groupJson) {
      Err(_) => 0,
      Ok(encoded) => if (encoded == source) { produce 1 } else { produce 0 },
    },
  }
}

function dictRoundTrip(source: String): Int {
  return match codec.decode(input: source, using: scoresJson) {
    Err(_) => 0,
    Ok(value) => match codec.encode(value: value, using: scoresJson) {
      Err(_) => 0,
      Ok(encoded) => if (encoded == source) { produce 1 } else { produce 0 },
    },
  }
}

function dictRejects(source: String, path: String): Int {
  return match codec.decode(input: source, using: scoresJson) {
    Err(error) => if (error.path == path) { produce 1 } else { produce 0 },
    Ok(_) => 0,
  }
}

function constructedDictOrder(unused: Int): Int {
  let value = dict.from(entries: [
    Entry(key: "10", value: 10),
    Entry(key: "2", value: 2),
    Entry(key: "alpha", value: 1),
  ])
  let encoded = match codec.encode(value: value, using: scoresJson) {
    Ok("{\"10\":10,\"2\":2,\"alpha\":1}") => 1,
    Ok(_) => 0,
    Err(_) => 0,
  }
  return if (unused == 0) { produce encoded } else { produce 0 }
}

function nestedDictRoundTrip(source: String): Int {
  return match codec.decode(input: source, using: registryJson) {
    Err(_) => 0,
    Ok(value) => match codec.encode(value: value, using: registryJson) {
      Err(_) => 0,
      Ok(encoded) => if (encoded == source) { produce 1 } else { produce 0 },
    },
  }
}

function nestedDictRejects(source: String, path: String): Int {
  return match codec.decode(input: source, using: registryJson) {
    Err(error) => if (error.path == path) { produce 1 } else { produce 0 },
    Ok(_) => 0,
  }
}

function presenceRoundTrip(source: String): Int {
  return match codec.decode(input: source, using: presenceJson) {
    Err(_) => 0,
    Ok(Presence(None, None)) => match codec.encode(
      value: Presence(omitted: None, explicit: None),
      using: presenceJson,
    ) {
      Ok("{\"explicit\":null}") => 1,
      Ok(_) => 0,
      Err(_) => 0,
    },
    Ok(_) => 0,
  }
}

function nullableListRoundTrip(source: String): Int {
  return match codec.decode(input: source, using: nullableIntsJson) {
    Err(_) => 0,
    Ok([Some(1), None, Some(2)]) => match codec.encode(
      value: [Some(1), None, Some(2)],
      using: nullableIntsJson,
    ) {
      Ok(encoded) => if (encoded == source) { produce 1 } else { produce 0 },
      Err(_) => 0,
    },
    Ok(_) => 0,
  }
}

export function main(): Int {
  if (roundTrip(input: "{\"id\":42,\"name\":\"Ada\"}") == 1
    && rejects(input: "{\"id\":1,\"name\":\"\"}", path: "name") == 1
    && rejects(input: "{\"id\":1}", path: "name") == 1
    && rejects(input: "{\"id\":9007199254740992,\"name\":\"A\"}", path: "id") == 1
    && rejects(input: "{\"id\":1,\"name\":\"A\",\"email\":null}", path: "email") == 1
    && rejects(input: "{\"id\":1,\"name\":\"A\",\"email\":\"invalid\"}", path: "email") == 1
    && rejects(input: "{\"id\":1,\"name\":\"A\",\"extra\":0}", path: "extra") == 1
    && rejects(input: "{\"id\":1,\"id\":2,\"name\":\"A\"}", path: "id") == 1
    && nestedListRoundTrip(
      source: "{\"users\":[{\"id\":1,\"name\":\"A\",\"email\":\"a@b\"}]}",
    ) == 1
    && dictRoundTrip(source: "{\"10\":10,\"2\":2,\"alpha\":1}") == 1
    && dictRoundTrip(source: "{}") == 1
    && dictRejects(source: "{\"ok\":1,\"bad\":\"x\"}", path: "bad") == 1
    && dictRejects(source: "{\"same\":1,\"same\":2}", path: "same") == 1
    && constructedDictOrder(unused: 0) == 1
    && nestedDictRoundTrip(source: "{\"scores\":{\"10\":10,\"2\":2}}") == 1
    && nestedDictRejects(
      source: "{\"scores\":{\"ok\":1,\"bad\":false}}",
      path: "scores.bad",
    ) == 1
    && presenceRoundTrip(source: "{\"explicit\":null}") == 1
    && nullableListRoundTrip(source: "[1,null,2]") == 1) {
    return 42
  } else {
    return 0
  }
}
