extern "<time.h>" for posix {
  type "time_t" as Time(value: Int)
  storage "struct timespec" as =Timespec {
    zeroed as makeTimespec(): =Timespec
    get "tv_sec" as seconds(of: =Timespec): Time
    end as releaseTimespec(of: =Timespec): void
  }
}
