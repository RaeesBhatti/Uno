// Reality proof that reactor adoption keeps the exact descriptor and
// establishes descriptor flags before publishing registration authority.

import { type RawDescriptor } from "posix:ffi/descriptor"
import {
  type HostInt,
} from "posix:ffi/memory"
import "posix:internal/reactor_kernel" as kernel
import {
  type =Kernel,
  type KernelReadChannel,
  type KernelWriteChannel,
  KernelReadAdopted,
  KernelReadAdoptFailed,
  KernelWriteAdopted,
  KernelWriteAdoptFailed,
  KernelRegistrationClosed,
  KernelRegistrationCloseFailed,
  Closed,
} from "posix:internal/reactor_kernel"

extern "<unistd.h>" for posix {
  storage "int[2]" as =PipeDescriptors {
    zeroed as makePipeDescriptors(): =PipeDescriptors
    get 0 as readDescriptor(of: *PipeDescriptors): RawDescriptor
    get 1 as writeDescriptor(of: *PipeDescriptors): RawDescriptor
    end as releasePipeDescriptors(of: =PipeDescriptors): void
  }

  function "pipe" as hostPipe(descriptors: *PipeDescriptors): HostInt
  function "close" as hostClose(descriptor: RawDescriptor): HostInt
}

extern "<fcntl.h>" for posix {
  constant "F_GETFD" as getDescriptorFlags: HostInt
  constant "FD_CLOEXEC" as closeOnExecFlag: HostInt
  constant "F_GETFL" as getStatusFlags: HostInt
  constant "O_NONBLOCK" as nonblockingFlag: HostInt

  variadic function "fcntl" as hostGetFlags(
    descriptor: RawDescriptor,
    command: HostInt,
  ): HostInt
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "EBADF" as badDescriptor: HostInt
}

type FlagState = | FlagSet | FlagUnset
type DescriptorState = | DescriptorClosed | DescriptorOpen

/// Best-effort release after a check failed; its exit code is the result.
function releaseKernel(reactor: =Kernel): void {
  return match kernel.close(reactor: reactor) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function releaseRaw(descriptor: RawDescriptor): void {
  return match hostClose(descriptor: descriptor).value {
    0 => void,
    _ => void,
  }
}

function flagState(value: Int, flag: Int): FlagState {
  if (flag <= 0) {
    return FlagUnset
  }
  let quotient = match value / flag {
    Ok(found) => found,
    Err(_) => 0,
  }
  let bit = match quotient % 2 {
    Ok(found) => found,
    Err(_) => 0,
  }
  return if (bit == 1) { produce FlagSet } else { produce FlagUnset }
}

function descriptorState(descriptor: RawDescriptor): DescriptorState {
  let result = hostGetFlags(
    descriptor: descriptor,
    command: getDescriptorFlags,
  ).value
  let code = hostErrno.value
  return if (result == -1 && code == badDescriptor.value) {
    produce DescriptorClosed
  } else {
    produce DescriptorOpen
  }
}

function afterCreate(
  reactor: =Kernel,
  readRaw: RawDescriptor,
  writeRaw: RawDescriptor,
): Int {
  return match kernel.adoptRead(reactor: reactor, descriptor: readRaw) {
    KernelReadAdopted(=next, channel) => afterReadAdopted(
      reactor: next,
      readChannel: channel,
      readRaw: readRaw,
      writeRaw: writeRaw,
    ),
    KernelReadAdoptFailed(=next, descriptor, _) => {
      let closeStatus = hostClose(descriptor: descriptor).value
      releaseRaw(descriptor: writeRaw)
      releaseKernel(reactor: next)
      produce if (closeStatus == 0) { produce 3 } else { produce 12 }
    },
  }
}

function afterReadAdopted(
  reactor: =Kernel,
  readChannel: KernelReadChannel,
  readRaw: RawDescriptor,
  writeRaw: RawDescriptor,
): Int {
  let readDescriptorFlags = hostGetFlags(
    descriptor: readRaw,
    command: getDescriptorFlags,
  ).value
  let readStatusFlags = hostGetFlags(
    descriptor: readRaw,
    command: getStatusFlags,
  ).value
  let descriptorFlag = flagState(
    value: readDescriptorFlags,
    flag: closeOnExecFlag.value,
  )
  let statusFlag = flagState(
    value: readStatusFlags,
    flag: nonblockingFlag.value,
  )
  if (match descriptorFlag { FlagSet => false, FlagUnset => true }
    || match statusFlag { FlagSet => false, FlagUnset => true }) {
    releaseRaw(descriptor: writeRaw)
    releaseKernel(reactor: reactor)
    return 4
  }
  return match kernel.adoptWrite(reactor: reactor, descriptor: writeRaw) {
    KernelWriteAdopted(=next, channel) => afterWriteAdopted(
      reactor: next,
      readChannel: readChannel,
      writeChannel: channel,
      readRaw: readRaw,
      writeRaw: writeRaw,
    ),
    KernelWriteAdoptFailed(=next, descriptor, _) => {
      let closeStatus = hostClose(descriptor: descriptor).value
      releaseKernel(reactor: next)
      produce if (closeStatus == 0) { produce 5 } else { produce 13 }
    },
  }
}

function afterWriteAdopted(
  reactor: =Kernel,
  readChannel: KernelReadChannel,
  writeChannel: KernelWriteChannel,
  readRaw: RawDescriptor,
  writeRaw: RawDescriptor,
): Int {
  let writeDescriptorFlags = hostGetFlags(
    descriptor: writeRaw,
    command: getDescriptorFlags,
  ).value
  let writeStatusFlags = hostGetFlags(
    descriptor: writeRaw,
    command: getStatusFlags,
  ).value
  let descriptorFlag = flagState(
    value: writeDescriptorFlags,
    flag: closeOnExecFlag.value,
  )
  let statusFlag = flagState(
    value: writeStatusFlags,
    flag: nonblockingFlag.value,
  )
  if (match descriptorFlag { FlagSet => false, FlagUnset => true }
    || match statusFlag { FlagSet => false, FlagUnset => true }) {
    releaseKernel(reactor: reactor)
    return 6
  }
  return match kernel.closeRead(reactor: reactor, channel: readChannel) {
    KernelRegistrationClosed(=next) => afterReadClosed(
      reactor: next,
      writeChannel: writeChannel,
      readRaw: readRaw,
      writeRaw: writeRaw,
    ),
    KernelRegistrationCloseFailed(=next, _) => {
      releaseKernel(reactor: next)
      produce 7
    },
  }
}

function afterReadClosed(
  reactor: =Kernel,
  writeChannel: KernelWriteChannel,
  readRaw: RawDescriptor,
  writeRaw: RawDescriptor,
): Int {
  if (match descriptorState(descriptor: readRaw) {
    DescriptorOpen => true,
    DescriptorClosed => false,
  }) {
    releaseKernel(reactor: reactor)
    return 8
  }
  return match kernel.closeWrite(reactor: reactor, channel: writeChannel) {
    KernelRegistrationClosed(=next) => afterWriteClosed(
      reactor: next,
      writeRaw: writeRaw,
    ),
    KernelRegistrationCloseFailed(=next, _) => {
      releaseKernel(reactor: next)
      produce 9
    },
  }
}

function afterWriteClosed(reactor: =Kernel, writeRaw: RawDescriptor): Int {
  if (match descriptorState(descriptor: writeRaw) {
    DescriptorOpen => true,
    DescriptorClosed => false,
  }) {
    releaseKernel(reactor: reactor)
    return 10
  }
  return match kernel.close(reactor: reactor) {
    Ok(Closed) => 0,
    Err(_) => 11,
  }
}

function main(): Int {
  let =descriptors = makePipeDescriptors()
  let pipeStatus = hostPipe(descriptors: *descriptors).value
  if (pipeStatus != 0) {
    releasePipeDescriptors(of: descriptors)
    return 1
  }
  let readRaw = readDescriptor(of: *descriptors)
  let writeRaw = writeDescriptor(of: *descriptors)
  releasePipeDescriptors(of: descriptors)
  return match kernel.create(capacity: 2) {
    Ok(=created) => afterCreate(
      reactor: created,
      readRaw: readRaw,
      writeRaw: writeRaw,
    ),
    Err(_) => {
      releaseRaw(descriptor: readRaw)
      releaseRaw(descriptor: writeRaw)
      produce 2
    },
  }
}
