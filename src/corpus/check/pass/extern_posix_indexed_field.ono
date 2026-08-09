extern "<poll.h>" for posix {
  type int as CInt(value: Int)
  type short as CShort(value: Int)
  storage "struct pollfd" array as =PollArray {
    zeroed as makePollArray(capacity: Int): =PollArray
    set "fd" at index as setDescriptor(of: *PollArray, index: Int, value: CInt): void
    get "revents" at index as readyEvents(of: *PollArray, index: Int): CShort
    end as releasePollArray(of: =PollArray): void
  }
}

extern "<netdb.h>" for posix {
  type int as HostInt(value: Int)
  view "struct addrinfo *" as AddressInfoView {
    get "ai_family" as addressFamily(of: AddressInfoView): HostInt
    get "ai_next" as nextAddress(of: AddressInfoView): AddressInfoView
  }
}

function main(): Int {
  let =polls = makePollArray(capacity: 1)
  setDescriptor(of: *polls, index: 0, value: CInt(value: 0))
  let result = readyEvents(of: *polls, index: 0).value
  releasePollArray(of: polls)

  return result
}
