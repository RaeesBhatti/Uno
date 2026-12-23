import "posix:sync" as sync
import { SnapshotPair } from "posix:sync"
import { type SystemError } from "posix:system"

export function main(): Result<Int, SystemError> {
  let SnapshotPair(writer: =writer, reader: reader) = try sync.createSnapshot(initial: [])
  let =writer1 = sync.publish(writer: writer, next: ["text"])
  sync.closeWriter(writer: writer1)
  let ints: List<Int> = sync.read(reader: reader)
  return Ok(match ints | [n, ..._] => n | [] => 0)
}
