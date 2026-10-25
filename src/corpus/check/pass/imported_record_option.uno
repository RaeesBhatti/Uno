import { type Box, Box } from "file:./imported_record_model.uno"
function read(box: Box): Int {
  return match box.value { None => 0, Some(value) => value }
}
export function main(): Int { return read(box: Box(value: Some(0))) }
