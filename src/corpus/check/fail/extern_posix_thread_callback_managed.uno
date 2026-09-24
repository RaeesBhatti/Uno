function invalid(context: TaskView): CInt {
  let message = "foreign thread allocation"
  if (context == context && message != "") {
    return CInt(value: 1)
  }

  return CInt(value: 0)
}

extern "<thread_callback_host.h>" for posix {
  type int as CInt(value: Int)
  type "struct task *" as TaskView
  function type "int (*)(struct task *)" as PollCallback {
    call as callPoll(fn: PollCallback, context: TaskView): CInt
  }
  thread callback PollCallback as pollCallback implements invalid
}
