import "posix:channel" as channel
import { type =ChannelPair, ChannelPair, Received, Sent } from "posix:channel"
import "posix:sync" as sync
import { type =SnapshotPair, SnapshotPair } from "posix:sync"
import { type SystemError } from "posix:system"

export function main(): Result<Int, SystemError> {
  let =pair: =ChannelPair<String> = try channel.create(capacity: 2)
  let ChannelPair(sender: =tx, receiver: =rx) = pair
  let =tx1 = match channel.trySend(sender: tx, value: "ok") {
    Sent(sender: =open) | SendFull(sender: =open) | SendTimedOut(sender: =open) | SendClosed(sender: =open) => open,
  }
  channel.closeSender(sender: tx1)
  let received: String = match channel.tryReceive(receiver: rx) {
    Received(receiver: =open, value: value) => {
      channel.closeReceiver(receiver: open)
      produce value
    },
    ReceiveEmpty(receiver: =open) | ReceiveTimedOut(receiver: =open) | ReceiveClosed(receiver: =open) => {
      channel.closeReceiver(receiver: open)
      produce ""
    },
  }
  let =snap: =SnapshotPair<List<String>> = try sync.createSnapshot(initial: [])
  let SnapshotPair(writer: =writer, reader: reader) = snap
  let =writer1 = sync.publish(writer: writer, next: [received])
  sync.closeWriter(writer: writer1)
  let items: List<String> = sync.read(reader: reader)
  return Ok(match items | ["ok"] => 0 | _ => 1)
}
