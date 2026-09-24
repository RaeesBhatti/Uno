extern "./extern_storage_address_host.h" for posix {
  type "void *" as TaskAddress
  type "int" as CInt(value: Int)

  storage "struct uno_test_task" as =Task {
    zeroed as makeTask(): =Task
    set "value" as setTaskValue(of: *Task, to: CInt): void
    address as taskAddress(of: *Task): TaskAddress
    end as endTask(of: =Task): void
  }

  function "uno_test_task_read" as readTask(
    address: TaskAddress,
  ): CInt
}

export function main(): Int {
  let =task = makeTask()
  setTaskValue(of: *task, to: CInt(value: 42))
  let answer = readTask(address: taskAddress(of: *task)).value
  endTask(of: task)
  return answer
}
