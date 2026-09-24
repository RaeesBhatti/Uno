// Pipeline / try illustration (no host fs — pure Result chain).
import "uno:json"
import "uno:codec"
import "uno:schema"
import { type Schema } from "uno:schema"
import "uno:result"

type Config = Config(port: Int)
type ConfigError =
  | ParseError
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
        e
        produce ParseError
      },
    )
  return Ok(configValue)
}
