import "posix:channel" as channel
import { ChannelPair, Received, Sent } from "posix:channel"
import { type SystemError } from "posix:system"

export function main(): Result<Int, SystemError> {
  let ChannelPair(sender: =tx, receiver: =rx) = try channel.create(capacity: 2)
  let =tx1 = match channel.trySend(sender: tx, value: 4096) {
    Sent(sender: =open) | SendFull(sender: =open) | SendTimedOut(sender: =open) | SendClosed(sender: =open) => open,
  }
  channel.closeSender(sender: tx1)
  let text: String = match channel.tryReceive(receiver: rx) {
    Received(receiver: =open, value: value) => {
      channel.closeReceiver(receiver: open)
      produce value
    },
    ReceiveEmpty(receiver: =open) | ReceiveTimedOut(receiver: =open) | ReceiveClosed(receiver: =open) => {
      channel.closeReceiver(receiver: open)
      produce ""
    },
  }
  return Ok(text == "" ? 0 : 1)
}
