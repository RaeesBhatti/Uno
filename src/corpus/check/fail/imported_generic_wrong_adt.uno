import "file:./imported_generic_adt_lib.uno" as source

export function main(): Int {
  return match source.load() {
    Some(value) => value,
    None => 0,
  }
}
