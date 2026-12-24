import "posix:channel" as channel
import {
  type =ChannelPair, type =Receiver, type =ReceiveStep, type =Sender, type =SendStep, type ReceiveTicket, type SendTicket,
} from "posix:channel"
import "posix:clock" as clock
import { Slept } from "posix:clock"
import "posix:net/http" as httpServer
import { type =Server, HttpRequest } from "posix:net/http"
import "posix:io" as io
import "posix:net" as net
import { type =Reactor, type ReadChannel, ReadChannelReady, HungUp } from "posix:net"
import "posix:parallel" as parallel
import { type =ThreadPool } from "posix:parallel"
import "posix:net/tcp" as socket
import { type =Socket } from "posix:net/tcp"
import "posix:io/fd" as streams
import { type WaitTimeout } from "posix:io/fd"
import "posix:sync" as sync
import { type =CancelPair, type CancelToken, type =SnapshotPair, type SnapshotReader, type =SnapshotWriter, Cancelled, NotCancelled } from "posix:sync"
import { type SystemError, InvalidInput, ResourceLimit } from "posix:system"
import "posix:thread" as osThread
import { type =Thread } from "posix:thread"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:http" as http
import { type Response, Close } from "uno:http"
import "uno:list" as list
import "posix:process"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

extern "<dirent.h>" for posix {
  type "DIR *" as Directory
  type "struct dirent *" as DirectoryEntry
  type "int" as CInt(value: Int)
  constant "NULL" as noDirectory: Directory
  constant "NULL" as noEntry: DirectoryEntry
  function "opendir" as openDirectory(path: *String): Directory
  function "readdir" as nextEntry(directory: Directory): DirectoryEntry
  function "closedir" as closeDirectory(directory: Directory): CInt
}

type Check = Passed | Failed

export function main(): Int {
  let before = descriptorCount()
  if (cancelWakesReactors() != Passed) { return 1 }
  if (snapshotsStayWhole() != Passed) { return 2 }
  if (channelReportsEveryState() != Passed) { return 3 }
  if (closingReleasesWaiters() != Passed) { return 4 }
  if (manyProducers() != Passed) { return 5 }
  if (channelWakesReactor() != Passed) { return 6 }
  if (ticketsAreClaimedOnce() != Passed) { return 7 }
  if (droppedTicketsClose() != Passed) { return 8 }
  if (serversStopOnCancel() != Passed) { return 9 }
  if (poolRunsBatches() != Passed) { return 10 }
  return descriptorCount() == before ? 0 : 11
}

// Two threads each wait in their own reactor; one cancel wakes both.
function cancelWakesReactors(): Check {
  let CancelPair(source: =source, token: token) = newCancel()
  let =readyPair: =ChannelPair<Int> = newChannel(capacity: 2)
  let ChannelPair(sender: =ready, receiver: =waiting) = readyPair
  let SenderPair(sender: =one, clone: =two) = channel.cloneSender(sender: ready)
  let firstReady = channel.detachSender(sender: one)
  let secondReady = channel.detachSender(sender: two)
  let =first = start(name: "cancel-1", run: () => waitForCancel(token: token, ready: firstReady))
  let =second = start(name: "cancel-2", run: () => waitForCancel(token: token, ready: secondReady))
  let bothWaiting = total(receiver: waiting, sum: 0, count: 0)
  let early = sync.isCancelled(token: token)
  let =cancelled = sync.cancel(source: sync.cancel(source: source))
  let firstWoke = finish(thread: first)
  let secondWoke = finish(thread: second)
  let =latePair: =ChannelPair<Int> = newChannel(capacity: 1)
  let ChannelPair(sender: =lateReady, receiver: =lateWaiting) = latePair
  let lateWoke = waitForCancel(token: token, ready: channel.detachSender(sender: lateReady))
  channel.closeReceiver(receiver: lateWaiting)
  sync.closeCancel(source: cancelled)
  return bothWaiting == Total(sum: 2, count: 2) && early == NotCancelled && sync.isCancelled(token: token) == Cancelled
    && firstWoke == Passed && secondWoke == Passed && lateWoke == Passed ? Passed : Failed
}

function waitForCancel(token: CancelToken, ready: SendTicket<Int>): Check {
  let =stream = match sync.cancelWakeupStream(token: token) {
    Ok(=opened) => opened,
    Err(error) => fail(message: inspect(error)),
  }
  return match net.adoptRead(reactor: newReactor(), stream: stream) {
    ReadChannelAdoptFailed(reactor: =unused, stream: =unadopted, error: error) => fail(message: inspect(error)),
    ReadChannelAdopted(reactor: =reactor, channel: input) => {
      notify(ticket: ready, value: 1)
      produce match net.wait(reactor: reactor, timeout: expect(result: net.waitTimeout(milliseconds: 20000))) {
        Ready(reactor: =next, event: event) => {
          stopReactor(reactor: next, input: input)
          produce match event {
            ReadChannelReady(channel: _, closed: HungUp) => Passed,
            _ => Failed,
          }
        },
        WaitTimedOut(reactor: =next) => {
          stopReactor(reactor: next, input: input)
          produce Failed
        },
        ReactorWaitFailed(reactor: =unused, error: error) => fail(message: inspect(error)),
      }
    },
  }
}

type Version = Version(number: Int, copies: List<Int>, text: String)

// Readers run while one writer publishes. A torn or stale value would break
// the agreement between the fields or the order of the numbers.
function snapshotsStayWhole(): Check {
  let SnapshotPair(writer: =writer, reader: reader) = match sync.createSnapshot(initial: version(number: 0)) {
    Ok(=pair) => pair,
    Err(error) => fail(message: inspect(error)),
  }
  let =readyPair: =ChannelPair<Int> = newChannel(capacity: 4)
  let ChannelPair(sender: =ready, receiver: =started) = readyPair
  let =readers = startReaders(reader: reader, ready: ready, remaining: 4)
  let allStarted = total(receiver: started, sum: 0, count: 0)
  sync.closeWriter(writer: publishVersions(writer: writer, number: 1))
  let valid = finishAll(threads: readers)
  return valid == Passed && allStarted == Total(sum: 4, count: 4) && sync.read(reader: reader) == version(number: 500)
    ? Passed : Failed
}

type =Threads =
  | NoThreads
  | OneMore(thread: =Thread<Check>, rest: =Threads)

function startReaders(reader: SnapshotReader<Version>, ready: =Sender<Int>, remaining: Int): =Threads {
  if (remaining == 0) {
    channel.closeSender(sender: ready)
    return NoThreads
  }
  let SenderPair(sender: =kept, clone: =given) = channel.cloneSender(sender: ready)
  let ticket = channel.detachSender(sender: given)
  let =started = start(name: "reader", run: () => {
    notify(ticket: ticket, value: 1)
    produce readVersions(reader: reader, last: 0)
  })
  return OneMore(
    thread: started,
    rest: startReaders(reader: reader, ready: kept, remaining: expect(result: remaining - 1)),
  )
}

function finishAll(threads: =Threads): Check {
  return match threads {
    NoThreads => Passed,
    OneMore(thread: =first, rest: =rest) => {
      let outcome = finish(thread: first)
      let others = finishAll(threads: rest)
      produce outcome == Passed && others == Passed ? Passed : Failed
    },
  }
}

function version(number: Int): Version {
  return Version(number: number, copies: [number, number, number, number], text: inspect(number))
}

function publishVersions(writer: =SnapshotWriter<Version>, number: Int): =SnapshotWriter<Version> {
  if (number > 500) { return writer }
  return publishVersions(
    writer: sync.publish(writer: writer, next: version(number: number)),
    number: expect(result: number + 1),
  )
}

function readVersions(reader: SnapshotReader<Version>, last: Int): Check {
  let current = sync.read(reader: reader)
  if (current.number < last || current != version(number: current.number)) { return Failed }
  if (current.number == 500) { return Passed }
  return readVersions(reader: reader, last: current.number)
}

// Every step names its state, so a scripted exchange is checked as text.
type =SentAs = SentAs(sender: =Sender<String>, state: String)
type =ReceivedAs = ReceivedAs(receiver: =Receiver<String>, state: String)

function sent(step: =SendStep<String>): =SentAs {
  return match step {
    Sent(sender: =next) => SentAs(sender: next, state: "sent"),
    SendFull(sender: =next) => SentAs(sender: next, state: "full"),
    SendTimedOut(sender: =next) => SentAs(sender: next, state: "timed out"),
    SendClosed(sender: =next) => SentAs(sender: next, state: "closed"),
  }
}

function received(step: =ReceiveStep<String>): =ReceivedAs {
  return match step {
    Received(receiver: =next, value: value) => ReceivedAs(receiver: next, state: "value " + value),
    ReceiveEmpty(receiver: =next) => ReceivedAs(receiver: next, state: "empty"),
    ReceiveTimedOut(receiver: =next) => ReceivedAs(receiver: next, state: "timed out"),
    ReceiveClosed(receiver: =next) => ReceivedAs(receiver: next, state: "closed"),
  }
}

function channelReportsEveryState(): Check {
  if (rejectsCapacity(capacity: 0) != Passed || rejectsCapacity(capacity: -1) != Passed
    || rejectsCapacity(capacity: 1000000000000) != Passed) {
    return Failed
  }
  let brief = waitFor(milliseconds: 5)
  let long = waitFor(milliseconds: 20000)
  let =pair0: =ChannelPair<String> = newChannel(capacity: 2)
  let ChannelPair(sender: =sender0, receiver: =receiver0) = pair0
  let ReceivedAs(receiver: =receiver1, state: empty) = received(step: channel.tryReceive(receiver: receiver0))
  let ReceivedAs(receiver: =receiver2, state: late) = received(step: channel.receive(receiver: receiver1, timeout: brief))
  let SentAs(sender: =sender1, state: one) = sent(step: channel.trySend(sender: sender0, value: "one"))
  let SentAs(sender: =sender2, state: two) = sent(step: channel.trySend(sender: sender1, value: "two"))
  let SentAs(sender: =sender3, state: full) = sent(step: channel.trySend(sender: sender2, value: "lost"))
  let SentAs(sender: =sender4, state: slow) = sent(step: channel.send(sender: sender3, value: "lost", timeout: brief))
  let ReceivedAs(receiver: =receiver3, state: first) = received(step: channel.tryReceive(receiver: receiver2))
  let SentAs(sender: =sender5, state: three) = sent(step: channel.send(sender: sender4, value: "three", timeout: long))
  channel.closeSender(sender: sender5)
  let ReceivedAs(receiver: =receiver4, state: second) = received(step: channel.receive(receiver: receiver3, timeout: long))
  let ReceivedAs(receiver: =receiver5, state: third) = received(step: channel.tryReceive(receiver: receiver4))
  let ReceivedAs(receiver: =receiver6, state: ended) = received(step: channel.tryReceive(receiver: receiver5))
  let ReceivedAs(receiver: =receiver7, state: stillEnded) = received(step: channel.receive(receiver: receiver6, timeout: long))
  channel.closeReceiver(receiver: receiver7)
  return [empty, late, first, second, third, ended, stillEnded]
      == ["empty", "timed out", "value one", "value two", "value three", "closed", "closed"]
    && [one, two, full, slow, three] == ["sent", "sent", "full", "timed out", "sent"] ? Passed : Failed
}

function rejectsCapacity(capacity: Int): Check {
  let =opened: Result<=ChannelPair<Int>, SystemError> = channel.create(capacity: capacity)
  return match opened {
    Ok(=pair) => {
      closePair(pair: pair)
      produce Failed
    },
    Err(error) => error.kind == InvalidInput || error.kind == ResourceLimit ? Passed : Failed,
  }
}

function closePair(pair: =ChannelPair<Int>): void {
  let ChannelPair(sender: =sender, receiver: =receiver) = pair
  channel.closeSender(sender: sender)
  channel.closeReceiver(receiver: receiver)
  return void
}

// Closing one side ends a wait on the other side long before its timeout.
function closingReleasesWaiters(): Check {
  let =fillPair: =ChannelPair<String> = newChannel(capacity: 1)
  let ChannelPair(sender: =filling, receiver: =idle) = fillPair
  let SentAs(sender: =full, state: filled) = sent(step: channel.trySend(sender: filling, value: "queued"))
  let sendTicket = channel.detachSender(sender: full)
  let =blockedSend = start(name: "blocked-send", run: () => {
    let SentAs(sender: =done, state: state) = sent(step: channel.send(
      sender: claimSender(ticket: sendTicket), value: "never", timeout: waitFor(milliseconds: 20000),
    ))
    channel.closeSender(sender: done)
    produce state
  })
  let =quietPair: =ChannelPair<String> = newChannel(capacity: 1)
  let ChannelPair(sender: =quiet, receiver: =waiting) = quietPair
  let receiveTicket = channel.detachReceiver(receiver: waiting)
  let =blockedReceive = start(name: "blocked-receive", run: () => {
    let ReceivedAs(receiver: =done, state: state) = received(step: channel.receive(
      receiver: claimReceiver(ticket: receiveTicket), timeout: waitFor(milliseconds: 20000),
    ))
    channel.closeReceiver(receiver: done)
    produce state
  })
  pause(milliseconds: 20)
  let started = now()
  channel.closeReceiver(receiver: idle)
  channel.closeSender(sender: quiet)
  let sendState = finish(thread: blockedSend)
  let receiveState = finish(thread: blockedReceive)
  let elapsed = expect(result: now() - started)
  return filled == "sent" && sendState == "closed" && receiveState == "closed" && elapsed < 10000 ? Passed : Failed
}

type Total = Total(sum: Int, count: Int)

// Three producers push through four slots, so every side waits often.
function manyProducers(): Check {
  let =pair: =ChannelPair<Int> = newChannel(capacity: 4)
  let ChannelPair(sender: =sender, receiver: =receiver) = pair
  let ticket = channel.detachReceiver(receiver: receiver)
  let =consumer = start(name: "consumer", run: () => total(
    receiver: claimReceiver(ticket: ticket), sum: 0, count: 0,
  ))
  let =producers = startProducers(sender: sender, remaining: 3)
  let produced = finishAll(threads: producers)
  // 3 * (1 + 2 + ... + 2000)
  return finish(thread: consumer) == Total(sum: 6003000, count: 6000) && produced == Passed ? Passed : Failed
}

function startProducers(sender: =Sender<Int>, remaining: Int): =Threads {
  if (remaining == 0) {
    channel.closeSender(sender: sender)
    return NoThreads
  }
  let SenderPair(sender: =kept, clone: =given) = channel.cloneSender(sender: sender)
  let ticket = channel.detachSender(sender: given)
  let =started = start(name: "producer", run: () => {
    channel.closeSender(sender: sendRange(sender: claimSender(ticket: ticket), from: 1, to: 2000))
    produce Passed
  })
  return OneMore(
    thread: started,
    rest: startProducers(sender: kept, remaining: expect(result: remaining - 1)),
  )
}

function sendRange(sender: =Sender<Int>, from: Int, to: Int): =Sender<Int> {
  if (from > to) { return sender }
  return sendRange(sender: sendOne(sender: sender, value: from), from: expect(result: from + 1), to: to)
}

function sendOne<T>(sender: =Sender<T>, value: T): =Sender<T> {
  return match channel.send(sender: sender, value: value, timeout: waitFor(milliseconds: 20000)) {
    Sent(sender: =next) => next,
    SendFull(sender: =unused) => fail(message: "send reported a full channel instead of waiting"),
    SendTimedOut(sender: =unused) => fail(message: "no space within 20 seconds"),
    SendClosed(sender: =unused) => fail(message: "the receiver closed early"),
  }
}

// Receives until every sender is closed, then closes the receiver.
function total(receiver: =Receiver<Int>, sum: Int, count: Int): Total {
  return match channel.receive(receiver: receiver, timeout: waitFor(milliseconds: 20000)) {
    Received(receiver: =next, value: value) => total(
      receiver: next, sum: expect(result: sum + value), count: expect(result: count + 1),
    ),
    ReceiveEmpty(receiver: =unused) => fail(message: "receive reported an empty channel instead of waiting"),
    ReceiveTimedOut(receiver: =unused) => fail(message: "no value within 20 seconds"),
    ReceiveClosed(receiver: =done) => {
      channel.closeReceiver(receiver: done)
      produce Total(sum: sum, count: count)
    },
  }
}

type Stamped = Stamped(index: Int, sentAt: Int)

// Half of the messages wait for a reply, so each needs its own wakeup. The
// rest arrive in bursts, which one wakeup may cover. A lost wakeup would leave
// the reactor waiting until its timeout.
function channelWakesReactor(): Check {
  let =msgPair: =ChannelPair<Stamped> = newChannel(capacity: 8)
  let ChannelPair(sender: =messages, receiver: =inbox) = msgPair
  let =replyPair: =ChannelPair<Int> = newChannel(capacity: 1)
  let ChannelPair(sender: =replies, receiver: =answered) = replyPair
  let inboxTicket = channel.detachReceiver(receiver: inbox)
  let replyTicket = channel.detachSender(sender: replies)
  let =worker = start(name: "reactor", run: () => reactOn(inbox: inboxTicket, replies: replyTicket))
  let =burst = pingPong(messages: messages, answered: answered, index: 1)
  channel.closeSender(sender: sendStamped(messages: burst, index: 101))
  let Arrivals(count: count, slow: slow) = finish(thread: worker)
  // Allow for scheduling delays on a busy host.
  return count == 200 && slow < 20 ? Passed : Failed
}

function pingPong(messages: =Sender<Stamped>, answered: =Receiver<Int>, index: Int): =Sender<Stamped> {
  if (index > 100) {
    channel.closeReceiver(receiver: answered)
    return messages
  }
  let =next = sendStamp(messages: messages, index: index)
  return match channel.receive(receiver: answered, timeout: waitFor(milliseconds: 20000)) {
    Received(receiver: =rest, value: reply) => if (reply == index) {
      produce pingPong(messages: next, answered: rest, index: expect(result: index + 1))
    } else {
      produce fail(message: "the reply does not match its message")
    },
    ReceiveEmpty(receiver: =unused) => fail(message: "receive reported an empty channel instead of waiting"),
    ReceiveTimedOut(receiver: =unused) => fail(message: "no reply within 20 seconds"),
    ReceiveClosed(receiver: =unused) => fail(message: "the reactor thread stopped replying"),
  }
}

function sendStamped(messages: =Sender<Stamped>, index: Int): =Sender<Stamped> {
  if (index > 200) { return messages }
  return sendStamped(messages: sendStamp(messages: messages, index: index), index: expect(result: index + 1))
}

function sendStamp(messages: =Sender<Stamped>, index: Int): =Sender<Stamped> {
  return sendOne(sender: messages, value: Stamped(index: index, sentAt: now()))
}

type Arrivals = Arrivals(count: Int, slow: Int)

function reactOn(inbox: ReceiveTicket<Stamped>, replies: SendTicket<Int>): Arrivals {
  let =replier = claimSender(ticket: replies)
  return match channel.wakeupStream(receiver: claimReceiver(ticket: inbox)) {
    WakeupStreamFailed(receiver: =unused, error: error) => fail(message: inspect(error)),
    WakeupStreamOpened(receiver: =receiver, stream: =stream) => match net.adoptRead(
      reactor: newReactor(), stream: stream,
    ) {
      ReadChannelAdoptFailed(reactor: =unused, stream: =unadopted, error: error) => fail(message: inspect(error)),
      ReadChannelAdopted(reactor: =reactor, channel: input) => react(
        reactor: reactor, input: input, receiver: receiver, replier: replier, arrivals: Arrivals(count: 0, slow: 0),
      ),
    },
  }
}

function react(
  reactor: =Reactor,
  input: ReadChannel,
  receiver: =Receiver<Stamped>,
  replier: =Sender<Int>,
  arrivals: Arrivals,
): Arrivals {
  return match net.wait(reactor: reactor, timeout: expect(result: net.waitTimeout(milliseconds: 20000))) {
    ReactorWaitFailed(reactor: =unused, error: error) => fail(message: inspect(error)),
    WaitTimedOut(reactor: =unused) => fail(message: "the reactor missed a wakeup"),
    Ready(reactor: =next, event: _) => match drain(receiver: receiver, replier: replier, arrivals: arrivals) {
      Drained(receiver: =rest, replier: =kept, arrivals: seen) => react(
        reactor: next, input: input, receiver: rest, replier: kept, arrivals: seen,
      ),
      Ended(arrivals: seen) => {
        stopReactor(reactor: next, input: input)
        produce seen
      },
    },
  }
}

type =Drain =
  | Drained(receiver: =Receiver<Stamped>, replier: =Sender<Int>, arrivals: Arrivals)
  | Ended(arrivals: Arrivals)

function drain(receiver: =Receiver<Stamped>, replier: =Sender<Int>, arrivals: Arrivals): =Drain {
  return match channel.tryReceive(receiver: receiver) {
    Received(receiver: =next, value: message) => {
      let count = expect(result: arrivals.count + 1)
      let late = expect(result: now() - message.sentAt) >= 50
      produce if (message.index != count) {
        produce fail(message: "messages arrived out of order")
      } else {
        produce drain(
        receiver: next,
        replier: message.index > 100 ? replier : sendOne(sender: replier, value: message.index),
        arrivals: Arrivals(count: count, slow: late ? expect(result: arrivals.slow + 1) : arrivals.slow),
      )
      }
    },
    ReceiveEmpty(receiver: =next) => Drained(receiver: next, replier: replier, arrivals: arrivals),
    ReceiveTimedOut(receiver: =unused) => fail(message: "tryReceive waited"),
    ReceiveClosed(receiver: =done) => {
      channel.closeReceiver(receiver: done)
      channel.closeSender(sender: replier)
      produce Ended(arrivals: arrivals)
    },
  }
}

function ticketsAreClaimedOnce(): Check {
  let =pair: =ChannelPair<String> = newChannel(capacity: 1)
  let ChannelPair(sender: =sender, receiver: =receiver) = pair
  let sendTicket = channel.detachSender(sender: sender)
  let receiveTicket = channel.detachReceiver(receiver: receiver)
  let =sendAgain = claimSender(ticket: sendTicket)
  let =receiveAgain = claimReceiver(ticket: receiveTicket)
  let secondSend = match channel.claimSender(ticket: sendTicket) {
    Err(error) => error.kind == InvalidInput ? Passed : Failed,
    Ok(=stolen) => {
      channel.closeSender(sender: stolen)
      produce Failed
    },
  }
  let secondReceive = match channel.claimReceiver(ticket: receiveTicket) {
    Err(error) => error.kind == InvalidInput ? Passed : Failed,
    Ok(=stolen) => {
      channel.closeReceiver(receiver: stolen)
      produce Failed
    },
  }
  // A failed claim leaves the claimed endpoints working.
  let SentAs(sender: =sent1, state: sentState) = sent(step: channel.trySend(sender: sendAgain, value: "kept"))
  let ReceivedAs(receiver: =received1, state: receivedState) = received(step: channel.tryReceive(receiver: receiveAgain))
  channel.closeSender(sender: sent1)
  channel.closeReceiver(receiver: received1)
  return secondSend == Passed && secondReceive == Passed && sentState == "sent" && receivedState == "value kept"
    ? Passed : Failed
}

function droppedTicketsClose(): Check {
  let =dropPair: =ChannelPair<String> = newChannel(capacity: 1)
  let ChannelPair(sender: =dropped, receiver: =receiver) = dropPair
  dropSender(sender: dropped)
  let ReceivedAs(receiver: =receiver1, state: afterSender) = received(step: channel.receive(
    receiver: receiver, timeout: waitFor(milliseconds: 20000),
  ))
  channel.closeReceiver(receiver: receiver1)
  let =unclaimedPair: =ChannelPair<String> = newChannel(capacity: 2)
  let ChannelPair(sender: =sender, receiver: =unclaimed) = unclaimedPair
  let SentAs(sender: =sender1, state: queued) = sent(step: channel.trySend(sender: sender, value: "discarded"))
  dropReceiver(receiver: unclaimed)
  let SentAs(sender: =sender2, state: afterReceiver) = sent(step: channel.trySend(sender: sender1, value: "refused"))
  channel.closeSender(sender: sender2)
  // A ticket that is still queued when its channel closes is dropped too.
  let =nestedPair: =ChannelPair<String> = newChannel(capacity: 1)
  let ChannelPair(sender: =nested, receiver: =nestedReceiver) = nestedPair
  let =ticketPair: =ChannelPair<SendTicket<String>> = newChannel(capacity: 1)
  let ChannelPair(sender: =tickets, receiver: =ticketReceiver) = ticketPair
  passTicket(sender: tickets, ticketFor: nested)
  channel.closeReceiver(receiver: ticketReceiver)
  let ReceivedAs(receiver: =nested1, state: afterQueue) = received(step: channel.receive(
    receiver: nestedReceiver, timeout: waitFor(milliseconds: 20000),
  ))
  channel.closeReceiver(receiver: nested1)
  return [afterSender, queued, afterReceiver, afterQueue] == ["closed", "sent", "closed", "closed"] ? Passed : Failed
}

/// A ticket nobody claims: only its rendering outlives it.
function dropped(ticket: String): void {
  return ticket == "" ? fail(message: "ticket has no rendering") : void
}

function dropSender(sender: =Sender<String>): void {
  return dropped(ticket: inspect(channel.detachSender(sender: sender)))
}

function dropReceiver(receiver: =Receiver<String>): void {
  return dropped(ticket: inspect(channel.detachReceiver(receiver: receiver)))
}

function passTicket(sender: =Sender<SendTicket<String>>, ticketFor: =Sender<String>): void {
  channel.closeSender(sender: sendOne(sender: sender, value: channel.detachSender(sender: ticketFor)))
  return void
}

// Two servers share one port until the token stops them.
function serversStopOnCancel(): Check {
  let CancelPair(source: =source, token: token) = newCancel()
  let port = match httpServer.localPort(server: openServer(port: 0)) {
    ServerPortFailed(=failed, _) => stopServer(server: failed, served: -1),
    ServerPort(=probe, assigned) => stopServer(server: probe, served: assigned),
  }
  let =first = start(name: "http-1", run: () => serve(server: openServer(port: port), token: token, served: 0))
  let =second = start(name: "http-2", run: () => serve(server: openServer(port: port), token: token, served: 0))
  let answered = requests(port: port, remaining: 32, retries: 400)
  sync.closeCancel(source: source)
  let firstServed = finish(thread: first)
  let secondServed = finish(thread: second)
  return port > 0 && answered == Passed && firstServed >= 0 && secondServed >= 0
    && firstServed + secondServed == Ok(32) ? Passed : Failed
}

function openServer(port: Int): =Server {
  return match httpServer.createSharedPort(
    capacity: expect(result: net.capacity(maximumRegistrations: 64)),
    address: expect(result: net.bindAddress(host: "127.0.0.1", port: port)),
    backlog: expect(result: net.backlog(maximumPending: 32)),
  ) {
    Ok(=listener) => listener,
    Err(error) => fail(message: inspect(error)),
  }
}

let date: String = "Sat, 01 Jan 2000 00:00:00 GMT"
let reply: Response = expect(result: http.response(
  status: 200, reason: "OK", headers: [], body: bytes.fromUtf8(of: "hello"),
))

function serve(server: =Server, token: CancelToken, served: Int): Int {
  if (sync.isCancelled(token: token) == Cancelled) { return stopServer(server: server, served: served) }
  return match httpServer.next(server: server, timeout: expect(result: net.waitTimeout(milliseconds: 10))) {
    ServerFailed(=failed, _) => stopServer(server: failed, served: -1),
    ServerWaitTimedOut(=idle) => serve(server: idle, token: token, served: served),
    EventReady(=next, event) => match event {
      HttpRequest(connection, _) => match httpServer.respond(
        server: next, connection: connection, response: reply, date: date,
      ) {
        ActionRejected(=failed, _) => stopServer(server: failed, served: -1),
        ActionAccepted(=ready) => serve(server: ready, token: token, served: expect(result: served + 1)),
      },
      _ => serve(server: next, token: token, served: served),
    },
  }
}

function stopServer(server: =Server, served: Int): Int {
  return match httpServer.close(server: server) | Ok(_) => served | Err(_) => -1
}

function requests(port: Int, remaining: Int, retries: Int): Check {
  if (remaining == 0) { return Passed }
  return match socket.connect(host: "127.0.0.1", port: port, timeoutMilliseconds: 2000) {
    Err(_) => if (retries == 0) {
      produce Failed
    } else {
      pause(milliseconds: 5)
      produce requests(port: port, remaining: remaining, retries: expect(result: retries - 1))
    },
    Ok(=client) => match socket.write(
      socket: client,
      contents: bytes.fromUtf8(of: "GET / HTTP/1.1\u{D}\nHost: localhost\u{D}\nConnection: close\u{D}\n\u{D}\n"),
    ) {
      SocketWriteFailed(_) => Failed,
      SocketWritten(=written) => if (readReply(client: written, received: bytes.empty) == Passed) {
        produce requests(port: port, remaining: expect(result: remaining - 1), retries: 0)
      } else {
        produce Failed
      },
    },
  }
}

function readReply(client: =Socket, received: Bytes): Check {
  return match socket.read(socket: client, maximumBytes: 1024) {
    SocketReadFailed(_) => Failed,
    SocketData(=next, data) => readReply(
      client: next, received: bytes.concat(left: received, right: data),
    ),
    SocketEnd(=done) => match socket.close(socket: done) {
      Err(_) => Failed,
      Ok(_) => http.formatResponse(response: reply, connection: Close, date: date) == Ok(received)
        ? Passed : Failed,
    },
  }
}

function poolRunsBatches(): Check {
  let rejected = match parallel.openPool(workers: 0) {
    Err(error) => error.kind == InvalidInput ? Passed : Failed,
    Ok(=pool) => closePool(pool: pool, outcome: Failed),
  }
  if (rejected != Passed) { return Failed }
  let items = numbers(count: 16, into: [])
  let started = now()
  let pooled = match parallel.openPool(workers: 4) {
    Err(error) => fail(message: inspect(error)),
    Ok(=pool) => repeatOn(pool: pool, items: items, remaining: 50),
  }
  let poolEnded = now()
  let mapped = repeatMap(items: items, remaining: 50)
  io.print(message: "50 batches: mapOn " + inspect(expect(result: poolEnded - started))
    + " ms, map " + inspect(expect(result: now() - poolEnded)) + " ms")
  return pooled == Passed && mapped == Passed ? Passed : Failed
}

function repeatOn(pool: =ThreadPool, items: List<Int>, remaining: Int): Check {
  if (remaining == 0) {
    return match parallel.mapOn(pool: pool, items: [], run: (n: Int) => n) {
      PoolMapFailed(pool: =unused, error: error) => fail(message: inspect(error)),
      PoolMapped(pool: =last, values: values) => closePool(pool: last, outcome: values == [] ? Passed : Failed),
    }
  }
  return match parallel.mapOn(pool: pool, items: items, run: (n) => version(number: expect(result: n + remaining))) {
    PoolMapFailed(pool: =unused, error: error) => fail(message: inspect(error)),
    PoolMapped(pool: =next, values: values) => if (values == expected(items: items, offset: remaining)) {
      produce repeatOn(pool: next, items: items, remaining: expect(result: remaining - 1))
    } else {
      produce closePool(pool: next, outcome: Failed)
    },
  }
}

function repeatMap(items: List<Int>, remaining: Int): Check {
  if (remaining == 0) { return Passed }
  let values = expect(result: parallel.map(
    items: items, maxWorkers: 4, run: (n) => version(number: expect(result: n + remaining)),
  ))
  if (values != expected(items: items, offset: remaining)) { return Failed }
  return repeatMap(items: items, remaining: expect(result: remaining - 1))
}

function expected(items: List<Int>, offset: Int): List<Version> {
  return list.map(over: items, transform: (n) => version(number: expect(result: n + offset)))
}

function closePool(pool: =ThreadPool, outcome: Check): Check {
  return match parallel.closePool(pool: pool) | Ok(_) => outcome | Err(_) => Failed
}

function numbers(count: Int, into: List<Int>): List<Int> {
  if (count == 0) { return into }
  return numbers(count: expect(result: count - 1), into: list.prepend(item: count, onto: into))
}

function expect<T, E>(result: Result<T, E>): T {
  return match result | Ok(value) => value | Err(error) => fail(message: inspect(error))
}

function newCancel(): =CancelPair {
  return match sync.createCancel() {
    Ok(=pair) => pair,
    Err(error) => fail(message: inspect(error)),
  }
}

function newChannel<T>(capacity: Int): =ChannelPair<T> {
  let =opened: Result<=ChannelPair<T>, SystemError> = channel.create(capacity: capacity)
  return match opened {
    Ok(=pair) => pair,
    Err(error) => fail(message: inspect(error)),
  }
}

function newReactor(): =Reactor {
  return match net.create(capacity: expect(result: net.capacity(maximumRegistrations: 4))) {
    Ok(=reactor) => reactor,
    Err(error) => fail(message: inspect(error)),
  }
}

function stopReactor(reactor: =Reactor, input: ReadChannel): void {
  return match net.closeReadChannel(reactor: reactor, channel: input) {
    RegistrationCloseFailed(reactor: =unused, error: error) => fail(message: inspect(error)),
    RegistrationClosed(reactor: =idle) => match net.close(reactor: idle) {
      Ok(_) => void,
      Err(error) => fail(message: inspect(error)),
    },
  }
}

function claimSender<T>(ticket: SendTicket<T>): =Sender<T> {
  return match channel.claimSender(ticket: ticket) {
    Ok(=sender) => sender,
    Err(error) => fail(message: inspect(error)),
  }
}

function claimReceiver<T>(ticket: ReceiveTicket<T>): =Receiver<T> {
  return match channel.claimReceiver(ticket: ticket) {
    Ok(=receiver) => receiver,
    Err(error) => fail(message: inspect(error)),
  }
}

function notify(ticket: SendTicket<Int>, value: Int): void {
  channel.closeSender(sender: sendOne(sender: claimSender(ticket: ticket), value: value))
  return void
}

function start<T>(name: String, run: () => T): =Thread<T> {
  return match osThread.spawn(name: name, run: run) {
    Ok(=started) => started,
    Err(error) => fail(message: inspect(error)),
  }
}

function finish<T>(thread: =Thread<T>): T {
  return expect(result: osThread.join(thread: thread))
}

function waitFor(milliseconds: Int): WaitTimeout {
  return expect(result: streams.waitTimeout(milliseconds: milliseconds))
}

function pause(milliseconds: Int): void {
  let Slept = expect(result: clock.sleepMilliseconds(milliseconds: milliseconds))
  return void
}

function now(): Int {
  return expect(result: clock.monotonicMilliseconds(unused: 0))
}

function descriptorCount(): Int {
  let path = "/dev/fd"
  let opened = openDirectory(path: *path)
  let directory = if (opened == noDirectory) {
    let proc = "/proc/self/fd"
    produce openDirectory(path: *proc)
  } else {
    produce opened
  }
  if (directory == noDirectory) { return fail(message: "cannot inspect open descriptors") }
  let count = entries(directory: directory, count: 0)
  if (closeDirectory(directory: directory).value != 0) { return fail(message: "closedir failed") }
  return count
}

function entries(directory: Directory, count: Int): Int {
  if (nextEntry(directory: directory) == noEntry) { return count }
  return entries(directory: directory, count: expect(result: count + 1))
}
