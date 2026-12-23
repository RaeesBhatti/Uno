import "posix:channel" as channel
import { type SendTicket, type ReceiveTicket, ChannelPair, Received, Sent } from "posix:channel"
import { type SystemError } from "posix:system"

function sendStr(ticket: SendTicket<String>): Result<Int, SystemError> {
  let =tx = try channel.claimSender(ticket: ticket)
  let =tx1 = match channel.trySend(sender: tx, value: "a string") {
    Sent(sender: =open) | SendFull(sender: =open) | SendTimedOut(sender: =open) | SendClosed(sender: =open) => open,
  }
  channel.closeSender(sender: tx1)
  return Ok(0)
}

function recvInt(ticket: ReceiveTicket<Int>): Result<Int, SystemError> {
  let =rx = try channel.claimReceiver(ticket: ticket)
  return match channel.tryReceive(receiver: rx) {
    Received(receiver: =open, value: value) => {
      channel.closeReceiver(receiver: open)
      produce Ok(value)
    },
    ReceiveEmpty(receiver: =open) | ReceiveTimedOut(receiver: =open) | ReceiveClosed(receiver: =open) => {
      channel.closeReceiver(receiver: open)
      produce Ok(0)
    },
  }
}

export function main(): Result<Int, SystemError> {
  let ChannelPair(sender: =tx, receiver: =rx) = try channel.create(capacity: 2)
  let st = channel.detachSender(sender: tx)
  let rt = channel.detachReceiver(receiver: rx)
  let _ = try sendStr(ticket: st)
  return recvInt(ticket: rt)
}
