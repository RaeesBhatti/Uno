function pollCancelled(context: TaskView): CInt {
  return taskCancelled(of: context) == notCancelled ? notCancelled : taskCancelled(of: context)
}

extern "<thread_callback_host.h>" for posix {
  type int as CInt(value: Int)
  mutable view "struct task *" as TaskView {
    get "cancelled" as taskCancelled(of: TaskView): CInt
  }
}

extern "<thread_callback_constants.h>" for posix {
  function type "int (*)(struct task *)" as PollCallback {
    call as callPoll(fn: PollCallback, context: TaskView): CInt
  }
  constant "TASK_NOT_CANCELLED" as notCancelled: CInt
  thread callback PollCallback as pollCallback implements pollCancelled
}
