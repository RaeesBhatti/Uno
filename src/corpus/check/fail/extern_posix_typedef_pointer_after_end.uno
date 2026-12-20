extern "<host.h>" for posix {
  type "caddr_t" as CAddr
  type int as CInt(value: Int)
  storage "struct host_task" as =HostTask {
    zeroed as makeHostTask(): =HostTask
    end as endHostTask(of: =HostTask): void
  }
  function "host_address" as taskAddress(task: *HostTask): CAddr
  function "host_use" as useAddress(address: CAddr): CInt
}

function main(): Int {
  let =task = makeHostTask()
  let address = taskAddress(task: *task)
  endHostTask(of: task)

  return useAddress(address).value
}
