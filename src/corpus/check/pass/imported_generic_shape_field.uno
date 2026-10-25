import { type Context, Context } from "file:./imported_generic_shape_model.uno"

function read(input: Context<Int>): Int {
  input.marker
  return match input.state + 1 { Ok(value) => value, Err(_) => 0 }
}

export function main(): Int {
  return read(input: Context(state: 1, marker: 0))
}
