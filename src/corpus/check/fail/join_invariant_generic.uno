type File =
  | Reading(value: Int)
  | Done

type ReadOnly = { Reading } of File

type Sink<T> =
  | Sink(run: (item: T) => Int)

function readOnly(item: ReadOnly): Int {
  let Reading(value) = item
  return value
}

function readAny(item: File): Int {
  return match item | Reading(value) => value | Done => 0
}

export function main(): Int {
  let a: Sink<ReadOnly> = Sink(run: readOnly)
  let b: Sink<File> = Sink(run: readAny)

  return match [a, b] | [sink, ..._] => sink.run(item: Reading(value: 1)) | [] => 0
}
