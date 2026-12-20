extern "<time.h>" for posix {
  storage "struct timespec" as =Timespec {
    zeroed as makeTimespec(): =Timespec
    end as releaseTimespec(of: =Timespec): void
  }
}

extern "<host.h>" for posix {
  type int as CInt(value: Int)
  function "host_use" as useTimespec(value: *Timespec): CInt
}

function main(): Int {
  let =ts = makeTimespec()
  let used = useTimespec(value: *ts atBytes 8)
  releaseTimespec(of: ts)

  return used.value
}
