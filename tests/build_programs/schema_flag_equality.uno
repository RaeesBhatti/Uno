// `schema.flag` compares with `==` on every target, and never loses a value.
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import { JsonBool } from "uno:json_value"
import "uno:json" as json
import "uno:codec" as codec

type Switch = | On | Off | Broken

type Level = Level(value: Float)

type Device = Device(name: String, power: Switch)

let zeroes: Schema<Float> = schema.flag(whenTrue: 0.0, whenFalse: 1.0)
let levels: Schema<Level> = schema.flag(whenTrue: Level(value: 1.0), whenFalse: Level(value: 0.0))
let switches: Schema<Switch> = schema.flag(whenTrue: On, whenFalse: Off)
let equalSwitches: Schema<Switch> = schema.flag(whenTrue: On, whenFalse: On)
let equalZeroes: Schema<Float> = schema.flag(whenTrue: 0.0, whenFalse: -0.0)

let device: Schema<Device> = schema.shape({
  name: schema.required(values: schema.string),
  power: schema.required(values: equalSwitches),
})

export function main(): Int {
  // Equal values have equal encodings, whichever zero they hold.
  if (schema.encodeJson(value: -0.0, using: zeroes) != Ok("true")) { return 1 }
  if (schema.encodeValue(value: -0.0, using: zeroes) != Ok(JsonBool(true))) { return 2 }
  if (schema.encodeJson(value: 0.0, using: zeroes) != Ok("true")) { return 3 }
  if (schema.encodeJson(value: 1.0, using: zeroes) != Ok("false")) { return 4 }
  if (schema.encodeJson(value: Level(value: -0.0), using: levels) != Ok("false")) { return 5 }
  // Both values survive a round trip, and a third one does not encode.
  if (codec.decode(input: "true", using: json.codec(using: switches)) != Ok(On)) { return 6 }
  if (codec.decode(input: "false", using: json.codec(using: switches)) != Ok(Off)) { return 7 }
  if (schema.encodeJson(value: Off, using: switches) != Ok("false")) { return 8 }
  if (match schema.encodeJson(value: Broken, using: switches) { Ok(_) => true, Err(_) => false }) { return 9 }
  if (match schema.encodeValue(value: Broken, using: switches) { Ok(_) => true, Err(_) => false }) { return 10 }
  // Equal flag values would turn `false` into `true`, so nothing passes.
  if (match schema.decodeValue(value: JsonBool(false), using: equalSwitches) { Ok(_) => true, Err(_) => false }) { return 11 }
  if (match schema.decodeValue(value: JsonBool(true), using: equalSwitches) { Ok(_) => true, Err(_) => false }) { return 12 }
  if (match schema.encodeJson(value: On, using: equalSwitches) { Ok(_) => true, Err(_) => false }) { return 13 }
  if (match schema.encodeValue(value: On, using: equalSwitches) { Ok(_) => true, Err(_) => false }) { return 14 }
  if (match schema.encodeJson(value: 0.0, using: equalZeroes) { Ok(_) => true, Err(_) => false }) { return 15 }
  if (match codec.decode(input: "{\"name\":\"a\",\"power\":false}", using: json.codec(using: device)) { Ok(_) => true, Err(_) => false }) { return 16 }
  if (match codec.encode(value: Device(name: "a", power: On), using: json.codec(using: device)) { Ok(_) => true, Err(_) => false }) { return 17 }
  return 0
}
