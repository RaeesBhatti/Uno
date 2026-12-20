extern "<stdint.h>" for posix {
  type "int64_t" as I64(value: Int)
  storage "int64_t" array as =I64Array {
    zeroed as makeCells(capacity: Int): =I64Array
    get index as cell(of: *I64Array, index: Int): I64
    end as releaseCells(of: =I64Array): void
  }
}

function main(): Int {
  let =cells = makeCells(capacity: 8)
  let value = cell(of: *cells atBytes 48, index: 0)
  releaseCells(of: cells)

  return value.value
}
