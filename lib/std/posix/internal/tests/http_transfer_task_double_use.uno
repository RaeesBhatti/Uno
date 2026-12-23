// E0420: a native transfer task is a single finish-or-cancel authority.
import "posix:internal/http_transfer_worker" as kernel
import {
  type =TransferTask,
  KernelFinished,
  KernelFinishFailed,
  KernelCancelled,
  KernelCancelFailed,
} from "posix:internal/http_transfer_worker"

function consumeTwice(task: =TransferTask): Int {
  let finished = kernel.finish(task: task)
  let cancelled = kernel.cancel(task: task)
  return match finished {
    KernelFinished => match cancelled {
      KernelCancelled => 0,
      KernelCancelFailed(_) => 1,
    },
    KernelFinishFailed(_) => 2,
  }
}

export function main(): Int {
  return 0
}
