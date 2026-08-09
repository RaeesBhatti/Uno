extern "<host_task.h>" for posix {
  type int as CInt(value: Int)
  storage "struct host_task" as =HostTask {
    zeroed as makeHostTask(): =HostTask
    address as hostTaskAddress(of: *HostTask): CInt
    end as endHostTask(of: =HostTask): void
  }
}
