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
  releaseTimespec(of: ts)
  setSeconds(of: *ts, to: Time(value: 5))

  return 0
}
