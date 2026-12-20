extern "<time.h>" for posix {
  type "time_t" as Time(value: Int)
  storage "struct timespec" as =Timespec {
    zeroed as makeTimespec(): =Timespec
    end as releaseTimespec(of: =Timespec): void
  }
  function "host_foo" as foo(a: Time, b: *Timespec): void
}

function consume(ts: =Timespec): Time {
  releaseTimespec(of: ts)
  return Time(value: 5)
}

function main(): Int {
  let =ts = makeTimespec()
  foo(a: consume(ts), b: *ts)

  return 0
}
