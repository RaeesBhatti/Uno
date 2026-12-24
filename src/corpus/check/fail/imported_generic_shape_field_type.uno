import { type Context, Context } from "file:../pass/imported_generic_shape_model.uno"

function read(input: Context<String>): Int {
  if (input.marker != 0) { return input.marker }
  return input.state
}

export function main(): Int { return read(input: Context(state: "wrong", marker: 0)) }
