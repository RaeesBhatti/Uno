extern "./extern_storage_host.h" for posix {
  type "char *" as =OwnedCString
  storage "char *" array as =Slots {
    zeroed as make(capacity: Int): =Slots
    set index as put(of: *Slots, index: Int, value: =OwnedCString): void
    take index as take(of: *Slots, index: Int): =OwnedCString
    end as finish(of: =Slots): void
  }
  function free as release(value: =OwnedCString): void
}

function main(): Int {
  let =slots = make(capacity: 1)
  let =missing = take(of: *slots, index: 0)
  release(value: missing)
  finish(of: slots)

  return 0
}
