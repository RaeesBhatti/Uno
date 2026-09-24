import "uno:schema" as schema
import { type Schema } from "uno:schema"

type Event =
  | Started
  | Stopped

let event: Schema<Event> = schema.shape({})
