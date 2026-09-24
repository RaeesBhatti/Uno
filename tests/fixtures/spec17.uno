// Spec §17-style showcase without host packages (no web/http / fs / timer).
import "uno:list"
import { Keep, Drop } from "uno:core"
import "uno:log"
import "uno:string"
import "uno:json"
import "uno:codec"
import "uno:schema"
import { type Schema } from "uno:schema"
import "uno:result"

type Row = Row(name: String, active: Bool)

type DemoError =
  | JsonFailed(message: String)
  | DecodeFailed(message: String)

let row: Schema<Row> = schema.shape({
  name: schema.required(values: schema.string),
  active: schema.required(values: schema.bool),
})
let usersJson = json.codec(using: schema.list(of: row))

function activeNames(of: List<Row>): List<String> {
  return of
    |> list.filter(where: (u) => u.active ? Keep : Drop)
    |> list.map(transform: (u) => u.name)
    |> list.sort(by: string.compare)
}

export function main(): Result<Int, DemoError> {
  let users = try codec.decode(
    input: "[{\"name\":\"ana\",\"active\":true},{\"name\":\"bo\",\"active\":false}]",
    using: usersJson,
  )
    |> result.mapErr(to: (e) => JsonFailed(message: "json: " + e.message))
  let names = activeNames(of: users)

  return match names {
    [] => {
      log.info(message: "nobody's here")
      produce Ok(0)
    },
    [only] => {
      log.info(message: `just ${only}`)
      produce Ok(0)
    },
    many => {
      let n = match list.length(of: many) {
        Ok(v) => v,
        Err(err) => {
          err
          produce 0
        },
      }
      log.info(message: `${n} users online`)

      produce Ok(0)
    },
  }
}

test "inactive users are excluded" {
  let out = [Row(name: "ana", active: true), Row(name: "bo", active: false)]
    |> list.filter(where: (u) => u.active ? Keep : Drop)
    |> list.map(transform: (u) => u.name)
  return if (!(out == ["ana"])) {
    produce panic("assertion failed")
  } else {
    produce true
  }
}
