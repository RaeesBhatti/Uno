extern "<time.h>" for posix {
  type "time_t" as Time(value: Int)
  storage "struct timespec" as =Timespec {
    zeroed as makeTimespec(): =Timespec
    set "tv_sec" as setSeconds(of: *Timespec, to: Time): void
    end as releaseTimespec(of: =Timespec): void
  }
}

function consume(ts: =Timespec): Time {
  releaseTimespec(of: ts)
  return Time(value: 5)
}

function main(): Int {
  let =ts = makeTimespec()
  setSeconds(of: *ts, to: consume(ts))

  return 0
}
