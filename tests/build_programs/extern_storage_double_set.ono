extern "./extern_storage_host.h" for posix {
  type "char *" as =OwnedCString
  storage "char *" array as =Slots {
    zeroed as make(capacity: Int): =Slots
    set index as put(of: *Slots, index: Int, value: =OwnedCString): void
    take index as take(of: *Slots, index: Int): =OwnedCString
    end as finish(of: =Slots): void
  }
  function strdup as duplicate(input: *String): =OwnedCString
  function free as release(value: =OwnedCString): void
}

function main(): Int {
  let =slots = make(capacity: 1)
  let firstText = "first"
  let =first = duplicate(input: *firstText)
  put(of: *slots, index: 0, value: first)
  let secondText = "second"
  let =second = duplicate(input: *secondText)
  put(of: *slots, index: 0, value: second)
  let =stored = take(of: *slots, index: 0)
  release(value: stored)
  finish(of: slots)

  return 0
}
