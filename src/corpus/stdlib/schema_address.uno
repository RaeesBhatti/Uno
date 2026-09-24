import { type DecodeError } from "uno:core"
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:string"

export type City =
  | City(private value: String)

export type Address =
  | Address(city: City)

function decodeCity(value: String): Result<City, DecodeError> {
  if (string.length(of: value) > 0) {
    return Ok(City(value))
  }

  return Err(schema.decodeError(path: "", message: "expected non-empty city"))
}

function encodeCity(value: City): String {
  return value.value
}

let city: Schema<City> = schema.transform(from: schema.string, decode: decodeCity, encode: encodeCity)

export let address: Schema<Address> = schema.shape({ city: schema.required(values: city) })
