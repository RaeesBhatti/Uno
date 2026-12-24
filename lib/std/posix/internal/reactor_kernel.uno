// posix:internal/reactor_kernel — Uno-owned bounded POSIX descriptor reactor.
//
// This is the complete native implementation behind posix:net. The host
// boundary is only raw libc calls and explicitly-addressed C storage. Uno owns
// allocation lifetime, descriptor authority, generations, the free list,
// active poll order, retry policy, and errno snapshots.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:string" as string
import {
  type Identity,
  SameIdentity,
  DifferentIdentity,
} from "uno:identity"
import "uno:identity" as identities
import { type =Storage } from "uno:ffi/storage"
import { type RawDescriptor } from "posix:ffi/descriptor"
import { VectorWrite } from "posix:io/buffer"
import "posix:io/buffer" as ioBuffer
import {
  type HostInt,
  type HostSignedSize,
  type HostSize,
} from "posix:ffi/memory"

extern "<stdint.h>" for posix {
  type "int64_t" as HostWord(value: Int)
  type "uint16_t" as NetworkPort(value: Int)

  storage "int64_t" array as =ReadyTokens {
    zeroed as allocateReadyTokens(capacity: Int): =ReadyTokens
    get index as readyToken(of: *ReadyTokens, index: Int): HostWord
    end as releaseReadyTokens(of: =ReadyTokens): void
  }

  storage "int" array as =ReadyEvents {
    zeroed as allocateReadyEvents(capacity: Int): =ReadyEvents
    get index as readyBits(of: *ReadyEvents, index: Int): HostInt
    end as releaseReadyEvents(of: =ReadyEvents): void
  }

  storage "int64_t" array as =SlotWords {
    zeroed as allocateSlotWords(capacity: Int): =SlotWords
    get index as slotWord(of: *SlotWords, index: Int): HostWord
    set index as setSlotWord(of: *SlotWords, index: Int, value: HostWord): void
    end as releaseSlotWords(of: =SlotWords): void
  }
}

extern "<stdint.h>" for posix {
  function "uno_host_reactor_open" as reactorOpen(): HostInt
  function "uno_host_reactor_set" as reactorSet(
    rfd: HostInt,
    fd: RawDescriptor,
    interestBits: HostInt,
    token: HostWord,
    isAdd: HostInt,
  ): HostInt
  function "uno_host_reactor_del" as reactorDel(rfd: HostInt, fd: RawDescriptor): HostInt
  function "uno_host_reactor_wait" as reactorWait(
    rfd: HostInt,
    tokens: *ReadyTokens,
    events: *ReadyEvents,
    maxEvents: HostInt,
    milliseconds: HostInt,
  ): HostInt
  function "uno_host_reactor_close" as reactorClose(rfd: HostInt): HostInt
}

extern "<poll.h>" for posix {
  type "short" as HostShort(value: Int)
  type "nfds_t" as HostDescriptorCount(value: Int)

  storage "struct pollfd" array as =PollDescriptors {
    zeroed as allocatePollDescriptors(capacity: Int): =PollDescriptors
    get "fd" at index as pollDescriptor(
      of: *PollDescriptors,
      index: Int,
    ): RawDescriptor
    set "fd" at index as setPollDescriptor(
      of: *PollDescriptors,
      index: Int,
      value: RawDescriptor,
    ): void
    get "events" at index as pollInterest(
      of: *PollDescriptors,
      index: Int,
    ): HostShort
    set "events" at index as setPollInterest(
      of: *PollDescriptors,
      index: Int,
      value: HostShort,
    ): void
    get "revents" at index as pollResult(
      of: *PollDescriptors,
      index: Int,
    ): HostShort
    set "revents" at index as setPollResult(
      of: *PollDescriptors,
      index: Int,
      value: HostShort,
    ): void
    end as releasePollDescriptors(of: =PollDescriptors): void
  }

  constant "(short)POLLIN" as pollReadable: HostShort
  constant "(short)POLLOUT" as pollWritable: HostShort
  constant "(short)(POLLIN | POLLOUT)" as pollReadableAndWritable: HostShort
  constant "POLLHUP" as pollClosed: HostInt
  constant "POLLERR" as pollError: HostInt
  constant "POLLNVAL" as pollInvalid: HostInt

  function "poll" as hostPoll(
    descriptors: *PollDescriptors,
    count: HostDescriptorCount,
    milliseconds: HostInt,
  ): HostInt
}

extern "<netdb.h>" for posix {
  type "struct sockaddr *" as SocketAddressView
  type "void *" as MutableAddressPointer
  type "socklen_t *" as SocketLengthPointer
  type "const char *" as NodePointer
  type "socklen_t" as HostSocketLength(value: Int)

  view "struct addrinfo *" as AddressInfoView {
    get "ai_family" as addressFamily(of: AddressInfoView): HostInt
    get "ai_socktype" as addressSocketType(of: AddressInfoView): HostInt
    get "ai_protocol" as addressProtocol(of: AddressInfoView): HostInt
    get "ai_addrlen" as addressLength(of: AddressInfoView): HostSocketLength
    get "ai_addr" as addressPointer(of: AddressInfoView): SocketAddressView
    get "ai_next" as nextAddress(of: AddressInfoView): AddressInfoView
  }

  view "struct sockaddr *" as MutableSocketAddressView {
    interpret as mutableSocketAddress(of: MutableAddressPointer): MutableSocketAddressView
  }

  storage "struct addrinfo" as =AddressHints {
    zeroed as makeAddressHints(): =AddressHints
    set "ai_family" as setAddressFamily(of: *AddressHints, to: HostInt): void
    set "ai_socktype" as setAddressSocketType(of: *AddressHints, to: HostInt): void
    set "ai_flags" as setAddressFlags(of: *AddressHints, to: HostInt): void
    end as releaseAddressHints(of: =AddressHints): void
  }

  storage "struct addrinfo *" as =AddressOutput {
    zeroed as makeAddressOutput(): =AddressOutput
    get value as resolvedAddresses(of: *AddressOutput): AddressInfoView
    end as releaseAddressOutput(of: =AddressOutput): void
  }

  constant "NULL" as noAddress: AddressInfoView
  constant "NULL" as noNode: NodePointer
  constant "NULL" as noSocketAddress: SocketAddressView
  constant "NULL" as noSocketLength: SocketLengthPointer
  constant "AF_UNSPEC" as anyFamily: HostInt
  constant "SOCK_STREAM" as streamSocket: HostInt
  constant "AI_PASSIVE" as passiveAddress: HostInt

  function "getaddrinfo" as resolveAddress(
    node: *String,
    service: *String,
    hints: *AddressHints,
    output: *AddressOutput,
  ): HostInt
  function "getaddrinfo" as resolvePassiveAddress(
    node: NodePointer,
    service: *String,
    hints: *AddressHints,
    output: *AddressOutput,
  ): HostInt
  function "freeaddrinfo" as freeAddresses(addresses: AddressInfoView): void
}

extern "<sys/socket.h>" for posix {
  storage "int" as =SocketErrorStorage {
    zeroed as makeSocketError(): =SocketErrorStorage
    get value as socketError(of: *SocketErrorStorage): HostInt
    end as releaseSocketError(of: =SocketErrorStorage): void
  }

  storage "socklen_t" as =SocketLengthStorage {
    zeroed as makeSocketLength(): =SocketLengthStorage
    get value as socketLength(of: *SocketLengthStorage): HostSocketLength
    set value as setSocketLength(
      of: *SocketLengthStorage,
      to: HostSocketLength,
    ): void
    end as releaseSocketLength(of: =SocketLengthStorage): void
  }

  storage "int" as =SocketOptionStorage {
    zeroed as makeSocketOption(): =SocketOptionStorage
    set value as setSocketOption(of: *SocketOptionStorage, to: HostInt): void
    end as releaseSocketOption(of: =SocketOptionStorage): void
  }

  storage "struct sockaddr_in" as =Ipv4AddressStorage {
    zeroed as makeIpv4Address(): =Ipv4AddressStorage
    address as ipv4AddressPointer(of: *Ipv4AddressStorage): MutableAddressPointer
    get "sin_port" as ipv4Port(of: *Ipv4AddressStorage): NetworkPort
    end as releaseIpv4Address(of: =Ipv4AddressStorage): void
  }

  storage "struct sockaddr_in6" as =Ipv6AddressStorage {
    zeroed as makeIpv6Address(): =Ipv6AddressStorage
    address as ipv6AddressPointer(of: *Ipv6AddressStorage): MutableAddressPointer
    get "sin6_port" as ipv6Port(of: *Ipv6AddressStorage): NetworkPort
    end as releaseIpv6Address(of: =Ipv6AddressStorage): void
  }

  constant "AF_INET" as ipv4Family: HostInt
  constant "AF_INET6" as ipv6Family: HostInt
  constant "SOL_SOCKET" as socketLevel: HostInt
  constant "SO_REUSEADDR" as reuseAddressOption: HostInt
  constant "SO_REUSEPORT" as reusePortOption: HostInt
  constant "SO_ERROR" as socketErrorOption: HostInt
  constant "IPPROTO_IPV6" as ipv6Protocol: HostInt
  constant "IPV6_V6ONLY" as ipv6OnlyOption: HostInt
  constant "(socklen_t)sizeof(int)" as socketOptionBytes: HostSocketLength
  constant "(socklen_t)sizeof(struct sockaddr_in)" as ipv4AddressBytes: HostSocketLength
  constant "(socklen_t)sizeof(struct sockaddr_in6)" as ipv6AddressBytes: HostSocketLength
  constant "-1" as invalidDescriptor: RawDescriptor

  function "socket" as hostSocket(
    family: HostInt,
    socketType: HostInt,
    protocol: HostInt,
  ): RawDescriptor
  function "setsockopt" as setSocketOptionRaw(
    descriptor: RawDescriptor,
    level: HostInt,
    option: HostInt,
    value: *SocketOptionStorage,
    length: HostSocketLength,
  ): HostInt
  function "getsockopt" as getSocketOptionRaw(
    descriptor: RawDescriptor,
    level: HostInt,
    option: HostInt,
    value: *SocketErrorStorage,
    length: *SocketLengthStorage,
  ): HostInt
  function "bind" as hostBind(
    descriptor: RawDescriptor,
    address: SocketAddressView,
    length: HostSocketLength,
  ): HostInt
  function "listen" as hostListen(
    descriptor: RawDescriptor,
    backlog: HostInt,
  ): HostInt
  function "connect" as hostConnect(
    descriptor: RawDescriptor,
    address: SocketAddressView,
    length: HostSocketLength,
  ): HostInt
  function "accept" as hostAccept(
    descriptor: RawDescriptor,
    address: SocketAddressView,
    length: SocketLengthPointer,
  ): RawDescriptor
  function "getsockname" as hostIpv4SocketName(
    descriptor: RawDescriptor,
    address: MutableSocketAddressView,
    length: *SocketLengthStorage,
  ): HostInt
  function "getsockname" as hostIpv6SocketName(
    descriptor: RawDescriptor,
    address: MutableSocketAddressView,
    length: *SocketLengthStorage,
  ): HostInt
  function "send" as hostSend(
    descriptor: RawDescriptor,
    contents: *Bytes,
    length: HostSize,
    flags: HostInt,
  ): HostSignedSize
}

extern "<arpa/inet.h>" for posix {
  macro function "ntohs" as hostToPort(port: NetworkPort): NetworkPort
}

extern "<fcntl.h>" for posix {
  constant "F_GETFD" as getDescriptorFlags: HostInt
  constant "F_SETFD" as setDescriptorFlags: HostInt
  constant "FD_CLOEXEC" as closeOnExecFlag: HostInt
  constant "F_GETFL" as getStatusFlags: HostInt
  constant "F_SETFL" as setStatusFlags: HostInt
  constant "O_NONBLOCK" as nonblockingFlag: HostInt

  variadic function "fcntl" as getFlags(
    descriptor: RawDescriptor,
    command: HostInt,
  ): HostInt
  variadic function "fcntl" as setFlags(
    descriptor: RawDescriptor,
    command: HostInt,
    flags: HostInt,
  ): HostInt
}

extern "<unistd.h>" for posix {
  function "close" as hostClose(descriptor: RawDescriptor): HostInt
  function "read" as hostRead(
    descriptor: RawDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "write" as hostWrite(
    descriptor: RawDescriptor,
    contents: *Bytes,
    length: HostSize,
  ): HostSignedSize
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "EINVAL" as invalidArgument: HostInt
  constant "ENOSPC" as noSpace: HostInt
  constant "EIO" as ioError: HostInt
  constant "EINTR" as interrupted: HostInt
  constant "EPERM" as operationNotPermitted: HostInt
  constant "EEXIST" as alreadyExists: HostInt
  constant "EINPROGRESS" as inProgress: HostInt
  constant "EALREADY" as alreadyInProgress: HostInt
  constant "ECONNREFUSED" as connectionRefused: HostInt
  constant "EADDRNOTAVAIL" as addressUnavailable: HostInt
  constant "EAFNOSUPPORT" as familyUnsupported: HostInt
}

/// Which source the next wait reports first, so neither starves the other.
type WaitTurn =
  | AlwaysReadyTurn
  | PollerTurn

export type =Kernel = KernelReactor(
  private identity: Identity,
  private words: =SlotWords,
  private polls: =PollDescriptors,
  private tokens: =ReadyTokens,
  private events: =ReadyEvents,
  private rfd: Int,
  private readyCount: Int,
  private readyCursor: Int,
  private alwaysReadyCount: Int,
  private alwaysReadyCursor: Int,
  private turn: WaitTurn,
  private capacity: Int,
  private activeCount: Int,
  private freeHead: Int,
)

type Registration =
  | ListenerRegistration(identity: Identity, slot: Int, generation: Int)
  | PendingRegistration(identity: Identity, slot: Int, generation: Int)
  | ConnectionRegistration(identity: Identity, slot: Int, generation: Int)
  | ReadRegistration(identity: Identity, slot: Int, generation: Int)
  | WriteRegistration(identity: Identity, slot: Int, generation: Int)

export type KernelListener = { ListenerRegistration } of Registration
export type KernelPendingConnection = { PendingRegistration } of Registration
export type KernelConnection = { ConnectionRegistration } of Registration
export type KernelReadChannel = { ReadRegistration } of Registration
export type KernelWriteChannel = { WriteRegistration } of Registration

export type KernelEvent =
  | KernelListenerEvent(listener: KernelListener)
  | KernelPendingEvent(connection: KernelPendingConnection)
  | KernelConnectionEvent(
      connection: KernelConnection,
      readable: FlagPresence,
      writable: FlagPresence,
      closed: FlagPresence,
    )
  | KernelReadEvent(channel: KernelReadChannel, closed: FlagPresence)
  | KernelWriteEvent(channel: KernelWriteChannel, closed: FlagPresence)

export type =KernelListenStep =
  | KernelListening(reactor: =Kernel, listener: KernelListener)
  | KernelListenFailed(reactor: =Kernel, code: Int)

export type =KernelConnectStep =
  | KernelConnected(reactor: =Kernel, connection: KernelConnection)
  | KernelConnecting(reactor: =Kernel, connection: KernelPendingConnection)
  | KernelConnectFailed(reactor: =Kernel, code: Int)

export type =KernelFinishConnectStep =
  | KernelConnectionFinished(reactor: =Kernel, connection: KernelConnection)
  | KernelConnectionPending(reactor: =Kernel, connection: KernelPendingConnection)
  | KernelFinishConnectFailed(reactor: =Kernel, code: Int)

export type =KernelWaitStep =
  | KernelReady(reactor: =Kernel, event: KernelEvent)
  | KernelTimedOut(reactor: =Kernel)
  | KernelWaitFailed(reactor: =Kernel, code: Int)

export type =KernelAcceptStep =
  | KernelAccepted(reactor: =Kernel, connection: KernelConnection)
  | KernelAcceptFailed(reactor: =Kernel, code: Int)

export type =KernelPortStep =
  | KernelPort(reactor: =Kernel, port: Int)
  | KernelPortFailed(reactor: =Kernel, code: Int)

export type =KernelReadStep = KernelRead(
  reactor: =Kernel,
  storage: =Storage,
  count: Int,
  code: Int,
)

export type =KernelWriteStep = KernelWrite(
  reactor: =Kernel,
  count: Int,
  code: Int,
)

export type =KernelWatchStep =
  | KernelWatching(reactor: =Kernel)
  | KernelWatchFailed(reactor: =Kernel, code: Int)

export type =KernelCloseStep =
  | KernelRegistrationClosed(reactor: =Kernel)
  | KernelRegistrationCloseFailed(reactor: =Kernel, code: Int)

export type =KernelAdoptReadStep =
  | KernelReadAdopted(reactor: =Kernel, channel: KernelReadChannel)
  | KernelReadAdoptFailed(
      reactor: =Kernel,
      descriptor: RawDescriptor,
      code: Int,
    )

export type =KernelAdoptWriteStep =
  | KernelWriteAdopted(reactor: =Kernel, channel: KernelWriteChannel)
  | KernelWriteAdoptFailed(
      reactor: =Kernel,
      descriptor: RawDescriptor,
      code: Int,
    )

export type Closed = | Closed
export type KernelFailure = KernelFailure(code: Int)

type =ResolvedAddresses = ResolvedAddresses(
  output: =AddressOutput,
  addresses: AddressInfoView,
)

type =ResolveStep =
  | AddressesResolved(addresses: =ResolvedAddresses)
  | AddressResolutionFailed(code: Int)

/// SharedPort sets SO_REUSEPORT before bind, so cooperating processes can
/// each own a listener on the same address and the host spreads connections.
type ListenerSharing = | Exclusive | SharedPort

type =ListenerOpenStep =
  | ListenerOpened(descriptor: RawDescriptor, family: Int)
  | ListenerOpenFailed(code: Int)

type ConnectStatus =
  | ConnectedAtOnce
  | ConnectPending

type =ConnectionOpenStep =
  | ConnectionOpened(descriptor: RawDescriptor, family: Int, connected: ConnectStatus)
  | ConnectionOpenFailed(code: Int)

type HostConfiguration =
  | HostConfigured
  | HostConfigurationFailed(code: Int)

export type FlagPresence =
  | FlagPresent
  | FlagAbsent

// read(2) borrows the allocation only for the direct host call. The linear
// owner is returned on every outcome so the caller can either publish or
// release the allocation together with its separate Reservation authority.
type =InterruptedRead = InterruptedRead(
  storage: =Storage,
  count: Int,
  code: Int,
)

// Six capacity-sized regions in the one word allocation.
let generationRegion: Int = 0
let kindRegion: Int = 1
let activeIndexRegion: Int = 2
let freeNextRegion: Int = 3
let activeSlotRegion: Int = 4
let familyRegion: Int = 5

let freeKind: Int = 0
let listenerKind: Int = 1
let pendingKind: Int = 2
let connectionKind: Int = 3
let readKind: Int = 4
let writeKind: Int = 5
let batchSize: Int = 64
let nul: String = string.fromCodePoint(of: 0)

export function create(capacity: Int): Result<=Kernel, KernelFailure> {
  if (capacity < 1 || capacity > 65536) {
    return Err(KernelFailure(code: invalidArgument.value))
  }
  let reactorIdentity = identities.fresh()
  let rfd = reactorOpen().value
  if (rfd < 0) {
    return Err(KernelFailure(code: hostErrno.value))
  }
  let wordCapacity = exactMultiply(left: capacity, right: 6)
  let =words = allocateSlotWords(capacity: wordCapacity)
  let =polls = allocatePollDescriptors(capacity: capacity)
  let =tokens = allocateReadyTokens(capacity: batchSize)
  let =events = allocateReadyEvents(capacity: batchSize)
  let =initialized = initializeFreeList(words: words, capacity: capacity, slot: 0)
  return Ok(KernelReactor(
    identity: reactorIdentity,
    words: initialized,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: 0,
    readyCursor: 0,
    alwaysReadyCount: 0,
    alwaysReadyCursor: 0,
    turn: PollerTurn,
    capacity: capacity,
    activeCount: 0,
    freeHead: 0,
  ))
}

function initializeFreeList(words: =SlotWords, capacity: Int, slot: Int): =SlotWords {
  if (slot == capacity) {
    return words
  }
  let next = exactAdd(left: slot, right: 1)
  setSlotWord(
    of: *words,
    index: slotIndex(capacity: capacity, region: freeNextRegion, slot: slot),
    value: HostWord(value: if (next == capacity) { produce -1 } else { produce next }),
  )
  setSlotWord(
    of: *words,
    index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: slot),
    value: HostWord(value: -1),
  )
  return initializeFreeList(
    words: words,
    capacity: capacity,
    slot: next,
  )
}

export function listen(
  reactor: =Kernel,
  host: String,
  port: Int,
  backlog: Int,
): =KernelListenStep {
  return listenWith(reactor: reactor, host: host, port: port, backlog: backlog, sharing: Exclusive)
}

export function listenSharedPort(
  reactor: =Kernel,
  host: String,
  port: Int,
  backlog: Int,
): =KernelListenStep {
  return listenWith(reactor: reactor, host: host, port: port, backlog: backlog, sharing: SharedPort)
}

function listenWith(
  reactor: =Kernel,
  host: String,
  port: Int,
  backlog: Int,
  sharing: ListenerSharing,
): =KernelListenStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let identityValue = identity
  let =state = KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  )
  if (string.contains(of: host, substring: nul)
    || port < 0 || port > 65535 || backlog < 1 || backlog > 4096) {
    return KernelListenFailed(reactor: state, code: invalidArgument.value)
  }
  return match openListener(host: host, port: port, backlog: backlog, sharing: sharing) {
    ListenerOpenFailed(code) => KernelListenFailed(reactor: state, code: code),
    ListenerOpened(descriptor, family) => match register(
      reactor: state,
      descriptor: descriptor,
      kind: listenerKind,
      interest: pollReadable,
      family: family,
    ) {
      RegistrationFailed(=next, code) => {
        closeUnregistered(descriptor: descriptor)
        produce KernelListenFailed(reactor: next, code: code)
      },
      RegistrationAdded(=next, slot, generation, _) => KernelListening(
        reactor: next,
        listener: ListenerRegistration(
          identity: identityValue,
          slot: slot,
          generation: generation,
        ),
      ),
    },
  }
}

export function connect(
  reactor: =Kernel,
  host: String,
  port: Int,
): =KernelConnectStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let identityValue = identity
  let =state = KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  )
  if (string.contains(of: host, substring: nul)
    || port < 1 || port > 65535) {
    return KernelConnectFailed(reactor: state, code: invalidArgument.value)
  }
  return match openConnection(host: host, port: port) {
    ConnectionOpenFailed(code) => KernelConnectFailed(reactor: state, code: code),
    ConnectionOpened(descriptor, family, connected) => {
      let kind = if (connected == ConnectedAtOnce) { produce connectionKind } else { produce pendingKind }
      let interest = if (connected == ConnectedAtOnce) { produce pollReadable } else { produce pollWritable }
      produce match register(
        reactor: state,
        descriptor: descriptor,
        kind: kind,
        interest: interest,
        family: family,
      ) {
        RegistrationFailed(=next, code) => {
          closeUnregistered(descriptor: descriptor)
          produce KernelConnectFailed(reactor: next, code: code)
        },
        RegistrationAdded(=next, slot, generation, _) => if (connected == ConnectedAtOnce) {
          produce KernelConnected(
            reactor: next,
            connection: ConnectionRegistration(
              identity: identityValue,
              slot: slot,
              generation: generation,
            ),
          )
        } else {
          produce KernelConnecting(
            reactor: next,
            connection: PendingRegistration(
              identity: identityValue,
              slot: slot,
              generation: generation,
            ),
          )
        },
      }
    },
  }
}

export function finishConnect(
  reactor: =Kernel,
  connection: KernelPendingConnection,
): =KernelFinishConnectStep {
  let PendingRegistration(tokenIdentity, slot, generation) = connection
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: pendingKind,
  ) {
    DescriptorRejected(=next, code) => KernelFinishConnectFailed(reactor: next, code: code),
    DescriptorFound(=next, descriptor) => {
      let =errorStorage = makeSocketError()
      let =lengthStorage = makeSocketLength()
      setSocketLength(of: *lengthStorage, to: socketOptionBytes)
      let status = getSocketOptionRaw(
        descriptor: descriptor,
        level: socketLevel,
        option: socketErrorOption,
        value: *errorStorage,
        length: *lengthStorage,
      ).value
      let callCode = hostErrno.value
      let socketCode = socketError(of: *errorStorage).value
      releaseSocketError(of: errorStorage)
      releaseSocketLength(of: lengthStorage)
      produce if (status != 0) {
        produce failPendingConnection(
          reactor: next,
          tokenIdentity: tokenIdentity,
          slot: slot,
          generation: generation,
          code: callCode,
        )
      } else if (socketCode == inProgress.value || socketCode == alreadyInProgress.value) {
        produce KernelConnectionPending(
          reactor: next,
          connection: PendingRegistration(
            identity: tokenIdentity,
            slot: slot,
            generation: generation,
          ),
        )
      } else if (socketCode != 0) {
        produce failPendingConnection(
          reactor: next,
          tokenIdentity: tokenIdentity,
          slot: slot,
          generation: generation,
          code: socketCode,
        )
      } else {
        produce match changeKindAndInterest(
          reactor: next,
          slot: slot,
          kind: connectionKind,
          interest: pollReadable,
        ) {
          KernelWatching(=changed) => KernelConnectionFinished(
            reactor: changed,
            connection: ConnectionRegistration(
              identity: tokenIdentity,
              slot: slot,
              generation: generation,
            ),
          ),
          KernelWatchFailed(=changed, code) => failPendingConnection(
            reactor: changed,
            tokenIdentity: tokenIdentity,
            slot: slot,
            generation: generation,
            code: code,
          ),
        }
      }
    },
  }
}

function failPendingConnection(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  code: Int,
): =KernelFinishConnectStep {
  return match closeExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: pendingKind,
  ) {
    KernelRegistrationClosed(=closed) => KernelFinishConnectFailed(
      reactor: closed,
      code: code,
    ),
    KernelRegistrationCloseFailed(=closed, _) => KernelFinishConnectFailed(
      reactor: closed,
      code: code,
    ),
  }
}

export function wait(reactor: =Kernel, milliseconds: Int): =KernelWaitStep {
  if (milliseconds < 0 || milliseconds > 86400000) {
    return KernelWaitFailed(reactor: reactor, code: invalidArgument.value)
  }
  return drainReady(reactor: reactor, milliseconds: milliseconds)
}

function drainReady(reactor: =Kernel, milliseconds: Int): =KernelWaitStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  if (readyCursor < readyCount) {
    let token = readyToken(of: *tokens, index: readyCursor).value
    let bits = readyBits(of: *events, index: readyCursor).value
    let slot = match token % 65536 { Ok(value) => value, Err(_) => -1 }
    let generation = match token / 65536 { Ok(value) => value, Err(_) => -1 }
    let valid = if (slot >= 0 && slot < capacity) {
      produce slotWord(of: *words, index: slotIndex(capacity: capacity, region: generationRegion, slot: slot)).value == generation
        && slotWord(of: *words, index: slotIndex(capacity: capacity, region: kindRegion, slot: slot)).value != freeKind
    } else {
      produce false
    }
    let currentBits = if (valid) {
      let activeIndex = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: slot)).value
      produce filterReadyBits(
        bits: bits,
        interest: pollInterest(of: *polls, index: activeIndex),
      )
    } else {
      produce 0
    }
    let =state = KernelReactor(
      identity: identity,
      words: words,
      polls: polls,
      tokens: tokens,
      events: events,
      rfd: rfd,
      readyCount: readyCount,
      readyCursor: exactAdd(left: readyCursor, right: 1),
      alwaysReadyCount: alwaysReadyCount,
      alwaysReadyCursor: alwaysReadyCursor,
      turn: turn,
      capacity: capacity,
      activeCount: activeCount,
      freeHead: freeHead,
    )
    return if (currentBits != 0) {
      produce readyEvent(reactor: state, slot: slot, bits: currentBits)
    } else {
      produce drainReady(reactor: state, milliseconds: milliseconds)
    }
  }
  let AlwaysReadySearch(=words, =polls, always) = if (alwaysReadyCount > 0 && activeCount > 0) {
    produce findAlwaysReady(
      words: words,
      polls: polls,
      capacity: capacity,
      activeCount: activeCount,
      start: alwaysReadyCursor,
      examined: 0,
    )
  } else {
    produce AlwaysReadySearch(words: words, polls: polls, index: None)
  }
  let immediate = match always { Some(_) => true, None => false }
  if (turn == AlwaysReadyTurn && immediate) {
    let index = match always { Some(value) => value, None => panic("always-ready selection missing") }
    let slot = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeSlotRegion, slot: index)).value
    let bits = interestBits(interest: pollInterest(of: *polls, index: index)).value
    return readyEvent(
      reactor: KernelReactor(
        identity: identity,
        words: words,
        polls: polls,
        tokens: tokens,
        events: events,
        rfd: rfd,
        readyCount: readyCount,
        readyCursor: readyCursor,
        alwaysReadyCount: alwaysReadyCount,
        alwaysReadyCursor: match exactAdd(left: index, right: 1) % activeCount {
          Ok(value) => value,
          Err(_) => 0,
        },
        turn: PollerTurn,
        capacity: capacity,
        activeCount: activeCount,
        freeHead: freeHead,
      ),
      slot: slot,
      bits: bits,
    )
  }
  let status = reactorWait(
    rfd: HostInt(value: rfd),
    tokens: *tokens,
    events: *events,
    maxEvents: HostInt(value: batchSize),
    milliseconds: HostInt(value: if (immediate) { produce 0 } else { produce milliseconds }),
  ).value
  let code = hostErrno.value
  let =state = KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: if (status > 0) { produce status } else { produce 0 },
    readyCursor: 0,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: status > 0 && immediate ? AlwaysReadyTurn : PollerTurn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  )
  if (status < 0 && code == interrupted.value) {
    return drainReady(reactor: state, milliseconds: milliseconds)
  }
  if (status < 0) {
    return KernelWaitFailed(reactor: state, code: code)
  }
  if (status > 0) {
    return drainReady(reactor: state, milliseconds: milliseconds)
  }
  return match always {
    None => KernelTimedOut(reactor: state),
    Some(index) => {
      let KernelReactor(stateIdentity, =stateWords, =statePolls, =stateTokens, =stateEvents, stateRfd, stateReadyCount, stateReadyCursor, stateAlwaysCount, _, _, stateCapacity, stateActiveCount, stateFreeHead) = state
      let slot = slotWord(of: *stateWords, index: slotIndex(capacity: stateCapacity, region: activeSlotRegion, slot: index)).value
      let bits = interestBits(interest: pollInterest(of: *statePolls, index: index)).value
      produce readyEvent(
        reactor: KernelReactor(
          identity: stateIdentity,
          words: stateWords,
          polls: statePolls,
          tokens: stateTokens,
          events: stateEvents,
          rfd: stateRfd,
          readyCount: stateReadyCount,
          readyCursor: stateReadyCursor,
          alwaysReadyCount: stateAlwaysCount,
          alwaysReadyCursor: match exactAdd(left: index, right: 1) % stateActiveCount {
            Ok(value) => value,
            Err(_) => 0,
          },
          turn: PollerTurn,
          capacity: stateCapacity,
          activeCount: stateActiveCount,
          freeHead: stateFreeHead,
        ),
        slot: slot,
        bits: bits,
      )
    },
  }
}

function filterReadyBits(bits: Int, interest: HostShort): Int {
  let current = interestBits(interest: interest).value
  let readable = match flagPresence(value: bits, flag: 1) {
    FlagPresent => match flagPresence(value: current, flag: 1) {
      FlagPresent => 1,
      FlagAbsent => 0,
    },
    FlagAbsent => 0,
  }
  let writable = match flagPresence(value: bits, flag: 2) {
    FlagPresent => match flagPresence(value: current, flag: 2) {
      FlagPresent => 2,
      FlagAbsent => 0,
    },
    FlagAbsent => 0,
  }
  let closed = match flagPresence(value: bits, flag: 4) {
    FlagPresent => 4,
    FlagAbsent => 0,
  }
  let error = match flagPresence(value: bits, flag: 8) {
    FlagPresent => 8,
    FlagAbsent => 0,
  }
  return exactAdd(
    left: exactAdd(left: readable, right: writable),
    right: exactAdd(left: closed, right: error),
  )
}

type =AlwaysReadySearch = AlwaysReadySearch(
  words: =SlotWords,
  polls: =PollDescriptors,
  index: Option<Int>,
)

function findAlwaysReady(
  words: =SlotWords,
  polls: =PollDescriptors,
  capacity: Int,
  activeCount: Int,
  start: Int,
  examined: Int,
): =AlwaysReadySearch {
  if (examined == activeCount) {
    return AlwaysReadySearch(words: words, polls: polls, index: None)
  }
  let index = match exactAdd(left: start, right: examined) % activeCount {
    Ok(value) => value,
    Err(_) => 0,
  }
  let marker = pollResult(of: *polls, index: index).value
  let interest = pollInterest(of: *polls, index: index).value
  let slot = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeSlotRegion, slot: index)).value
  return if (marker == 1 && interest != 0 && slot >= 0) {
    produce AlwaysReadySearch(words: words, polls: polls, index: Some(index))
  } else {
    produce findAlwaysReady(
      words: words,
      polls: polls,
      capacity: capacity,
      activeCount: activeCount,
      start: start,
      examined: exactAdd(left: examined, right: 1),
    )
  }
}

function readyEvent(
  reactor: =Kernel,
  slot: Int,
  bits: Int,
): =KernelWaitStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let kind = slotWord(of: *words, index: slotIndex(capacity: capacity, region: kindRegion, slot: slot)).value
  let generation = slotWord(of: *words, index: slotIndex(capacity: capacity, region: generationRegion, slot: slot)).value
  let identityValue = identity
  let readable = flagPresence(value: bits, flag: 1)
  let writable = flagPresence(value: bits, flag: 2)
  let closed = match flagPresence(value: bits, flag: 4) {
    FlagPresent => FlagPresent,
    FlagAbsent => flagPresence(value: bits, flag: 8),
  }
  let =state = KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  )
  return if (kind == listenerKind) {
    produce KernelReady(
      reactor: state,
      event: KernelListenerEvent(listener: ListenerRegistration(
        identity: identityValue,
        slot: slot,
        generation: generation,
      )),
    )
  } else if (kind == pendingKind) {
    produce KernelReady(
      reactor: state,
      event: KernelPendingEvent(connection: PendingRegistration(
        identity: identityValue,
        slot: slot,
        generation: generation,
      )),
    )
  } else if (kind == connectionKind) {
    produce KernelReady(
      reactor: state,
      event: KernelConnectionEvent(
        connection: ConnectionRegistration(
          identity: identityValue,
          slot: slot,
          generation: generation,
        ),
        readable: readable,
        writable: writable,
        closed: closed,
      ),
    )
  } else if (kind == readKind) {
    produce KernelReady(
      reactor: state,
      event: KernelReadEvent(
        channel: ReadRegistration(
          identity: identityValue,
          slot: slot,
          generation: generation,
        ),
        closed: closed,
      ),
    )
  } else if (kind == writeKind) {
    produce KernelReady(
      reactor: state,
      event: KernelWriteEvent(
        channel: WriteRegistration(
          identity: identityValue,
          slot: slot,
          generation: generation,
        ),
        closed: closed,
      ),
    )
  } else {
    produce KernelWaitFailed(reactor: state, code: ioError.value)
  }
}

export function accept(reactor: =Kernel, listener: KernelListener): =KernelAcceptStep {
  let ListenerRegistration(tokenIdentity, slot, generation) = listener
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: listenerKind,
  ) {
    DescriptorRejected(=next, code) => KernelAcceptFailed(reactor: next, code: code),
    DescriptorFound(=next, descriptor) => {
      let accepted = acceptInterrupted(descriptor: descriptor)
      let code = hostErrno.value
      produce if (accepted == invalidDescriptor) {
        produce KernelAcceptFailed(reactor: next, code: code)
      } else {
        let configured = configure(descriptor: accepted)
        produce if (match configured {
          HostConfigured => false,
          HostConfigurationFailed(_) => true,
        }) {
          let configurationCode = match configured {
            HostConfigured => invalidArgument.value,
            HostConfigurationFailed(found) => found,
          }
          closeUnregistered(descriptor: accepted)
          produce KernelAcceptFailed(reactor: next, code: configurationCode)
        } else {
          let DescriptorFamily(=withFamily, family) = descriptorFamily(
            reactor: next,
            slot: slot,
          )
          produce match register(
            reactor: withFamily,
            descriptor: accepted,
            kind: connectionKind,
            interest: pollReadable,
            family: family,
          ) {
            RegistrationFailed(=after, registrationCode) => {
              closeUnregistered(descriptor: accepted)
              produce KernelAcceptFailed(reactor: after, code: registrationCode)
            },
            RegistrationAdded(=after, acceptedSlot, acceptedGeneration, identityValue) =>
              KernelAccepted(
                reactor: after,
                connection: ConnectionRegistration(
                  identity: identityValue,
                  slot: acceptedSlot,
                  generation: acceptedGeneration,
                ),
              ),
          }
        }
      }
    },
  }
}

function acceptInterrupted(descriptor: RawDescriptor): RawDescriptor {
  let accepted = hostAccept(
    descriptor: descriptor,
    address: noSocketAddress,
    length: noSocketLength,
  )
  let code = hostErrno.value
  return if (accepted == invalidDescriptor && code == interrupted.value) {
    produce acceptInterrupted(descriptor: descriptor)
  } else {
    produce accepted
  }
}

export function localPort(reactor: =Kernel, listener: KernelListener): =KernelPortStep {
  let ListenerRegistration(tokenIdentity, slot, generation) = listener
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: listenerKind,
  ) {
    DescriptorRejected(=next, code) => KernelPortFailed(reactor: next, code: code),
    DescriptorFound(=next, descriptor) => {
      let DescriptorFamily(=withFamily, family) = descriptorFamily(
        reactor: next,
        slot: slot,
      )
      produce if (family == ipv4Family.value) {
        produce ipv4LocalPort(reactor: withFamily, descriptor: descriptor)
      } else if (family == ipv6Family.value) {
        produce ipv6LocalPort(reactor: withFamily, descriptor: descriptor)
      } else {
        produce KernelPortFailed(reactor: withFamily, code: familyUnsupported.value)
      }
    },
  }
}

function ipv4LocalPort(reactor: =Kernel, descriptor: RawDescriptor): =KernelPortStep {
  let =address = makeIpv4Address()
  let =length = makeSocketLength()
  setSocketLength(of: *length, to: ipv4AddressBytes)
  let status = hostIpv4SocketName(
    descriptor: descriptor,
    address: mutableSocketAddress(
      of: ipv4AddressPointer(of: *address),
    ),
    length: *length,
  ).value
  let code = hostErrno.value
  let networkPort = ipv4Port(of: *address).value
  releaseIpv4Address(of: address)
  releaseSocketLength(of: length)
  return if (status != 0) {
    produce KernelPortFailed(reactor: reactor, code: code)
  } else {
    produce KernelPort(
      reactor: reactor,
      port: hostToPort(port: NetworkPort(value: networkPort)).value,
    )
  }
}

function ipv6LocalPort(reactor: =Kernel, descriptor: RawDescriptor): =KernelPortStep {
  let =address = makeIpv6Address()
  let =length = makeSocketLength()
  setSocketLength(of: *length, to: ipv6AddressBytes)
  let status = hostIpv6SocketName(
    descriptor: descriptor,
    address: mutableSocketAddress(
      of: ipv6AddressPointer(of: *address),
    ),
    length: *length,
  ).value
  let code = hostErrno.value
  let networkPort = ipv6Port(of: *address).value
  releaseIpv6Address(of: address)
  releaseSocketLength(of: length)
  return if (status != 0) {
    produce KernelPortFailed(reactor: reactor, code: code)
  } else {
    produce KernelPort(
      reactor: reactor,
      port: hostToPort(port: NetworkPort(value: networkPort)).value,
    )
  }
}

export function readConnection(
  reactor: =Kernel,
  connection: KernelConnection,
  destination: =Storage,
  capacity: Int,
): =KernelReadStep {
  let ConnectionRegistration(tokenIdentity, slot, generation) = connection
  return readExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: connectionKind,
    destination: destination,
    capacity: capacity,
  )
}

export function readChannel(
  reactor: =Kernel,
  channel: KernelReadChannel,
  destination: =Storage,
  capacity: Int,
): =KernelReadStep {
  let ReadRegistration(tokenIdentity, slot, generation) = channel
  return readExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: readKind,
    destination: destination,
    capacity: capacity,
  )
}

function readExpected(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  expectedKind: Int,
  destination: =Storage,
  capacity: Int,
): =KernelReadStep {
  if (capacity < 1 || capacity > 67108864) {
    return KernelRead(
      reactor: reactor,
      storage: destination,
      count: -1,
      code: invalidArgument.value,
    )
  }
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: expectedKind,
  ) {
    DescriptorRejected(=next, code) => KernelRead(
      reactor: next,
      storage: destination,
      count: -1,
      code: code,
    ),
    DescriptorFound(=next, descriptor) => {
      let InterruptedRead(=storage, count, code) = readInterrupted(
        descriptor: descriptor,
        destination: destination,
        capacity: capacity,
      )
      produce KernelRead(
        reactor: next,
        storage: storage,
        count: count,
        code: code,
      )
    },
  }
}

function readInterrupted(
  descriptor: RawDescriptor,
  destination: =Storage,
  capacity: Int,
): =InterruptedRead {
  let result = hostRead(
    descriptor: descriptor,
    destination: *destination,
    capacity: HostSize(value: capacity),
  ).value
  let code = hostErrno.value
  return if (result < 0 && code == interrupted.value) {
    produce readInterrupted(
      descriptor: descriptor,
      destination: destination,
      capacity: capacity,
    )
  } else {
    produce InterruptedRead(storage: destination, count: result, code: code)
  }
}

export function writeConnection(
  reactor: =Kernel,
  connection: KernelConnection,
  contents: Bytes,
  length: Int,
): =KernelWriteStep {
  let ConnectionRegistration(tokenIdentity, slot, generation) = connection
  return writeExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: connectionKind,
    contents: contents,
    length: length,
    socket: SocketTarget,
  )
}

/// `writeConnection` for the suffix of `contents` starting at `from`, sent in
/// place without slicing. An empty suffix makes no host call.
export function writeConnectionFrom(
  reactor: =Kernel,
  connection: KernelConnection,
  contents: Bytes,
  from: Int,
): =KernelWriteStep {
  let ConnectionRegistration(tokenIdentity, slot, generation) = connection
  let length = match bytes.length(of: contents) - from {
    Ok(value) => value,
    Err(_) => -1,
  }
  if (from < 0 || length < 0) {
    return KernelWrite(reactor: reactor, count: -1, code: invalidArgument.value)
  }
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: connectionKind,
  ) {
    DescriptorRejected(=next, code) => KernelWrite(reactor: next, count: -1, code: code),
    DescriptorFound(=next, descriptor) => if (length == 0) {
      produce KernelWrite(reactor: next, count: 0, code: 0)
    } else {
      let count = writeInterrupted(
        descriptor: descriptor,
        contents: contents,
        from: from,
        length: length,
        socket: SocketTarget,
      )
      let code = hostErrno.value
      produce KernelWrite(reactor: next, count: count, code: code)
    },
  }
}

export function writeChannel(
  reactor: =Kernel,
  channel: KernelWriteChannel,
  contents: Bytes,
  length: Int,
): =KernelWriteStep {
  let WriteRegistration(tokenIdentity, slot, generation) = channel
  return writeExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: writeKind,
    contents: contents,
    length: length,
    socket: StreamTarget,
  )
}

type WriteTarget =
  | SocketTarget
  | StreamTarget

function writeExpected(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  expectedKind: Int,
  contents: Bytes,
  length: Int,
  socket: WriteTarget,
): =KernelWriteStep {
  if (length < 0 || length > bytes.length(of: contents)) {
    return KernelWrite(
      reactor: reactor,
      count: -1,
      code: invalidArgument.value,
    )
  }
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: expectedKind,
  ) {
    DescriptorRejected(=next, code) => KernelWrite(reactor: next, count: -1, code: code),
    DescriptorFound(=next, descriptor) => {
      let count = writeInterrupted(
        descriptor: descriptor,
        contents: contents,
        from: 0,
        length: length,
        socket: socket,
      )
      let code = hostErrno.value
      produce KernelWrite(reactor: next, count: count, code: code)
    },
  }
}

function writeInterrupted(
  descriptor: RawDescriptor,
  contents: Bytes,
  from: Int,
  length: Int,
  socket: WriteTarget,
): Int {
  let result = if (socket == SocketTarget) {
    // Startup ignores SIGPIPE for all managed writers, including ordinary
    // pipes and inherited stdio; socket sends need no separate signal flag.
    produce hostSend(
      descriptor: descriptor,
      contents: *contents atBytes from,
      length: HostSize(value: length),
      flags: HostInt(value: 0),
    ).value
  } else {
    produce hostWrite(
      descriptor: descriptor,
      contents: *contents atBytes from,
      length: HostSize(value: length),
    ).value
  }
  let code = hostErrno.value
  return if (result < 0 && code == interrupted.value) {
    produce writeInterrupted(
      descriptor: descriptor,
      contents: contents,
      from: from,
      length: length,
      socket: socket,
    )
  } else {
    produce result
  }
}

/// Gather `head` then `body` into one writev(2) on a connection without
/// concatenating them. EINTR is retried; the count may be partial.
export function writeConnectionPair(
  reactor: =Kernel,
  connection: KernelConnection,
  head: Bytes,
  body: Bytes,
): =KernelWriteStep {
  let ConnectionRegistration(tokenIdentity, slot, generation) = connection
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: connectionKind,
  ) {
    DescriptorRejected(=next, code) => KernelWrite(reactor: next, count: -1, code: code),
    DescriptorFound(=next, descriptor) => {
      let VectorWrite(count, code, _) = ioBuffer.writeVector(
        descriptor: descriptor,
        chunks: [head, body],
      )
      produce KernelWrite(reactor: next, count: count, code: code)
    },
  }
}

export function watchConnection(
  reactor: =Kernel,
  connection: KernelConnection,
  interest: Int,
): =KernelWatchStep {
  let ConnectionRegistration(tokenIdentity, slot, generation) = connection
  if (interest < 0 || interest > 3) {
    return KernelWatchFailed(reactor: reactor, code: invalidArgument.value)
  }
  let encoded = if (interest == 0) {
    produce HostShort(value: 0)
  } else if (interest == 1) {
    produce pollReadable
  } else if (interest == 2) {
    produce pollWritable
  } else {
    produce pollReadableAndWritable
  }
  return watchExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: connectionKind,
    interest: encoded,
  )
}

/// Whether an adopted channel's readiness is reported.
export type KernelChannelWatch =
  | KernelWatchActive
  | KernelWatchPaused

export function watchRead(
  reactor: =Kernel,
  channel: KernelReadChannel,
  active: KernelChannelWatch,
): =KernelWatchStep {
  let ReadRegistration(tokenIdentity, slot, generation) = channel
  return watchExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: readKind,
    interest: if (active == KernelWatchActive) { produce pollReadable } else { produce HostShort(value: 0) },
  )
}

export function watchWrite(
  reactor: =Kernel,
  channel: KernelWriteChannel,
  active: KernelChannelWatch,
): =KernelWatchStep {
  let WriteRegistration(tokenIdentity, slot, generation) = channel
  return watchExpected(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: writeKind,
    interest: if (active == KernelWatchActive) { produce pollWritable } else { produce HostShort(value: 0) },
  )
}

function watchExpected(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  expectedKind: Int,
  interest: HostShort,
): =KernelWatchStep {
  return match validate(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: expectedKind,
  ) {
    RegistrationRejected(=next, code) => KernelWatchFailed(reactor: next, code: code),
    RegistrationValid(=next) => changeKindAndInterest(
      reactor: next,
      slot: slot,
      kind: expectedKind,
      interest: interest,
    ),
  }
}

export function closeListener(reactor: =Kernel, listener: KernelListener): =KernelCloseStep {
  let ListenerRegistration(identity, slot, generation) = listener
  return closeExpected(
    reactor: reactor,
    tokenIdentity: identity,
    slot: slot,
    generation: generation,
    expectedKind: listenerKind,
  )
}

export function closePending(
  reactor: =Kernel,
  connection: KernelPendingConnection,
): =KernelCloseStep {
  let PendingRegistration(identity, slot, generation) = connection
  return closeExpected(
    reactor: reactor,
    tokenIdentity: identity,
    slot: slot,
    generation: generation,
    expectedKind: pendingKind,
  )
}

export function closeConnection(
  reactor: =Kernel,
  connection: KernelConnection,
): =KernelCloseStep {
  let ConnectionRegistration(identity, slot, generation) = connection
  return closeExpected(
    reactor: reactor,
    tokenIdentity: identity,
    slot: slot,
    generation: generation,
    expectedKind: connectionKind,
  )
}

export function closeRead(reactor: =Kernel, channel: KernelReadChannel): =KernelCloseStep {
  let ReadRegistration(identity, slot, generation) = channel
  return closeExpected(
    reactor: reactor,
    tokenIdentity: identity,
    slot: slot,
    generation: generation,
    expectedKind: readKind,
  )
}

export function closeWrite(reactor: =Kernel, channel: KernelWriteChannel): =KernelCloseStep {
  let WriteRegistration(identity, slot, generation) = channel
  return closeExpected(
    reactor: reactor,
    tokenIdentity: identity,
    slot: slot,
    generation: generation,
    expectedKind: writeKind,
  )
}

function closeExpected(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  expectedKind: Int,
): =KernelCloseStep {
  return match descriptorFor(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: expectedKind,
  ) {
    DescriptorRejected(=next, code) => KernelRegistrationCloseFailed(
      reactor: next,
      code: code,
    ),
    DescriptorFound(=next, descriptor) => {
      let Unregistered(=unregistered, removalCode) = unregister(reactor: next, slot: slot)
      let status = hostClose(descriptor: descriptor).value
      let code = hostErrno.value
      produce if (status == 0 && removalCode == 0) {
        produce KernelRegistrationClosed(reactor: unregistered)
      } else {
        produce KernelRegistrationCloseFailed(
          reactor: unregistered,
          code: if (removalCode != 0) { produce removalCode } else { produce code },
        )
      }
    },
  }
}

export function adoptRead(
  reactor: =Kernel,
  descriptor: RawDescriptor,
): =KernelAdoptReadStep {
  if (descriptor == invalidDescriptor) {
    return KernelReadAdoptFailed(
      reactor: reactor,
      descriptor: descriptor,
      code: invalidArgument.value,
    )
  }
  let configured = configure(descriptor: descriptor)
  if (match configured { HostConfigured => false, HostConfigurationFailed(_) => true }) {
    let code = match configured {
      HostConfigured => invalidArgument.value,
      HostConfigurationFailed(found) => found,
    }
    return KernelReadAdoptFailed(
      reactor: reactor,
      descriptor: descriptor,
      code: code,
    )
  }
  return match register(
    reactor: reactor,
    descriptor: descriptor,
    kind: readKind,
    interest: pollReadable,
    family: 0,
  ) {
    RegistrationFailed(=next, code) => KernelReadAdoptFailed(
      reactor: next,
      descriptor: descriptor,
      code: code,
    ),
    RegistrationAdded(=next, slot, generation, identity) => KernelReadAdopted(
      reactor: next,
      channel: ReadRegistration(
        identity: identity,
        slot: slot,
        generation: generation,
      ),
    ),
  }
}

export function adoptWrite(
  reactor: =Kernel,
  descriptor: RawDescriptor,
): =KernelAdoptWriteStep {
  if (descriptor == invalidDescriptor) {
    return KernelWriteAdoptFailed(
      reactor: reactor,
      descriptor: descriptor,
      code: invalidArgument.value,
    )
  }
  let configured = configure(descriptor: descriptor)
  if (match configured { HostConfigured => false, HostConfigurationFailed(_) => true }) {
    let code = match configured {
      HostConfigured => invalidArgument.value,
      HostConfigurationFailed(found) => found,
    }
    return KernelWriteAdoptFailed(
      reactor: reactor,
      descriptor: descriptor,
      code: code,
    )
  }
  return match register(
    reactor: reactor,
    descriptor: descriptor,
    kind: writeKind,
    interest: HostShort(value: 0),
    family: 0,
  ) {
    RegistrationFailed(=next, code) => KernelWriteAdoptFailed(
      reactor: next,
      descriptor: descriptor,
      code: code,
    ),
    RegistrationAdded(=next, slot, generation, identity) => KernelWriteAdopted(
      reactor: next,
      channel: WriteRegistration(
        identity: identity,
        slot: slot,
        generation: generation,
      ),
    ),
  }
}

export function close(reactor: =Kernel): Result<Closed, KernelFailure> {
  return closeAll(reactor: reactor, firstError: 0)
}

function closeAll(
  reactor: =Kernel,
  firstError: Int,
): Result<Closed, KernelFailure> {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  if (activeCount == 0) {
    let status = reactorClose(rfd: HostInt(value: rfd)).value
    let code = hostErrno.value
    releaseSlotWords(of: words)
    releasePollDescriptors(of: polls)
    releaseReadyTokens(of: tokens)
    releaseReadyEvents(of: events)
    return if (firstError == 0 && status == 0) {
      produce Ok(Closed)
    } else {
      produce Err(KernelFailure(code: if (firstError != 0) { produce firstError } else { produce code }))
    }
  }
  let lastIndex = exactSubtract(left: activeCount, right: 1)
  let slot = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeSlotRegion, slot: lastIndex)).value
  let descriptor = pollDescriptor(of: *polls, index: lastIndex)
  let Unregistered(=next, removalCode) = unregister(
    reactor: KernelReactor(
      identity: identity,
      words: words,
      polls: polls,
      tokens: tokens,
      events: events,
      rfd: rfd,
      readyCount: readyCount,
      readyCursor: readyCursor,
      alwaysReadyCount: alwaysReadyCount,
      alwaysReadyCursor: alwaysReadyCursor,
      turn: turn,
      capacity: capacity,
      activeCount: activeCount,
      freeHead: freeHead,
    ),
    slot: slot,
  )
  let status = hostClose(descriptor: descriptor).value
  let code = hostErrno.value
  let nextError = if (firstError != 0) {
    produce firstError
  } else if (removalCode != 0) {
    produce removalCode
  } else if (status != 0) {
    produce code
  } else {
    produce 0
  }
  return closeAll(reactor: next, firstError: nextError)
}

type =RegisterStep =
  | RegistrationAdded(
      reactor: =Kernel,
      slot: Int,
      generation: Int,
      identity: Identity,
    )
  | RegistrationFailed(reactor: =Kernel, code: Int)

function register(
  reactor: =Kernel,
  descriptor: RawDescriptor,
  kind: Int,
  interest: HostShort,
  family: Int,
): =RegisterStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  if (descriptor == invalidDescriptor) {
    return RegistrationFailed(
      reactor: KernelReactor(
        identity: identity,
        words: words,
        polls: polls,
        tokens: tokens,
        events: events,
        rfd: rfd,
        readyCount: readyCount,
        readyCursor: readyCursor,
        alwaysReadyCount: alwaysReadyCount,
        alwaysReadyCursor: alwaysReadyCursor,
        turn: turn,
        capacity: capacity,
        activeCount: activeCount,
        freeHead: freeHead,
      ),
      code: invalidArgument.value,
    )
  }
  if (freeHead < 0 || activeCount >= capacity) {
    return RegistrationFailed(
      reactor: KernelReactor(
        identity: identity,
        words: words,
        polls: polls,
        tokens: tokens,
        events: events,
        rfd: rfd,
        readyCount: readyCount,
        readyCursor: readyCursor,
        alwaysReadyCount: alwaysReadyCount,
        alwaysReadyCursor: alwaysReadyCursor,
        turn: turn,
        capacity: capacity,
        activeCount: activeCount,
        freeHead: freeHead,
      ),
      code: noSpace.value,
    )
  }
  let nextFree = slotWord(of: *words, index: slotIndex(capacity: capacity, region: freeNextRegion, slot: freeHead)).value
  let previousGeneration = slotWord(of: *words, index: slotIndex(capacity: capacity, region: generationRegion, slot: freeHead)).value
  // Never wrap a generation: an ancient token must remain stale forever.
  // Exhausting one slot retires only that slot and continues through the
  // bounded free list. Eventually ENOSPC is explicit rather than ABA.
  if (previousGeneration == 140737488355327) {
    return register(
      reactor: KernelReactor(
        identity: identity,
        words: words,
        polls: polls,
        tokens: tokens,
        events: events,
        rfd: rfd,
        readyCount: readyCount,
        readyCursor: readyCursor,
        alwaysReadyCount: alwaysReadyCount,
        alwaysReadyCursor: alwaysReadyCursor,
        turn: turn,
        capacity: capacity,
        activeCount: activeCount,
        freeHead: nextFree,
      ),
      descriptor: descriptor,
      kind: kind,
      interest: interest,
      family: family,
    )
  }
  let generation = exactAdd(left: previousGeneration, right: 1)
  let status = reactorSet(
    rfd: HostInt(value: rfd),
    fd: descriptor,
    interestBits: interestBits(interest: interest),
    token: HostWord(value: exactAdd(
      left: exactMultiply(left: generation, right: 65536),
      right: freeHead,
    )),
    isAdd: HostInt(value: 1),
  ).value
  let code = hostErrno.value
  let alwaysReady = status < 0 && code == operationNotPermitted.value
  let DuplicateCheck(=polls, duplicate) = if (alwaysReady) {
    produce checkDuplicate(polls: polls, descriptor: descriptor, activeCount: activeCount, index: 0)
  } else {
    produce DuplicateCheck(polls: polls, found: NoDuplicate)
  }
  if (duplicate == DuplicateFound) {
    return RegistrationFailed(reactor: KernelReactor(
      identity: identity,
      words: words,
      polls: polls,
      tokens: tokens,
      events: events,
      rfd: rfd,
      readyCount: readyCount,
      readyCursor: readyCursor,
      alwaysReadyCount: alwaysReadyCount,
      alwaysReadyCursor: alwaysReadyCursor,
      turn: turn,
      capacity: capacity,
      activeCount: activeCount,
      freeHead: freeHead,
    ), code: alreadyExists.value)
  }
  if (status < 0 && !alwaysReady) {
    return RegistrationFailed(reactor: KernelReactor(
      identity: identity,
      words: words,
      polls: polls,
      tokens: tokens,
      events: events,
      rfd: rfd,
      readyCount: readyCount,
      readyCursor: readyCursor,
      alwaysReadyCount: alwaysReadyCount,
      alwaysReadyCursor: alwaysReadyCursor,
      turn: turn,
      capacity: capacity,
      activeCount: activeCount,
      freeHead: freeHead,
    ), code: code)
  }
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: generationRegion, slot: freeHead), value: HostWord(value: generation))
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: kindRegion, slot: freeHead), value: HostWord(value: kind))
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: freeHead), value: HostWord(value: activeCount))
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: familyRegion, slot: freeHead), value: HostWord(value: family))
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: activeSlotRegion, slot: activeCount), value: HostWord(value: freeHead))
  setPollDescriptor(of: *polls, index: activeCount, value: descriptor)
  setPollInterest(of: *polls, index: activeCount, value: interest)
  setPollResult(
    of: *polls,
    index: activeCount,
    value: HostShort(value: if (alwaysReady) { produce 1 } else { produce 0 }),
  )
  return RegistrationAdded(
    reactor: KernelReactor(
      identity: identity,
      words: words,
      polls: polls,
      tokens: tokens,
      events: events,
      rfd: rfd,
      readyCount: readyCount,
      readyCursor: readyCursor,
      alwaysReadyCount: if (alwaysReady) {
        produce exactAdd(left: alwaysReadyCount, right: 1)
      } else {
        produce alwaysReadyCount
      },
      alwaysReadyCursor: alwaysReadyCursor,
      turn: turn,
      capacity: capacity,
      activeCount: exactAdd(left: activeCount, right: 1),
      freeHead: nextFree,
    ),
    slot: freeHead,
    generation: generation,
    identity: identity,
  )
}

type Duplicate =
  | DuplicateFound
  | NoDuplicate

type =DuplicateCheck = DuplicateCheck(polls: =PollDescriptors, found: Duplicate)

function checkDuplicate(
  polls: =PollDescriptors,
  descriptor: RawDescriptor,
  activeCount: Int,
  index: Int,
): =DuplicateCheck {
  if (index == activeCount) {
    return DuplicateCheck(polls: polls, found: NoDuplicate)
  }
  return if (pollDescriptor(of: *polls, index: index) == descriptor) {
    produce DuplicateCheck(polls: polls, found: DuplicateFound)
  } else {
    produce checkDuplicate(
      polls: polls,
      descriptor: descriptor,
      activeCount: activeCount,
      index: exactAdd(left: index, right: 1),
    )
  }
}

type =UnregisterStep = Unregistered(reactor: =Kernel, code: Int)

function unregister(reactor: =Kernel, slot: Int): =UnregisterStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let activeIndex = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: slot)).value
  let lastIndex = exactSubtract(left: activeCount, right: 1)
  let descriptor = pollDescriptor(of: *polls, index: activeIndex)
  let alwaysReady = pollResult(of: *polls, index: activeIndex).value == 1
  let removalCode = if (alwaysReady) {
    produce 0
  } else {
    let removal = reactorDel(rfd: HostInt(value: rfd), fd: descriptor).value
    produce if (removal < 0) { produce hostErrno.value } else { produce 0 }
  }
  if (activeIndex != lastIndex) {
    let movedSlot = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeSlotRegion, slot: lastIndex)).value
    let movedDescriptor = pollDescriptor(of: *polls, index: lastIndex)
    let movedInterest = pollInterest(of: *polls, index: lastIndex)
    let movedMarker = pollResult(of: *polls, index: lastIndex)
    setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: activeSlotRegion, slot: activeIndex), value: HostWord(value: movedSlot))
    setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: movedSlot), value: HostWord(value: activeIndex))
    setPollDescriptor(of: *polls, index: activeIndex, value: movedDescriptor)
    setPollInterest(of: *polls, index: activeIndex, value: movedInterest)
    setPollResult(of: *polls, index: activeIndex, value: movedMarker)
  }
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: kindRegion, slot: slot), value: HostWord(value: freeKind))
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: slot), value: HostWord(value: -1))
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: freeNextRegion, slot: slot), value: HostWord(value: freeHead))
  return Unregistered(reactor: KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: if (alwaysReady) {
      produce exactSubtract(left: alwaysReadyCount, right: 1)
    } else {
      produce alwaysReadyCount
    },
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: lastIndex,
    freeHead: slot,
  ), code: removalCode)
}

type =ValidationStep =
  | RegistrationValid(reactor: =Kernel)
  | RegistrationRejected(reactor: =Kernel, code: Int)

function validate(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  expectedKind: Int,
): =ValidationStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let sameIdentity = match identities.compare(left: identity, right: tokenIdentity) {
    SameIdentity => true,
    DifferentIdentity => false,
  }
  let inBounds = slot >= 0 && slot < capacity
  let matches = if (sameIdentity && inBounds) {
    produce slotWord(of: *words, index: slotIndex(capacity: capacity, region: kindRegion, slot: slot)).value == expectedKind
      && slotWord(of: *words, index: slotIndex(capacity: capacity, region: generationRegion, slot: slot)).value == generation
  } else {
    produce false
  }
  let =next = KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  )
  return if (matches) {
    produce RegistrationValid(reactor: next)
  } else {
    produce RegistrationRejected(reactor: next, code: invalidArgument.value)
  }
}

type =DescriptorStep =
  | DescriptorFound(reactor: =Kernel, descriptor: RawDescriptor)
  | DescriptorRejected(reactor: =Kernel, code: Int)

function descriptorFor(
  reactor: =Kernel,
  tokenIdentity: Identity,
  slot: Int,
  generation: Int,
  expectedKind: Int,
): =DescriptorStep {
  return match validate(
    reactor: reactor,
    tokenIdentity: tokenIdentity,
    slot: slot,
    generation: generation,
    expectedKind: expectedKind,
  ) {
    RegistrationRejected(=next, code) => DescriptorRejected(reactor: next, code: code),
    RegistrationValid(=next) => {
      let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = next
      let activeIndex = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: slot)).value
      let descriptor = pollDescriptor(of: *polls, index: activeIndex)
      produce DescriptorFound(
        reactor: KernelReactor(
          identity: identity,
          words: words,
          polls: polls,
          tokens: tokens,
          events: events,
          rfd: rfd,
          readyCount: readyCount,
          readyCursor: readyCursor,
          alwaysReadyCount: alwaysReadyCount,
          alwaysReadyCursor: alwaysReadyCursor,
          turn: turn,
          capacity: capacity,
          activeCount: activeCount,
          freeHead: freeHead,
        ),
        descriptor: descriptor,
      )
    },
  }
}

function changeKindAndInterest(
  reactor: =Kernel,
  slot: Int,
  kind: Int,
  interest: HostShort,
): =KernelWatchStep {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let activeIndex = slotWord(of: *words, index: slotIndex(capacity: capacity, region: activeIndexRegion, slot: slot)).value
  if (activeIndex < 0 || activeIndex >= activeCount) {
    return KernelWatchFailed(
      reactor: KernelReactor(
        identity: identity,
        words: words,
        polls: polls,
        tokens: tokens,
        events: events,
        rfd: rfd,
        readyCount: readyCount,
        readyCursor: readyCursor,
        alwaysReadyCount: alwaysReadyCount,
        alwaysReadyCursor: alwaysReadyCursor,
        turn: turn,
        capacity: capacity,
        activeCount: activeCount,
        freeHead: freeHead,
      ),
      code: invalidArgument.value,
    )
  }
  let descriptor = pollDescriptor(of: *polls, index: activeIndex)
  let generation = slotWord(of: *words, index: slotIndex(capacity: capacity, region: generationRegion, slot: slot)).value
  let status = if (pollResult(of: *polls, index: activeIndex).value == 1) {
    produce 0
  } else {
    produce reactorSet(
      rfd: HostInt(value: rfd),
      fd: descriptor,
      interestBits: interestBits(interest: interest),
      token: HostWord(value: exactAdd(
        left: exactMultiply(left: generation, right: 65536),
        right: slot,
      )),
      isAdd: HostInt(value: 0),
    ).value
  }
  let code = hostErrno.value
  if (status < 0) {
    return KernelWatchFailed(reactor: KernelReactor(
      identity: identity,
      words: words,
      polls: polls,
      tokens: tokens,
      events: events,
      rfd: rfd,
      readyCount: readyCount,
      readyCursor: readyCursor,
      alwaysReadyCount: alwaysReadyCount,
      alwaysReadyCursor: alwaysReadyCursor,
      turn: turn,
      capacity: capacity,
      activeCount: activeCount,
      freeHead: freeHead,
    ), code: code)
  }
  setSlotWord(of: *words, index: slotIndex(capacity: capacity, region: kindRegion, slot: slot), value: HostWord(value: kind))
  setPollInterest(of: *polls, index: activeIndex, value: interest)
  return KernelWatching(reactor: KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  ))
}

function interestBits(interest: HostShort): HostInt {
  let readable = match flagPresence(value: interest.value, flag: pollReadable.value) {
    FlagPresent => 1,
    FlagAbsent => 0,
  }
  let writable = match flagPresence(value: interest.value, flag: pollWritable.value) {
    FlagPresent => 2,
    FlagAbsent => 0,
  }
  return HostInt(value: exactAdd(left: readable, right: writable))
}

type =DescriptorFamily = DescriptorFamily(reactor: =Kernel, family: Int)

function descriptorFamily(reactor: =Kernel, slot: Int): =DescriptorFamily {
  let KernelReactor(identity, =words, =polls, =tokens, =events, rfd, readyCount, readyCursor, alwaysReadyCount, alwaysReadyCursor, turn, capacity, activeCount, freeHead) = reactor
  let found = slotWord(
    of: *words,
    index: slotIndex(capacity: capacity, region: familyRegion, slot: slot),
  ).value
  return DescriptorFamily(reactor: KernelReactor(
    identity: identity,
    words: words,
    polls: polls,
    tokens: tokens,
    events: events,
    rfd: rfd,
    readyCount: readyCount,
    readyCursor: readyCursor,
    alwaysReadyCount: alwaysReadyCount,
    alwaysReadyCursor: alwaysReadyCursor,
    turn: turn,
    capacity: capacity,
    activeCount: activeCount,
    freeHead: freeHead,
  ), family: found)
}

function slotIndex(
  capacity: Int,
  region: Int,
  slot: Int,
): Int {
  return exactAdd(left: exactMultiply(left: region, right: capacity), right: slot)
}

function configure(
  descriptor: RawDescriptor,
): HostConfiguration {
  let descriptorFlags = getFlags(descriptor: descriptor, command: getDescriptorFlags).value
  let descriptorFlagsCode = hostErrno.value
  if (descriptorFlags < 0) {
    return HostConfigurationFailed(code: descriptorFlagsCode)
  }
  let descriptorStatus = setFlags(
    descriptor: descriptor,
    command: setDescriptorFlags,
    flags: HostInt(value: addFlag(
      value: descriptorFlags,
      flag: closeOnExecFlag.value,
    )),
  ).value
  let descriptorStatusCode = hostErrno.value
  if (descriptorStatus < 0) {
    return HostConfigurationFailed(code: descriptorStatusCode)
  }
  let statusFlags = getFlags(descriptor: descriptor, command: getStatusFlags).value
  let statusFlagsCode = hostErrno.value
  if (statusFlags < 0) {
    return HostConfigurationFailed(code: statusFlagsCode)
  }
  let nonblockingStatus = setFlags(
    descriptor: descriptor,
    command: setStatusFlags,
    flags: HostInt(value: addFlag(
      value: statusFlags,
      flag: nonblockingFlag.value,
    )),
  ).value
  let nonblockingCode = hostErrno.value
  if (nonblockingStatus < 0) {
    return HostConfigurationFailed(code: nonblockingCode)
  }
  return HostConfigured
}

type AddressUse =
  | ListenAddress
  | PeerAddress

function resolve(host: String, port: Int, addressUse: AddressUse): =ResolveStep {
  let =hints = makeAddressHints()
  setAddressFamily(of: *hints, to: anyFamily)
  setAddressSocketType(of: *hints, to: streamSocket)
  if (addressUse == ListenAddress) {
    setAddressFlags(of: *hints, to: passiveAddress)
  }
  let =output = makeAddressOutput()
  let service = inspect(port)
  let status = if (addressUse == ListenAddress && host == "") {
    produce resolvePassiveAddress(
      node: noNode,
      service: *service,
      hints: *hints,
      output: *output,
    ).value
  } else {
    produce resolveAddress(
      node: *host,
      service: *service,
      hints: *hints,
      output: *output,
    ).value
  }
  releaseAddressHints(of: hints)
  let addresses = resolvedAddresses(of: *output)
  if (status != 0 || addresses == noAddress) {
    releaseAddressOutput(of: output)
    return AddressResolutionFailed(code: invalidArgument.value)
  }
  return AddressesResolved(addresses: ResolvedAddresses(
    output: output,
    addresses: addresses,
  ))
}

function releaseResolved(addresses: =ResolvedAddresses): void {
  let ResolvedAddresses(=output, view) = addresses
  freeAddresses(addresses: view)
  releaseAddressOutput(of: output)
  return void
}

function openListener(
  host: String,
  port: Int,
  backlog: Int,
  sharing: ListenerSharing,
): =ListenerOpenStep {
  return match resolve(host: host, port: port, addressUse: ListenAddress) {
    AddressResolutionFailed(code) => ListenerOpenFailed(code: code),
    AddressesResolved(=addresses) => {
      let ResolvedAddresses(=output, view) = addresses
      produce openListenerCandidate(
        addresses: ResolvedAddresses(output: output, addresses: view),
        candidate: view,
        backlog: backlog,
        sharing: sharing,
        lastError: addressUnavailable.value,
      )
    },
  }
}

/// Close a socket the reactor never registered. The failure that made it
/// unusable is already being reported, or the next address is being tried.
function closeUnregistered(descriptor: RawDescriptor): void {
  return match hostClose(descriptor: descriptor).value {
    0 => void,
    _ => void,
  }
}

function openListenerCandidate(
  addresses: =ResolvedAddresses,
  candidate: AddressInfoView,
  backlog: Int,
  sharing: ListenerSharing,
  lastError: Int,
): =ListenerOpenStep {
  if (candidate == noAddress) {
    releaseResolved(addresses: addresses)
    return ListenerOpenFailed(code: lastError)
  }
  let family = addressFamily(of: candidate).value
  let descriptor = hostSocket(
    family: HostInt(value: family),
    socketType: addressSocketType(of: candidate),
    protocol: addressProtocol(of: candidate),
  )
  if (descriptor == invalidDescriptor) {
    let code = hostErrno.value
    return openListenerCandidate(
      addresses: addresses,
      candidate: nextAddress(of: candidate),
      backlog: backlog,
      sharing: sharing,
      lastError: code,
    )
  }
  let configured = configureListener(descriptor: descriptor, family: family, sharing: sharing)
  if (match configured { HostConfigured => false, HostConfigurationFailed(_) => true }) {
    let code = match configured {
      HostConfigured => invalidArgument.value,
      HostConfigurationFailed(found) => found,
    }
    closeUnregistered(descriptor: descriptor)
    return openListenerCandidate(
      addresses: addresses,
      candidate: nextAddress(of: candidate),
      backlog: backlog,
      sharing: sharing,
      lastError: code,
    )
  }
  let bound = hostBind(
    descriptor: descriptor,
    address: addressPointer(of: candidate),
    length: addressLength(of: candidate),
  ).value
  let bindCode = hostErrno.value
  let listening = if (bound == 0) {
    produce hostListen(descriptor: descriptor, backlog: HostInt(value: backlog)).value
  } else {
    produce -1
  }
  let listenCode = hostErrno.value
  if (bound == 0 && listening == 0) {
    releaseResolved(addresses: addresses)
    return ListenerOpened(descriptor: descriptor, family: family)
  }
  closeUnregistered(descriptor: descriptor)
  return openListenerCandidate(
    addresses: addresses,
    candidate: nextAddress(of: candidate),
    backlog: backlog,
    sharing: sharing,
    lastError: if (bound != 0) { produce bindCode } else { produce listenCode },
  )
}

function openConnection(host: String, port: Int): =ConnectionOpenStep {
  return match resolve(host: host, port: port, addressUse: PeerAddress) {
    AddressResolutionFailed(code) => ConnectionOpenFailed(code: code),
    AddressesResolved(=addresses) => {
      let ResolvedAddresses(=output, view) = addresses
      produce openConnectionCandidate(
        addresses: ResolvedAddresses(output: output, addresses: view),
        candidate: view,
        lastError: connectionRefused.value,
      )
    },
  }
}

function openConnectionCandidate(
  addresses: =ResolvedAddresses,
  candidate: AddressInfoView,
  lastError: Int,
): =ConnectionOpenStep {
  if (candidate == noAddress) {
    releaseResolved(addresses: addresses)
    return ConnectionOpenFailed(code: lastError)
  }
  let family = addressFamily(of: candidate).value
  let descriptor = hostSocket(
    family: HostInt(value: family),
    socketType: addressSocketType(of: candidate),
    protocol: addressProtocol(of: candidate),
  )
  if (descriptor == invalidDescriptor) {
    let code = hostErrno.value
    return openConnectionCandidate(
      addresses: addresses,
      candidate: nextAddress(of: candidate),
      lastError: code,
    )
  }
  let configured = configure(descriptor: descriptor)
  if (match configured { HostConfigured => false, HostConfigurationFailed(_) => true }) {
    let code = match configured {
      HostConfigured => invalidArgument.value,
      HostConfigurationFailed(found) => found,
    }
    closeUnregistered(descriptor: descriptor)
    return openConnectionCandidate(
      addresses: addresses,
      candidate: nextAddress(of: candidate),
      lastError: code,
    )
  }
  let status = hostConnect(
    descriptor: descriptor,
    address: addressPointer(of: candidate),
    length: addressLength(of: candidate),
  ).value
  let code = hostErrno.value
  if (status == 0 || code == inProgress.value) {
    releaseResolved(addresses: addresses)
    return ConnectionOpened(
      descriptor: descriptor,
      family: family,
      connected: status == 0 ? ConnectedAtOnce : ConnectPending,
    )
  }
  closeUnregistered(descriptor: descriptor)
  return openConnectionCandidate(
    addresses: addresses,
    candidate: nextAddress(of: candidate),
    lastError: code,
  )
}

function setIntegerSocketOption(
  descriptor: RawDescriptor,
  level: HostInt,
  option: HostInt,
  value: Int,
): HostConfiguration {
  let =storage = makeSocketOption()
  setSocketOption(of: *storage, to: HostInt(value: value))
  let status = setSocketOptionRaw(
    descriptor: descriptor,
    level: level,
    option: option,
    value: *storage,
    length: socketOptionBytes,
  ).value
  let code = hostErrno.value
  releaseSocketOption(of: storage)
  return if (status == 0) {
    produce HostConfigured
  } else {
    produce HostConfigurationFailed(code: code)
  }
}

function configureListener(
  descriptor: RawDescriptor,
  family: Int,
  sharing: ListenerSharing,
): HostConfiguration {
  return match configure(descriptor: descriptor) {
    HostConfigurationFailed(code) => HostConfigurationFailed(code: code),
    HostConfigured => match setIntegerSocketOption(
      descriptor: descriptor,
      level: socketLevel,
      option: reuseAddressOption,
      value: 1,
    ) {
      HostConfigurationFailed(code) => HostConfigurationFailed(code: code),
      HostConfigured => match sharing {
        Exclusive => configureListenerFamily(descriptor: descriptor, family: family),
        SharedPort => match setIntegerSocketOption(
          descriptor: descriptor,
          level: socketLevel,
          option: reusePortOption,
          value: 1,
        ) {
          HostConfigurationFailed(code) => HostConfigurationFailed(code: code),
          HostConfigured => configureListenerFamily(descriptor: descriptor, family: family),
        },
      },
    },
  }
}

function configureListenerFamily(descriptor: RawDescriptor, family: Int): HostConfiguration {
  return if (family == ipv6Family.value) {
    produce setIntegerSocketOption(
      descriptor: descriptor,
      level: ipv6Protocol,
      option: ipv6OnlyOption,
      value: 0,
    )
  } else {
    produce HostConfigured
  }
}

function flagPresence(value: Int, flag: Int): FlagPresence {
  if (flag <= 0) {
    return FlagAbsent
  }
  let quotient = match value / flag {
    Ok(found) => found,
    Err(_) => 0,
  }
  let bit = match quotient % 2 {
    Ok(found) => found,
    Err(_) => 0,
  }
  return if (bit == 1) { produce FlagPresent } else { produce FlagAbsent }
}

function addFlag(value: Int, flag: Int): Int {
  return match flagPresence(value: value, flag: flag) {
    FlagPresent => value,
    FlagAbsent => exactAdd(left: value, right: flag),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("reactor index addition overflow"),
  }
}

function exactSubtract(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("reactor index subtraction overflow"),
  }
}

function exactMultiply(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("reactor index multiplication overflow"),
  }
}
