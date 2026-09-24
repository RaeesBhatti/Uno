extern "<string.h>" for posix {
  type "char *" as =OwnedCString
  storage "char *" array as =Slots {
    zeroed as make(capacity: Int): =Slots
    set index as put(of: *Slots, index: Int, value: =OwnedCString): void
    take index as take(of: *Slots, index: Int): =OwnedCString
    end as finish(of: =Slots): void
  }
  function strdup as duplicate(input: *String): =OwnedCString
}

function main(): Int {
  let =slots = make(capacity: 1)
  let text = "occupied"
  let =value = duplicate(input: *text)
  put(of: *slots, index: 0, value)
  finish(of: slots)

  return 0
}
