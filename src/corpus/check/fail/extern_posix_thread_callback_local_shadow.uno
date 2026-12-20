import "uno:string" as string

function leaky(context: TaskView): CInt {
  let text = "allocates " + inspect(taskCancelled(of: context).value)
  return CInt(value: string.utf8ByteLength(of: text))
}

function helper(context: TaskView): CInt {
  return taskCancelled(of: context)
}

function pollCancelled(context: TaskView): CInt {
  let helper = leaky
  return helper(context)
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
