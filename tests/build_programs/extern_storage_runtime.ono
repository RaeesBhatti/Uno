extern "./extern_storage_host.h" for posix {
  type "char *" as =OwnedCString
  storage "char *" array as =CStringSlots {
    zeroed as makeCStringSlots(capacity: Int): =CStringSlots
    set index as putCString(of: *CStringSlots, index: Int, value: =OwnedCString): void
    take index as takeCString(of: *CStringSlots, index: Int): =OwnedCString
    end as endCStringSlots(of: =CStringSlots): void
  }
  function strdup as duplicate(input: *String): =OwnedCString
  function free as releaseCString(value: =OwnedCString): void
}

extern "<stdint.h>" for posix {
  type "uint32_t" as Word(value: Int)
  storage "uint32_t" array as =WordSchedule {
    zeroed as makeSchedule(capacity: Int): =WordSchedule
    get index as getWord(of: *WordSchedule, index: Int): Word
    set index as setWord(of: *WordSchedule, index: Int, value: Word): void
    end as endSchedule(of: =WordSchedule): void
  }
}

function main(): Int {
  let =strings = makeCStringSlots(capacity: 1)
  let text = "owned"
  let =copy = duplicate(input: *text)
  putCString(of: *strings, index: 0, value: copy)
  let =taken = takeCString(of: *strings, index: 0)
  releaseCString(value: taken)
  endCStringSlots(of: strings)
  let =schedule = makeSchedule(capacity: 4)
  setWord(of: *schedule, index: 2, value: Word(value: 42))
  let answer = getWord(of: *schedule, index: 2).value
  endSchedule(of: schedule)

  return answer
}
