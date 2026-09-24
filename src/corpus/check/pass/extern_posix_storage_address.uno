extern "<host_task.h>" for posix {
  type "void *" as TaskAddress
  storage "struct host_task" as =HostTask {
    zeroed as makeHostTask(): =HostTask
    address as hostTaskAddress(of: *HostTask): TaskAddress
    end as endHostTask(of: =HostTask): void
  }
}
