// Pipeline / try illustration (no host fs — pure Result chain).
import { type DecodeError } from "uno:core"
import "uno:json"
import "uno:codec"
import "uno:schema"
import { type Schema } from "uno:schema"
import "uno:result"

type Config = Config(port: Int)
type ConfigError =
  | ParseError(error: DecodeError)
  | BadShape

let config: Schema<Config> = schema.shape({
  port: schema.required(values: schema.int),
})
let configJson = json.codec(using: config)

function loadConfig(raw: String): Result<Config, ConfigError> {
  let configValue = try codec.decode(input: raw, using: configJson)
    |> result.mapErr(
      to: (
        e,
      ) => {
        produce ParseError(error: e)
      },
    )
  return Ok(configValue)
}
