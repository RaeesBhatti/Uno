import "uno:string" as string

function leaky(value: CInt): CInt {
  let text = "allocates " + inspect(value.value)
  return CInt(value: string.utf8ByteLength(of: text))
}

function pollCancelled(context: TaskView): CInt {
  return callUnary(fn: unsafeCallback, value: taskCancelled(of: context))
}

extern "<thread_callback_host.h>" for posix {
  type int as CInt(value: Int)
  mutable view "struct task *" as TaskView {
    get "cancelled" as taskCancelled(of: TaskView): CInt
  }
  function type "int (*)(int)" as UnaryCallback {
    call as callUnary(fn: UnaryCallback, value: CInt): CInt
  }
  function type "int (*)(struct task *)" as PollCallback {
    call as callPoll(fn: PollCallback, context: TaskView): CInt
  }
  callback UnaryCallback as unsafeCallback implements leaky
  thread callback PollCallback as pollCallback implements pollCancelled
}
