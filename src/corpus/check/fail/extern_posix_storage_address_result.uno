extern "<host_task.h>" for posix {
  storage "struct host_task" as =HostTask {
    zeroed as makeHostTask(): =HostTask
    address as hostTaskAddress(of: *HostTask): Int
    end as endHostTask(of: =HostTask): void
  }
}
