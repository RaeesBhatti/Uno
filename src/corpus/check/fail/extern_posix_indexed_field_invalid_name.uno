extern "<poll.h>" for posix {
  type short as HostShort(value: Int)
  storage "struct pollfd" array as =Polls {
    zeroed as makePolls(capacity: Int): =Polls
    get "not-a-c-member" at index as badMember(of: *Polls, index: Int): HostShort
    end as releasePolls(of: =Polls): void
  }
}
