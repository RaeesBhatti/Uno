function cancelledFlag(context: TaskView): CInt {
  return taskCancelled(of: context)
}

function pollCancelled(context: TaskView): CInt {
  let flag = cancelledFlag(context)
  let next = flag.value == 0 ? pollCallback : pollCallback

  return callPoll(fn: next, context)
}

extern "<thread_callback_host.h>" for posix {
  type int as CInt(value: Int)
  mutable view "struct task *" as TaskView {
    get "cancelled" as taskCancelled(of: TaskView): CInt
  }
  function type "int (*)(struct task *)" as PollCallback {
    call as callPoll(fn: PollCallback, context: TaskView): CInt
  }
  thread callback PollCallback as pollCallback implements pollCancelled
}
