function pollCancelled(context: TaskView): CInt {
  let cancelled = taskCancelled(of: context)
  return cancelled.value == 0 ? CInt(value: 0) : CInt(value: 1)
}

extern "<thread_callback_host.h>" for posix {
  type int as CInt(value: Int)
  type "size_t" as HostSize(value: Int)
  mutable view "struct task *" as TaskView {
    get "cancelled" as taskCancelled(of: TaskView): CInt
    set "cancelled" as setTaskCancelled(of: TaskView, to: CInt): void
    offset as nextTask(of: TaskView, by: HostSize): TaskView
  }
  function type "int (*)(struct task *)" as PollCallback {
    call as callPoll(fn: PollCallback, context: TaskView): CInt
  }
  thread callback PollCallback as pollCallback implements pollCancelled
}
