extern "<time.h>" for posix {
  type "time_t" as Time(value: Int)
  storage "struct timespec" as =Timespec {
    zeroed as makeTimespec(): =Timespec
    set "tv_sec" as setSeconds(of: *Timespec, to: Time): void
    end as releaseTimespec(of: =Timespec): void
  }
}

function main(): Int {
  let =ts = makeTimespec()
  setSeconds(of: *ts atBytes 8, to: Time(value: 5))
  releaseTimespec(of: ts)

  return 0
}
