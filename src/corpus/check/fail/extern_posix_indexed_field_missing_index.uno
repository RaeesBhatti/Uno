extern "<poll.h>" for posix {
  type short as CShort(value: Int)
  storage "struct pollfd" array as =PollArray {
    zeroed as makePollArray(capacity: Int): =PollArray
    get "revents" at index as readyEvents(of: *PollArray): CShort
    end as releasePollArray(of: =PollArray): void
  }
}
