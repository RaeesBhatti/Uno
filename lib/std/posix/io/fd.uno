// posix:io/fd — owned POSIX byte streams for files, pipes, and processes.
// Handles are linear and opaque: transfer, close, or return each exactly once.

import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:int" as int
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import { type RawDescriptor } from "posix:ffi/descriptor"
import {
  type =IoBuffer,
  BufferCapacity,
  BufferTransfer,
  VectorWrite,
} from "posix:io/buffer"
import "posix:io/buffer" as ioBuffer
import {
  type HostInt,
  type HostSignedSize,
  type HostSize,
} from "posix:ffi/memory"
import {
  type =Kernel,
  type KernelReadChannel,
  type KernelWriteChannel,
  KernelReadAdopted,
  KernelReadAdoptFailed,
  KernelWriteAdopted,
  KernelWriteAdoptFailed,
} from "posix:internal/reactor_kernel"
import "posix:internal/reactor_kernel" as reactorKernel
import "posix:internal/spawn_kernel" as spawnKernel
import {
  type ChildDescriptor,
  type =SpawnFileActions,
  ActionsChanged,
  ActionsChangeFailed,
} from "posix:internal/spawn_kernel"
import "posix:system" as system
import {
  type SystemError,
  SystemError,
  InvalidInput,
  ResourceLimit,
  Other,
  Unsupported,
} from "posix:system"

type HostErrno = HostErrno(code: Int)

extern "<stdint.h>" for posix {}

// Linux sendfile(2) is resolved at run time as the glibc-only `sendfile64`
// symbol: macOS exports an incompatible `sendfile`, and <sys/sendfile.h> does
// not exist there, so neither a header nor a link-time reference is used.
extern "<dlfcn.h>" for posix {
  type "void *" as DynamicLibrary
  type "void *" as DynamicSymbol
  type "const char *" as LibraryPath
  type "int64_t *" as OffsetPointer
  type "int64_t" as HostOffset(value: Int)

  constant "NULL" as noLibrary: DynamicLibrary
  constant "NULL" as noSymbol: DynamicSymbol
  constant "NULL" as programImage: LibraryPath
  constant "NULL" as noOffset: OffsetPointer
  constant "RTLD_NOW" as loadNow: HostInt

  storage "int64_t" as =OffsetCell {
    zeroed as makeOffsetCell(): =OffsetCell
    get value as offsetValue(of: *OffsetCell): HostOffset
    set value as setOffsetValue(of: *OffsetCell, to: HostOffset): void
    address as offsetAddress(of: *OffsetCell): OffsetPointer
    end as releaseOffsetCell(of: =OffsetCell): void
  }

  function type "ssize_t (*)(int, int, int64_t *, size_t)" as =SendFileFunction {
    symbol as sendFileFunction(of: DynamicSymbol): =SendFileFunction
    call as callSendFile(
      fn: *=SendFileFunction,
      output: RawDescriptor,
      input: RawDescriptor,
      offset: OffsetPointer,
      count: HostSize,
    ): HostSignedSize
    end as endSendFile(fn: =SendFileFunction): void
  }

  function "dlopen" as openLibrary(path: LibraryPath, mode: HostInt): DynamicLibrary
  function "dlsym" as findSymbol(library: DynamicLibrary, name: *String): DynamicSymbol
  function "dlclose" as closeLibrary(library: DynamicLibrary): HostInt
}

/// Largest count Linux transfers in one sendfile(2) call.
let maximumSendBytes: Int = 2147479552

extern "<stdlib.h>" for posix {
  function "malloc" as hostAllocate(
    capacity: HostSize,
  ): =Storage
  function "free" as hostRelease(
    storage: =Storage,
  ): void
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    length: HostSize,
  ): void
}

extern "<unistd.h>" for posix {
  constant "-1" as invalidDescriptor: RawDescriptor

  storage "int[2]" as =PipeDescriptorStorage {
    zeroed as makePipeDescriptors(): =PipeDescriptorStorage
    get 0 as pipeReadDescriptor(of: *PipeDescriptorStorage): RawDescriptor
    get 1 as pipeWriteDescriptor(of: *PipeDescriptorStorage): RawDescriptor
    end as releasePipeDescriptors(of: =PipeDescriptorStorage): void
  }

  function "pipe" as hostPipe(
    descriptors: *PipeDescriptorStorage,
  ): HostInt
  function "dup" as hostDuplicate(
    descriptor: RawDescriptor,
  ): RawDescriptor
  function "read" as hostRead(
    descriptor: RawDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "write" as hostWrite(
    descriptor: RawDescriptor,
    contents: *Bytes,
    length: HostSize,
  ): HostSignedSize
}

extern "<fcntl.h>" for posix {
  constant "F_GETFD" as getDescriptorFlags: HostInt
  constant "F_SETFD" as setDescriptorFlags: HostInt
  constant "FD_CLOEXEC" as closeOnExecFlag: HostInt
  constant "F_GETFL" as getStatusFlags: HostInt
  constant "F_SETFL" as setStatusFlags: HostInt
  constant "O_NONBLOCK" as nonblockingFlag: HostInt

  variadic function "fcntl" as hostGetFlags(
    descriptor: RawDescriptor,
    command: HostInt,
  ): HostInt
  variadic function "fcntl" as hostSetFlags(
    descriptor: RawDescriptor,
    command: HostInt,
    flags: HostInt,
  ): HostInt
}

extern "<poll.h>" for posix {
  type "short" as HostShort(value: Int)
  type "nfds_t" as HostDescriptorCount(value: Int)

  storage "struct pollfd" as =PollDescriptorStorage {
    zeroed as makePollDescriptor(): =PollDescriptorStorage
    set "fd" as setPollDescriptor(
      of: *PollDescriptorStorage,
      to: RawDescriptor,
    ): void
    set "events" as setPollEvents(
      of: *PollDescriptorStorage,
      to: HostShort,
    ): void
    end as releasePollDescriptor(of: =PollDescriptorStorage): void
  }

  constant "POLLIN" as pollReadable: HostInt
  constant "POLLOUT" as pollWritable: HostInt

  function "poll" as hostPoll(
    descriptors: *PollDescriptorStorage,
    count: HostDescriptorCount,
    milliseconds: HostInt,
  ): HostInt
}

extern "<unistd.h>" for posix {
  function "close" as hostCloseStatus(
    descriptor: RawDescriptor,
  ): HostInt
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "EAGAIN" as errnoAgain: HostInt
  constant "EWOULDBLOCK" as errnoWouldBlock: HostInt
  constant "EINTR" as errnoInterrupted: HostInt
}

type =ReadBuffer = ReadBuffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)
type =ReadBufferAllocation =
  | BufferAllocated(buffer: =ReadBuffer)
  | BufferAllocationFailed(code: Int)

export type =Stream =
  | StreamReading(private descriptor: RawDescriptor)
  | StreamWriting(private descriptor: RawDescriptor)

export type =ReadStream = { StreamReading } of Stream
export type =WriteStream = { StreamWriting } of Stream

/// Blocking descriptors intended only for transfer into child standard I/O.
/// They are distinct from reactor-facing streams so a nonblocking descriptor
/// cannot accidentally leak across exec.
export type =ChildReadStream = ChildStreamReading(private descriptor: RawDescriptor)
export type =ChildWriteStream = ChildStreamWriting(private descriptor: RawDescriptor)

/// Parent writes nonblocking while the child reads blocking.
export type =ChildInputPipe = ChildInputPipe(
  parent: =WriteStream,
  child: =ChildReadStream,
)

/// Parent reads nonblocking while the child writes blocking.
export type =ChildOutputPipe = ChildOutputPipe(
  parent: =ReadStream,
  child: =ChildWriteStream,
)

/// Both endpoints are blocking and may be transferred to two children.
export type =ChildPipeline = ChildPipeline(
  read: =ChildReadStream,
  write: =ChildWriteStream,
)

/// Transfer a descriptor obtained by another POSIX capability module into the
/// generic read-stream state. The nominal raw type prevents integer forgery;
/// the linear parameter makes this an exactly-once ownership transition.
export function fromReadDescriptor(descriptor: RawDescriptor): =ReadStream {
  return StreamReading(descriptor: descriptor)
}

/// Transfer a descriptor obtained by another POSIX capability module into the
/// generic write-stream state.
export function fromWriteDescriptor(descriptor: RawDescriptor): =WriteStream {
  return StreamWriting(descriptor: descriptor)
}

/// Adopt a fresh host descriptor and establish the stream invariants before
/// publishing read authority. Failure closes the descriptor synchronously.
export function adoptReadDescriptor(
  descriptor: RawDescriptor,
): Result<=ReadStream, SystemError> {
  return match configureDescriptor(
    descriptor: descriptor,
  ) {
    Ok(_) => Ok(fromReadDescriptor(descriptor: descriptor)),
    Err(HostErrno(code)) => {
      let closeStatus = hostCloseStatus(descriptor: descriptor).value
      let closeCode = hostErrno.value
      produce Err(if (closeStatus == 0) {
        produce hostError(operation: "stream.adoptReadDescriptor", code: code)
      } else {
        produce SystemError(
          kind: Other,
          operation: "stream.adoptReadDescriptor",
          subject: None,
          code: Some(code),
          message: "descriptor configuration failed with errno "
            + int.toString(of: code) + "; close failed with errno "
            + int.toString(of: closeCode),
        )
      })
    },
  }
}

/// Adopt a fresh host descriptor and establish nonblocking/close-on-exec flags.
/// Native startup establishes the process-wide managed SIGPIPE policy.
export function adoptWriteDescriptor(
  descriptor: RawDescriptor,
): Result<=WriteStream, SystemError> {
  return match configureDescriptor(
    descriptor: descriptor,
  ) {
    Ok(_) => Ok(fromWriteDescriptor(descriptor: descriptor)),
    Err(HostErrno(code)) => {
      let closeStatus = hostCloseStatus(descriptor: descriptor).value
      let closeCode = hostErrno.value
      produce Err(if (closeStatus == 0) {
        produce hostError(operation: "stream.adoptWriteDescriptor", code: code)
      } else {
        produce SystemError(
          kind: Other,
          operation: "stream.adoptWriteDescriptor",
          subject: None,
          code: Some(code),
          message: "descriptor configuration failed with errno "
            + int.toString(of: code) + "; close failed with errno "
            + int.toString(of: closeCode),
        )
      })
    },
  }
}

export type =RegisterReadStep =
  | StreamRegisteredRead(reactor: =Kernel, channel: KernelReadChannel)
  | StreamRegisterReadFailed(
      reactor: =Kernel,
      stream: =ReadStream,
      code: Int,
    )

export type =RegisterWriteStep =
  | StreamRegisteredWrite(reactor: =Kernel, channel: KernelWriteChannel)
  | StreamRegisterWriteFailed(
      reactor: =Kernel,
      stream: =WriteStream,
      code: Int,
    )

/// Transfer read authority directly from the private stream wrapper into one
/// reactor. Failure reconstructs the exact original stream capability.
export function registerRead(
  reactor: =Kernel,
  stream: =ReadStream,
): =RegisterReadStep {
  let StreamReading(descriptor) = stream
  return match reactorKernel.adoptRead(reactor: reactor, descriptor: descriptor) {
    KernelReadAdopted(=next, channel) => StreamRegisteredRead(
      reactor: next,
      channel: channel,
    ),
    KernelReadAdoptFailed(=next, remaining, code) => StreamRegisterReadFailed(
      reactor: next,
      stream: StreamReading(descriptor: remaining),
      code: code,
    ),
  }
}

/// Transfer write authority directly from the private stream wrapper into one
/// reactor. Failure reconstructs the exact original stream capability.
export function registerWrite(
  reactor: =Kernel,
  stream: =WriteStream,
): =RegisterWriteStep {
  let StreamWriting(descriptor) = stream
  return match reactorKernel.adoptWrite(reactor: reactor, descriptor: descriptor) {
    KernelWriteAdopted(=next, channel) => StreamRegisteredWrite(
      reactor: next,
      channel: channel,
    ),
    KernelWriteAdoptFailed(=next, remaining, code) => StreamRegisterWriteFailed(
      reactor: next,
      stream: StreamWriting(descriptor: remaining),
      code: code,
    ),
  }
}

export type =Pipe = Pipe(read: =ReadStream, write: =WriteStream)

export type =DuplicateReadStep =
  | DuplicatedRead(original: =ReadStream, duplicate: =ReadStream)
  | DuplicateReadFailed(stream: =ReadStream, error: SystemError)

export type =DuplicateWriteStep =
  | DuplicatedWrite(original: =WriteStream, duplicate: =WriteStream)
  | DuplicateWriteFailed(stream: =WriteStream, error: SystemError)

export type =DuplicateChildWriteStep =
  | DuplicatedChildWrite(
    original: =ChildWriteStream,
    duplicate: =ChildWriteStream,
  )
  | DuplicateChildWriteFailed(
    stream: =ChildWriteStream,
    error: SystemError,
  )

/// Linear contribution of one read endpoint to a child spawn. The stream is
/// reconstructed on both outcomes: the parent still owns and must close it
/// after the host spawn call, regardless of whether that call succeeds.
export type =ReadChildActionStep =
  | ReadChildActionAdded(
    actions: =SpawnFileActions,
    stream: =ChildReadStream,
  )
  | ReadChildActionFailed(
    actions: =SpawnFileActions,
    stream: =ChildReadStream,
    code: Int,
  )

/// Linear contribution of one write endpoint to a child spawn.
export type =WriteChildActionStep =
  | WriteChildActionAdded(
    actions: =SpawnFileActions,
    stream: =ChildWriteStream,
  )
  | WriteChildActionFailed(
    actions: =SpawnFileActions,
    stream: =ChildWriteStream,
    code: Int,
  )

export type =ReadStep =
  | StreamData(stream: =ReadStream, bytes: Bytes)
  | StreamEnd(stream: =ReadStream)
  | StreamReadWouldBlock(stream: =ReadStream)
  | StreamReadFailed(stream: =ReadStream, error: SystemError)

export type =WriteStep =
  | StreamWriteProgress(stream: =WriteStream, bytesWritten: Int)
  | StreamWriteWouldBlock(stream: =WriteStream)
  | StreamWriteFailed(stream: =WriteStream, error: SystemError)

/// `readInto` returns both the stream and the caller's reusable buffer on
/// every path. `bytesRead` bytes at the start of the buffer are valid.
export type =ReadIntoStep =
  | StreamBufferData(stream: =ReadStream, buffer: =IoBuffer, bytesRead: Int)
  | StreamBufferEnd(stream: =ReadStream, buffer: =IoBuffer)
  | StreamBufferWouldBlock(stream: =ReadStream, buffer: =IoBuffer)
  | StreamBufferFailed(
      stream: =ReadStream,
      buffer: =IoBuffer,
      error: SystemError,
    )

export type =WriteBufferStep =
  | StreamBufferWritten(
      stream: =WriteStream,
      buffer: =IoBuffer,
      bytesWritten: Int,
    )
  | StreamBufferWriteWouldBlock(stream: =WriteStream, buffer: =IoBuffer)
  | StreamBufferWriteFailed(
      stream: =WriteStream,
      buffer: =IoBuffer,
      error: SystemError,
    )

/// Outcome of a kernel-side transfer into this stream. Progress is reported
/// whenever any byte moved; a later call surfaces EOF, backpressure, or an
/// error that stopped the transfer early.
export type =SendFromStep =
  | StreamSendProgress(stream: =WriteStream, bytesSent: Int)
  | StreamSendEnd(stream: =WriteStream)
  | StreamSendWouldBlock(stream: =WriteStream)
  | StreamSendFailed(stream: =WriteStream, error: SystemError)

/// Closing consumes the capability even when the host close operation fails:
/// after an interrupted POSIX close, retrying the descriptor is unsafe because
/// its ownership state is unspecified and the number may already be reused.
export type CloseStep =
  | StreamClosed
  | StreamCloseFailed(error: SystemError)

export type WaitTimeout = WaitTimeout(private milliseconds: Int)

export type =ReadWaitStep =
  | ReadStreamReady(stream: =ReadStream)
  | ReadStreamWaitTimedOut(stream: =ReadStream)
  | ReadStreamWaitFailed(stream: =ReadStream, error: SystemError)

export type =WriteWaitStep =
  | WriteStreamReady(stream: =WriteStream)
  | WriteStreamWaitTimedOut(stream: =WriteStream)
  | WriteStreamWaitFailed(stream: =WriteStream, error: SystemError)

/// Add this stream's private descriptor to the kernel-owned file-action
/// state. No raw descriptor escapes the stream module.
export function addReadChildAction(
  actions: =SpawnFileActions,
  stream: =ChildReadStream,
  target: ChildDescriptor,
): =ReadChildActionStep {
  let ChildStreamReading(descriptor) = stream
  return match spawnKernel.addChildStream(
    actions: actions,
    source: descriptor,
    target: target,
  ) {
    ActionsChanged(=actions) => ReadChildActionAdded(
      actions: actions,
      stream: ChildStreamReading(descriptor: descriptor),
    ),
    ActionsChangeFailed(=actions, code) => ReadChildActionFailed(
      actions: actions,
      stream: ChildStreamReading(descriptor: descriptor),
      code: code,
    ),
  }
}

/// Add this stream's private descriptor to the kernel-owned file-action
/// state. No raw descriptor escapes the stream module.
export function addWriteChildAction(
  actions: =SpawnFileActions,
  stream: =ChildWriteStream,
  target: ChildDescriptor,
): =WriteChildActionStep {
  let ChildStreamWriting(descriptor) = stream
  return match spawnKernel.addChildStream(
    actions: actions,
    source: descriptor,
    target: target,
  ) {
    ActionsChanged(=actions) => WriteChildActionAdded(
      actions: actions,
      stream: ChildStreamWriting(descriptor: descriptor),
    ),
    ActionsChangeFailed(=actions, code) => WriteChildActionFailed(
      actions: actions,
      stream: ChildStreamWriting(descriptor: descriptor),
      code: code,
    ),
  }
}

/// Create a nonblocking, close-on-exec pipe for Uno/reactor I/O. Child stdio
/// must instead come from one of the dedicated child-pipe constructors below.
export function pipe(unused: Int): Result<=Pipe, SystemError> {
  if (unused != 0) {
    return Err(SystemError(
      kind: InvalidInput,
      operation: "stream.pipe",
      subject: None,
      code: None,
      message: "stream.pipe unused argument must be zero",
    ))
  }
  let =descriptors = makePipeDescriptors()
  let status = hostPipe(descriptors: *descriptors).value
  let pipeErrno = hostErrno.value
  if (status != 0) {
    releasePipeDescriptors(of: descriptors)
    return Err(hostError(operation: "stream.pipe", code: pipeErrno))
  }
  let readDescriptor = pipeReadDescriptor(of: *descriptors)
  let writeDescriptor = pipeWriteDescriptor(of: *descriptors)
  releasePipeDescriptors(of: descriptors)
  return match configureDescriptor(
    descriptor: readDescriptor,
  ) {
    Err(HostErrno(code)) => closePipeAfterFailure(
      readDescriptor: readDescriptor,
      writeDescriptor: writeDescriptor,
      code: code,
    ),
    Ok(_) => match configureDescriptor(
      descriptor: writeDescriptor,
    ) {
      Err(HostErrno(code)) => closePipeAfterFailure(
        readDescriptor: readDescriptor,
        writeDescriptor: writeDescriptor,
        code: code,
      ),
      Ok(_) => Ok(Pipe(
        read: StreamReading(descriptor: readDescriptor),
        write: StreamWriting(descriptor: writeDescriptor),
      )),
    },
  }
}

/// Create a pipe whose parent write endpoint is nonblocking and whose child
/// read endpoint is blocking. The child endpoint has no read API, so it can
/// only be closed or transferred into a spawn request.
export function childInputPipe(unused: Int): Result<=ChildInputPipe, SystemError> {
  return match pipe(unused: unused) {
    Err(error) => Err(error),
    Ok(=pair) => {
      let Pipe(read: =read, write: =write) = pair
      let StreamReading(descriptor) = read
      produce match configureChildDescriptor(
        descriptor: descriptor,
      ) {
        Ok(_) => Ok(ChildInputPipe(
          parent: write,
          child: ChildStreamReading(descriptor: descriptor),
        )),
        Err(HostErrno(code)) => {
          let parentClosed = close(stream: write)
          let closeStatus = hostCloseStatus(descriptor: descriptor).value
          let closeCode = hostErrno.value
          produce Err(withParentClose(error: configurationAndCloseError(
            operation: "stream.childInputPipe",
            code: code,
            closeStatus: closeStatus,
            closeCode: closeCode,
          ), parent: parentClosed))
        },
      }
    },
  }
}

/// Create a pipe whose parent read endpoint is nonblocking and whose child
/// write endpoint is blocking. Spawn establishes ordinary child SIGPIPE behavior.
export function childOutputPipe(unused: Int): Result<=ChildOutputPipe, SystemError> {
  return match pipe(unused: unused) {
    Err(error) => Err(error),
    Ok(=pair) => {
      let Pipe(read: =read, write: =write) = pair
      let StreamWriting(descriptor) = write
      produce match configureChildDescriptor(
        descriptor: descriptor,
      ) {
        Ok(_) => Ok(ChildOutputPipe(
          parent: read,
          child: ChildStreamWriting(descriptor: descriptor),
        )),
        Err(HostErrno(code)) => {
          let parentClosed = close(stream: read)
          let closeStatus = hostCloseStatus(descriptor: descriptor).value
          let closeCode = hostErrno.value
          produce Err(withParentClose(error: configurationAndCloseError(
            operation: "stream.childOutputPipe",
            code: code,
            closeStatus: closeStatus,
            closeCode: closeCode,
          ), parent: parentClosed))
        },
      }
    },
  }
}

/// Create a blocking close-on-exec pipe connecting two child processes.
export function childPipeline(unused: Int): Result<=ChildPipeline, SystemError> {
  return match pipe(unused: unused) {
    Err(error) => Err(error),
    Ok(=pair) => {
      let Pipe(read: =read, write: =write) = pair
      let StreamReading(readDescriptor) = read
      let StreamWriting(writeDescriptor) = write
      produce match configureChildDescriptor(
        descriptor: readDescriptor,
      ) {
        Err(HostErrno(code)) => childPipelineConfigurationFailed(
          readDescriptor: readDescriptor,
          writeDescriptor: writeDescriptor,
          code: code,
        ),
        Ok(_) => match configureChildDescriptor(
          descriptor: writeDescriptor,
        ) {
          Err(HostErrno(code)) => childPipelineConfigurationFailed(
            readDescriptor: readDescriptor,
            writeDescriptor: writeDescriptor,
            code: code,
          ),
          Ok(_) => Ok(ChildPipeline(
            read: ChildStreamReading(descriptor: readDescriptor),
            write: ChildStreamWriting(descriptor: writeDescriptor),
          )),
        },
      }
    },
  }
}

function childPipelineConfigurationFailed(
  readDescriptor: RawDescriptor,
  writeDescriptor: RawDescriptor,
  code: Int,
): Result<=ChildPipeline, SystemError> {
  let readCloseStatus = hostCloseStatus(descriptor: readDescriptor).value
  let readCloseCode = hostErrno.value
  let writeCloseStatus = hostCloseStatus(descriptor: writeDescriptor).value
  let writeCloseCode = hostErrno.value
  return Err(if (readCloseStatus == 0 && writeCloseStatus == 0) {
    produce hostError(operation: "stream.childPipeline", code: code)
  } else {
    produce SystemError(
      kind: Other,
      operation: "stream.childPipeline",
      subject: None,
      code: Some(code),
      message: "descriptor configuration failed with errno " + int.toString(of: code)
        + if (readCloseStatus == 0) {
          produce ""
        } else {
          produce "; read descriptor close failed with errno " + int.toString(of: readCloseCode)
        }
        + if (writeCloseStatus == 0) {
          produce ""
        } else {
          produce "; write descriptor close failed with errno " + int.toString(of: writeCloseCode)
        },
    )
  })
}

function configureDescriptor(
  descriptor: RawDescriptor,
): Result<Int, HostErrno> {
  let descriptorFlags = hostGetFlags(
    descriptor: descriptor,
    command: getDescriptorFlags,
  )
  let descriptorFlagsErrno = hostErrno.value
  if (descriptorFlags.value < 0) {
    return Err(HostErrno(code: descriptorFlagsErrno))
  }
  let descriptorStatus = hostSetFlags(
    descriptor: descriptor,
    command: setDescriptorFlags,
    flags: HostInt(value: includePowerOfTwoFlag(
      flags: descriptorFlags.value,
      flag: closeOnExecFlag.value,
    )),
  )
  let descriptorStatusErrno = hostErrno.value
  if (descriptorStatus.value < 0) {
    return Err(HostErrno(code: descriptorStatusErrno))
  }
  let statusFlags = hostGetFlags(
    descriptor: descriptor,
    command: getStatusFlags,
  )
  let statusFlagsErrno = hostErrno.value
  if (statusFlags.value < 0) {
    return Err(HostErrno(code: statusFlagsErrno))
  }
  let nonblockingStatus = hostSetFlags(
    descriptor: descriptor,
    command: setStatusFlags,
    flags: HostInt(value: includePowerOfTwoFlag(
      flags: statusFlags.value,
      flag: nonblockingFlag.value,
    )),
  )
  let nonblockingErrno = hostErrno.value
  if (nonblockingStatus.value < 0) {
    return Err(HostErrno(code: nonblockingErrno))
  }
  return Ok(0)
}

/// Establish the flags required of a descriptor which will cross exec as
/// child stdio. This is called only while a fresh child endpoint is uniquely
/// owned inside this module; it is never applied to an arbitrary Stream.
function configureChildDescriptor(
  descriptor: RawDescriptor,
): Result<Int, HostErrno> {
  let descriptorFlags = hostGetFlags(
    descriptor: descriptor,
    command: getDescriptorFlags,
  )
  let descriptorFlagsErrno = hostErrno.value
  if (descriptorFlags.value < 0) {
    return Err(HostErrno(code: descriptorFlagsErrno))
  }
  let descriptorStatus = hostSetFlags(
    descriptor: descriptor,
    command: setDescriptorFlags,
    flags: HostInt(value: includePowerOfTwoFlag(
      flags: descriptorFlags.value,
      flag: closeOnExecFlag.value,
    )),
  )
  let descriptorStatusErrno = hostErrno.value
  if (descriptorStatus.value < 0) {
    return Err(HostErrno(code: descriptorStatusErrno))
  }
  let statusFlags = hostGetFlags(
    descriptor: descriptor,
    command: getStatusFlags,
  )
  let statusFlagsErrno = hostErrno.value
  if (statusFlags.value < 0) {
    return Err(HostErrno(code: statusFlagsErrno))
  }
  let blockingStatus = hostSetFlags(
    descriptor: descriptor,
    command: setStatusFlags,
    flags: HostInt(value: excludePowerOfTwoFlag(
      flags: statusFlags.value,
      flag: nonblockingFlag.value,
    )),
  )
  let blockingErrno = hostErrno.value
  if (blockingStatus.value < 0) {
    return Err(HostErrno(code: blockingErrno))
  }
  return Ok(0)
}

function includePowerOfTwoFlag(flags: Int, flag: Int): Int {
  if (flags < 0 || flag <= 0) {
    return panic("stream host returned invalid descriptor flags")
  }
  let quotient = match flags / flag {
    Ok(value) => value,
    Err(_) => panic("stream descriptor flag quotient failed"),
  }
  let present = match quotient % 2 {
    Ok(value) => value,
    Err(_) => panic("stream descriptor flag remainder failed"),
  }
  return if (present == 0) {
    produce match flags + flag {
      Ok(value) => value,
      Err(_) => panic("stream descriptor flag overflow"),
    }
  } else {
    produce flags
  }
}

function excludePowerOfTwoFlag(flags: Int, flag: Int): Int {
  if (flags < 0 || flag <= 0) {
    return panic("stream host returned invalid descriptor flags")
  }
  let quotient = match flags / flag {
    Ok(value) => value,
    Err(_) => panic("stream descriptor flag quotient failed"),
  }
  let present = match quotient % 2 {
    Ok(value) => value,
    Err(_) => panic("stream descriptor flag remainder failed"),
  }
  return if (present == 0) {
    produce flags
  } else {
    produce match flags - flag {
      Ok(value) => value,
      Err(_) => panic("stream descriptor flag subtraction overflow"),
    }
  }
}

function closePipeAfterFailure(
  readDescriptor: RawDescriptor,
  writeDescriptor: RawDescriptor,
  code: Int,
): Result<=Pipe, SystemError> {
  let readCloseStatus = hostCloseStatus(descriptor: readDescriptor).value
  let readCloseCode = hostErrno.value
  let writeCloseStatus = hostCloseStatus(descriptor: writeDescriptor).value
  let writeCloseCode = hostErrno.value
  return Err(if (readCloseStatus == 0 && writeCloseStatus == 0) {
    produce hostError(operation: "stream.pipe", code: code)
  } else {
    produce SystemError(
      kind: Other,
      operation: "stream.pipe",
      subject: None,
      code: Some(code),
      message: "descriptor configuration failed with errno " + int.toString(of: code)
        + if (readCloseStatus == 0) {
          produce ""
        } else {
          produce "; read descriptor close failed with errno " + int.toString(of: readCloseCode)
        }
        + if (writeCloseStatus == 0) {
          produce ""
        } else {
          produce "; write descriptor close failed with errno " + int.toString(of: writeCloseCode)
        },
    )
  })
}

/// The milliseconds a validated timeout waits, so callers can spread one
/// budget across several waits.
export function timeoutMilliseconds(timeout: WaitTimeout): Int {
  let WaitTimeout(milliseconds) = timeout
  return milliseconds
}

/// A timeout from immediate polling through 24 hours.
export function waitTimeout(milliseconds: Int): Result<WaitTimeout, SystemError> {
  return if (milliseconds < 0 || milliseconds > 86400000) {
    produce Err(SystemError(
      kind: InvalidInput,
      operation: "stream.waitTimeout",
      subject: None,
      code: None,
      message: "milliseconds must be between 0 and 86400000",
    ))
  } else {
    produce Ok(WaitTimeout(milliseconds: milliseconds))
  }
}

/// Duplicate while returning both independently owned capabilities.
export function duplicateRead(stream: =ReadStream): =DuplicateReadStep {
  let StreamReading(descriptor) = stream
  let duplicate = hostDuplicate(descriptor: descriptor)
  let duplicateErrno = hostErrno.value
  if (duplicate == invalidDescriptor) {
    return DuplicateReadFailed(
      stream: StreamReading(descriptor: descriptor),
      error: hostError(operation: "stream.duplicateRead", code: duplicateErrno),
    )
  }
  return match configureDescriptor(descriptor: duplicate) {
    Ok(_) => DuplicatedRead(
      original: StreamReading(descriptor: descriptor),
      duplicate: StreamReading(descriptor: duplicate),
    ),
    Err(HostErrno(code)) => {
      let closeStatus = hostCloseStatus(descriptor: duplicate).value
      let closeCode = hostErrno.value
      produce DuplicateReadFailed(
        stream: StreamReading(descriptor: descriptor),
        error: configurationAndCloseError(
          operation: "stream.duplicateRead",
          code: code,
          closeStatus: closeStatus,
          closeCode: closeCode,
        ),
      )
    },
  }
}

/// Duplicate while returning both independently owned capabilities.
export function duplicateWrite(stream: =WriteStream): =DuplicateWriteStep {
  let StreamWriting(descriptor) = stream
  let duplicate = hostDuplicate(descriptor: descriptor)
  let duplicateErrno = hostErrno.value
  if (duplicate == invalidDescriptor) {
    return DuplicateWriteFailed(
      stream: StreamWriting(descriptor: descriptor),
      error: hostError(operation: "stream.duplicateWrite", code: duplicateErrno),
    )
  }
  return match configureDescriptor(descriptor: duplicate) {
    Ok(_) => DuplicatedWrite(
      original: StreamWriting(descriptor: descriptor),
      duplicate: StreamWriting(descriptor: duplicate),
    ),
    Err(HostErrno(code)) => {
      let closeStatus = hostCloseStatus(descriptor: duplicate).value
      let closeCode = hostErrno.value
      produce DuplicateWriteFailed(
        stream: StreamWriting(descriptor: descriptor),
        error: configurationAndCloseError(
          operation: "stream.duplicateWrite",
          code: code,
          closeStatus: closeStatus,
          closeCode: closeCode,
        ),
      )
    },
  }
}

/// Duplicate a blocking child write endpoint. Both returned capabilities stay
/// blocking and close-on-exec; neither exposes a Uno-side write operation.
export function duplicateChildWrite(
  stream: =ChildWriteStream,
): =DuplicateChildWriteStep {
  let ChildStreamWriting(descriptor) = stream
  let duplicate = hostDuplicate(descriptor: descriptor)
  let duplicateErrno = hostErrno.value
  if (duplicate == invalidDescriptor) {
    return DuplicateChildWriteFailed(
      stream: ChildStreamWriting(descriptor: descriptor),
      error: hostError(
        operation: "stream.duplicateChildWrite",
        code: duplicateErrno,
      ),
    )
  }
  return match configureChildDescriptor(
    descriptor: duplicate,
  ) {
    Ok(_) => DuplicatedChildWrite(
      original: ChildStreamWriting(descriptor: descriptor),
      duplicate: ChildStreamWriting(descriptor: duplicate),
    ),
    Err(HostErrno(code)) => {
      let closeStatus = hostCloseStatus(descriptor: duplicate).value
      let closeCode = hostErrno.value
      produce DuplicateChildWriteFailed(
        stream: ChildStreamWriting(descriptor: descriptor),
        error: configurationAndCloseError(
          operation: "stream.duplicateChildWrite",
          code: code,
          closeStatus: closeStatus,
          closeCode: closeCode,
        ),
      )
    },
  }
}

/// Read at most `maximumBytes`. Pipe reads never block; readiness and retry are
/// explicit. Regular-file streams may complete synchronously.
export function read(stream: =ReadStream, maximumBytes: Int): =ReadStep {
  if (maximumBytes <= 0 || maximumBytes > 67108864) {
    return StreamReadFailed(
      stream: stream,
      error: SystemError(
        kind: InvalidInput,
        operation: "stream.read",
        subject: None,
        code: None,
        message: "maximumBytes must be between 1 and 67108864",
      ),
    )
  }
  let StreamReading(descriptor) = stream
  return match allocateReadBuffer(capacity: maximumBytes) {
    BufferAllocationFailed(code) => StreamReadFailed(
      stream: StreamReading(descriptor: descriptor),
      error: SystemError(
        kind: ResourceLimit,
        operation: "stream.read",
        subject: None,
        code: Some(code),
        message: "out of memory reading stream",
      ),
    ),
    BufferAllocated(=buffer) => readIntoBuffer(
      descriptor: descriptor,
      buffer: buffer,
    ),
  }
}

function allocateReadBuffer(capacity: Int): =ReadBufferAllocation {
  let allocatedBytes = bufferAllocationSize(capacity: capacity)
  let =reservation = managedStorage.reserve(bytes: allocatedBytes)
  let =storage = hostAllocate(capacity: HostSize(value: allocatedBytes))
  let allocationErrno = hostErrno.value
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce BufferAllocationFailed(code: allocationErrno)
    },
    PresentStorage(=present) => BufferAllocated(buffer: ReadBuffer(
      storage: present,
      reservation: reservation,
      capacity: capacity,
    )),
  }
}

function bufferAllocationSize(capacity: Int): Int {
  return match capacity + 1 {
    Ok(value) => value,
    Err(_) => panic("stream buffer allocation size overflow"),
  }
}

function freezeReadBuffer(
  buffer: =ReadBuffer,
  initializedBytes: Int,
): Bytes {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  if (initializedBytes < 0 || initializedBytes > capacity) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("stream read initialized bytes exceed buffer capacity")
  }
  hostFill(
    destination: *storage atBytes initializedBytes,
    value: FillByte(value: 0),
    length: HostSize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initializedBytes,
    reservation: reservation,
  )
}

function readIntoBuffer(
  descriptor: RawDescriptor,
  buffer: =ReadBuffer,
): =ReadStep {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  let result = hostRead(
    descriptor: descriptor,
    destination: *storage,
    capacity: HostSize(value: capacity),
  )
  let code = hostErrno.value
  let count = result.value
  if (count > 0) {
    let contents = freezeReadBuffer(
      buffer: ReadBuffer(
        storage: storage,
        reservation: reservation,
        capacity: capacity,
      ),
      initializedBytes: count,
    )
    return StreamData(
      stream: StreamReading(descriptor: descriptor),
      bytes: contents,
    )
  } else if (count == 0) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return StreamEnd(stream: StreamReading(descriptor: descriptor))
  } else {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return if (code == errnoAgain.value || code == errnoWouldBlock.value) {
      produce StreamReadWouldBlock(stream: StreamReading(descriptor: descriptor))
    } else {
      produce StreamReadFailed(
        stream: StreamReading(descriptor: descriptor),
        error: hostError(operation: "stream.read", code: code),
      )
    }
  }
}

/// Attempt one binary write. Partial progress and backpressure are explicit.
export function write(stream: =WriteStream, contents: Bytes): =WriteStep {
  let StreamWriting(descriptor) = stream
  return writeHost(descriptor: descriptor, contents: contents)
}

/// Read at most `maximumBytes` (1 through the buffer capacity) into the
/// caller's reusable buffer. No allocation happens on any path.
export function readInto(
  stream: =ReadStream,
  buffer: =IoBuffer,
  maximumBytes: Int,
): =ReadIntoStep {
  let BufferCapacity(=sized, capacity) = ioBuffer.capacity(buffer: buffer)
  if (maximumBytes < 1 || maximumBytes > capacity) {
    return StreamBufferFailed(
      stream: stream,
      buffer: sized,
      error: invalidInput(
        operation: "stream.readInto",
        message: "maximumBytes must be between 1 and the buffer capacity",
      ),
    )
  }
  let StreamReading(descriptor) = stream
  let BufferTransfer(=next, count, code) = ioBuffer.readFromDescriptor(
    buffer: sized,
    descriptor: descriptor,
    maximumBytes: maximumBytes,
  )
  let =owned = fromReadDescriptor(descriptor: descriptor)
  return if (count > 0) {
    produce StreamBufferData(stream: owned, buffer: next, bytesRead: count)
  } else if (count == 0) {
    produce StreamBufferEnd(stream: owned, buffer: next)
  } else if (code == errnoAgain.value || code == errnoWouldBlock.value) {
    produce StreamBufferWouldBlock(stream: owned, buffer: next)
  } else {
    produce StreamBufferFailed(
      stream: owned,
      buffer: next,
      error: hostError(operation: "stream.readInto", code: code),
    )
  }
}

/// Attempt one write of the buffer range `[from, to)` without copying it.
/// Partial progress and backpressure are explicit, as with `write`.
export function writeBuffer(
  stream: =WriteStream,
  buffer: =IoBuffer,
  from: Int,
  to: Int,
): =WriteBufferStep {
  let BufferCapacity(=sized, capacity) = ioBuffer.capacity(buffer: buffer)
  if (from < 0 || to <= from || to > capacity) {
    return StreamBufferWriteFailed(
      stream: stream,
      buffer: sized,
      error: invalidInput(
        operation: "stream.writeBuffer",
        message: "range must satisfy 0 <= from < to <= buffer capacity",
      ),
    )
  }
  let StreamWriting(descriptor) = stream
  let BufferTransfer(=next, count, code) = ioBuffer.writeToDescriptor(
    buffer: sized,
    descriptor: descriptor,
    from: from,
    to: to,
  )
  let =owned = fromWriteDescriptor(descriptor: descriptor)
  return if (count >= 0) {
    produce StreamBufferWritten(stream: owned, buffer: next, bytesWritten: count)
  } else if (code == errnoAgain.value || code == errnoWouldBlock.value) {
    produce StreamBufferWriteWouldBlock(stream: owned, buffer: next)
  } else {
    produce StreamBufferWriteFailed(
      stream: owned,
      buffer: next,
      error: hostError(operation: "stream.writeBuffer", code: code),
    )
  }
}

/// Gather `chunks` with writev(2) (at most 64 chunks per host call) without
/// concatenating them. Batches continue while each is written completely;
/// `StreamWriteProgress` reports the total, which may be short of the input
/// under backpressure. Resume with `posix:io/buffer.advanceChunks`.
export function writeChunks(stream: =WriteStream, chunks: List<Bytes>): =WriteStep {
  let StreamWriting(descriptor) = stream
  return writeChunksFrom(descriptor: descriptor, chunks: chunks, written: 0)
}

function writeChunksFrom(
  descriptor: RawDescriptor,
  chunks: List<Bytes>,
  written: Int,
): =WriteStep {
  let VectorWrite(count, code, requested) = ioBuffer.writeVector(
    descriptor: descriptor,
    chunks: chunks,
  )
  if (requested == 0) {
    return StreamWriteProgress(
      stream: fromWriteDescriptor(descriptor: descriptor),
      bytesWritten: written,
    )
  }
  if (count < 0) {
    let =owned = fromWriteDescriptor(descriptor: descriptor)
    return if (written > 0) {
      produce StreamWriteProgress(stream: owned, bytesWritten: written)
    } else if (code == errnoAgain.value || code == errnoWouldBlock.value) {
      produce StreamWriteWouldBlock(stream: owned)
    } else {
      produce StreamWriteFailed(
        stream: owned,
        error: hostError(operation: "stream.writeChunks", code: code),
      )
    }
  }
  let total = exactSum(left: written, right: count)
  return if (count == requested) {
    produce writeChunksFrom(
      descriptor: descriptor,
      chunks: ioBuffer.advanceChunks(chunks: chunks, count: count),
      written: total,
    )
  } else {
    produce StreamWriteProgress(
      stream: fromWriteDescriptor(descriptor: descriptor),
      bytesWritten: total,
    )
  }
}

/// Linux sendfile(2): move up to `count` bytes (1 through 2147479552) from a
/// descriptor owned by another POSIX capability module into this stream
/// inside the kernel. With `Some(offset)` the source position is untouched
/// and the transfer starts there; with `None` it starts at, and advances, the
/// source's file position. EINTR is retried. Other hosts report Unsupported.
export function sendFromDescriptor(
  stream: =WriteStream,
  source: RawDescriptor,
  offset: Option<Int>,
  count: Int,
): =SendFromStep {
  if (count < 1 || count > maximumSendBytes) {
    return StreamSendFailed(
      stream: stream,
      error: invalidInput(
        operation: "stream.sendFromDescriptor",
        message: "count must be between 1 and 2147479552",
      ),
    )
  }
  let start = match offset {
    None => 0,
    Some(value) => value,
  }
  if (start < 0) {
    return StreamSendFailed(
      stream: stream,
      error: invalidInput(
        operation: "stream.sendFromDescriptor",
        message: "offset must not be negative",
      ),
    )
  }
  let library = openLibrary(path: programImage, mode: loadNow)
  if (library == noLibrary) {
    return StreamSendFailed(stream: stream, error: sendUnsupported())
  }
  let symbolName = "sendfile64"
  let symbol = findSymbol(library: library, name: *symbolName)
  if (symbol == noSymbol) {
    closeProgramImage(library: library)
    return StreamSendFailed(stream: stream, error: sendUnsupported())
  }
  let StreamWriting(descriptor) = stream
  let =sender = sendFileFunction(of: symbol)
  let =cell = makeOffsetCell()
  setOffsetValue(of: *cell, to: HostOffset(value: start))
  let SendProgress(=usedFunction, =usedCell, sent, code, ended) = sendRepeatedly(
    progress: SendProgress(
      sender: sender,
      cell: cell,
      sent: 0,
      code: 0,
      ended: InputRemains,
    ),
    output: descriptor,
    input: source,
    offsetMode: match offset {
      None => DescriptorOffset,
      Some(_) => ExplicitOffset,
    },
    remaining: count,
  )
  endSendFile(fn: usedFunction)
  releaseOffsetCell(of: usedCell)
  closeProgramImage(library: library)
  let =owned = fromWriteDescriptor(descriptor: descriptor)
  return if (sent > 0) {
    produce StreamSendProgress(stream: owned, bytesSent: sent)
  } else if (ended == InputEnded) {
    produce StreamSendEnd(stream: owned)
  } else if (code == errnoAgain.value || code == errnoWouldBlock.value) {
    produce StreamSendWouldBlock(stream: owned)
  } else {
    produce StreamSendFailed(
      stream: owned,
      error: hostError(operation: "stream.sendFromDescriptor", code: code),
    )
  }
}

type InputEnd =
  | InputEnded
  | InputRemains

type =SendProgress = SendProgress(
  sender: =SendFileFunction,
  cell: =OffsetCell,
  sent: Int,
  code: Int,
  ended: InputEnd,
)

/// Whether sendfile reads from the offset cell or the descriptor's own position.
type SendOffset =
  | ExplicitOffset
  | DescriptorOffset

function sendRepeatedly(
  progress: =SendProgress,
  output: RawDescriptor,
  input: RawDescriptor,
  offsetMode: SendOffset,
  remaining: Int,
): =SendProgress {
  let SendProgress(=sender, =cell, sent, _, _) = progress
  let position = if (offsetMode == ExplicitOffset) {
    produce offsetAddress(of: *cell)
  } else {
    produce noOffset
  }
  let result = callSendFile(
    fn: *sender,
    output: output,
    input: input,
    offset: position,
    count: HostSize(value: remaining),
  ).value
  let code = hostErrno.value
  if (result < 0) {
    return if (code == errnoInterrupted.value) {
      produce sendRepeatedly(
        progress: SendProgress(sender: sender, cell: cell, sent: sent, code: 0, ended: InputRemains),
        output: output,
        input: input,
        offsetMode: offsetMode,
        remaining: remaining,
      )
    } else {
      produce SendProgress(sender: sender, cell: cell, sent: sent, code: code, ended: InputRemains)
    }
  }
  if (result == 0) {
    return SendProgress(sender: sender, cell: cell, sent: sent, code: 0, ended: InputEnded)
  }
  if (result > remaining) {
    endSendFile(fn: sender)
    releaseOffsetCell(of: cell)
    return panic("sendfile reported more bytes than requested")
  }
  let total = exactSum(left: sent, right: result)
  let left = exactDifference(left: remaining, right: result)
  return if (left == 0) {
    produce SendProgress(sender: sender, cell: cell, sent: total, code: 0, ended: InputRemains)
  } else {
    produce sendRepeatedly(
      progress: SendProgress(sender: sender, cell: cell, sent: total, code: 0, ended: InputRemains),
      output: output,
      input: input,
      offsetMode: offsetMode,
      remaining: left,
    )
  }
}

function sendUnsupported(): SystemError {
  return SystemError(
    kind: Unsupported,
    operation: "stream.sendFromDescriptor",
    subject: None,
    code: None,
    message: "sendfile(2) is only available on Linux hosts",
  )
}

function invalidInput(operation: String, message: String): SystemError {
  return SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: None,
    code: None,
    message: message,
  )
}

function exactSum(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("stream byte count overflow"),
  }
}

function exactDifference(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("stream byte count overflow"),
  }
}

/// Consume either stream direction exactly once.
export function close(stream: =Stream): CloseStep {
  let descriptor = match stream {
    StreamReading(value) => value,
    StreamWriting(value) => value,
  }
  return match hostClose(descriptor: descriptor) {
    Ok(_) => StreamClosed,
    Err(HostErrno(code)) => StreamCloseFailed(error: hostError(
      operation: "stream.close",
      code: code,
    )),
  }
}

/// Consume a blocking child read endpoint without exposing its descriptor.
export function closeChildRead(stream: =ChildReadStream): CloseStep {
  let ChildStreamReading(descriptor) = stream
  return match hostClose(descriptor: descriptor) {
    Ok(_) => StreamClosed,
    Err(HostErrno(code)) => StreamCloseFailed(error: hostError(
      operation: "stream.closeChildRead",
      code: code,
    )),
  }
}

/// Consume a blocking child write endpoint without exposing its descriptor.
export function closeChildWrite(stream: =ChildWriteStream): CloseStep {
  let ChildStreamWriting(descriptor) = stream
  return match hostClose(descriptor: descriptor) {
    Ok(_) => StreamClosed,
    Err(HostErrno(code)) => StreamCloseFailed(error: hostError(
      operation: "stream.closeChildWrite",
      code: code,
    )),
  }
}

export function waitReadable(
  stream: =ReadStream,
  timeout: WaitTimeout,
): =ReadWaitStep {
  let StreamReading(descriptor) = stream
  let WaitTimeout(milliseconds) = timeout
  return waitReadHost(descriptor: descriptor, milliseconds: milliseconds)
}

export function waitWritable(
  stream: =WriteStream,
  timeout: WaitTimeout,
): =WriteWaitStep {
  let StreamWriting(descriptor) = stream
  let WaitTimeout(milliseconds) = timeout
  return waitWriteHost(descriptor: descriptor, milliseconds: milliseconds)
}

function writeHost(descriptor: RawDescriptor, contents: Bytes): =WriteStep {
  let result = hostWrite(
    descriptor: descriptor,
    contents: *contents,
    length: HostSize(value: bytes.length(of: contents)),
  )
  let code = hostErrno.value
  let written = result.value
  return if (written >= 0) {
    produce StreamWriteProgress(
      stream: StreamWriting(descriptor: descriptor),
      bytesWritten: written,
    )
  } else if (code == errnoAgain.value || code == errnoWouldBlock.value) {
    produce StreamWriteWouldBlock(stream: StreamWriting(descriptor: descriptor))
  } else {
    produce StreamWriteFailed(
      stream: StreamWriting(descriptor: descriptor),
      error: hostError(operation: "stream.write", code: code),
    )
  }
}

function hostClose(descriptor: RawDescriptor): Result<Int, HostErrno> {
  let status = hostCloseStatus(descriptor: descriptor).value
  let code = hostErrno.value
  return if (status == 0) {
    produce Ok(status)
  } else {
    produce Err(HostErrno(code: code))
  }
}

function waitReadHost(
  descriptor: RawDescriptor,
  milliseconds: Int,
): =ReadWaitStep {
  return match hostPollDescriptor(
    descriptor: descriptor,
    events: pollReadable,
    milliseconds: milliseconds,
  ) {
    Ok(ready) => if (ready == 0) {
      produce ReadStreamWaitTimedOut(stream: StreamReading(descriptor: descriptor))
    } else {
      produce ReadStreamReady(stream: StreamReading(descriptor: descriptor))
    },
    Err(HostErrno(code)) => ReadStreamWaitFailed(
      stream: StreamReading(descriptor: descriptor),
      error: hostError(operation: "stream.waitReadable", code: code),
    ),
  }
}

function waitWriteHost(
  descriptor: RawDescriptor,
  milliseconds: Int,
): =WriteWaitStep {
  return match hostPollDescriptor(
    descriptor: descriptor,
    events: pollWritable,
    milliseconds: milliseconds,
  ) {
    Ok(ready) => if (ready == 0) {
      produce WriteStreamWaitTimedOut(stream: StreamWriting(descriptor: descriptor))
    } else {
      produce WriteStreamReady(stream: StreamWriting(descriptor: descriptor))
    },
    Err(HostErrno(code)) => WriteStreamWaitFailed(
      stream: StreamWriting(descriptor: descriptor),
      error: hostError(operation: "stream.waitWritable", code: code),
    ),
  }
}

function hostPollDescriptor(
  descriptor: RawDescriptor,
  events: HostInt,
  milliseconds: Int,
): Result<Int, HostErrno> {
  let =item = makePollDescriptor()
  setPollDescriptor(of: *item, to: descriptor)
  setPollEvents(of: *item, to: HostShort(value: events.value))
  let status = hostPoll(
    descriptors: *item,
    count: HostDescriptorCount(value: 1),
    milliseconds: HostInt(value: milliseconds),
  )
  let code = hostErrno.value
  releasePollDescriptor(of: item)
  return if (status.value < 0) {
    produce Err(HostErrno(code: code))
  } else {
    produce Ok(status.value)
  }
}

function hostError(operation: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: operation + " failed with errno " + int.toString(of: code),
  )
}

/// A child pipe that could not be configured also closes its parent end.
function withParentClose(error: SystemError, parent: CloseStep): SystemError {
  return match parent {
    StreamClosed => error,
    StreamCloseFailed(closing) => SystemError(
      kind: error.kind,
      operation: error.operation,
      subject: error.subject,
      code: error.code,
      message: error.message + "; " + closing.message,
    ),
  }
}

/// The library is the running program itself, so its handle always closes.
function closeProgramImage(library: DynamicLibrary): void {
  if (closeLibrary(library: library).value != 0) {
    return panic("dlclose failed for the running program image")
  }
  return void
}

function configurationAndCloseError(
  operation: String,
  code: Int,
  closeStatus: Int,
  closeCode: Int,
): SystemError {
  return if (closeStatus == 0) {
    produce hostError(operation: operation, code: code)
  } else {
    produce SystemError(
      kind: Other,
      operation: operation,
      subject: None,
      code: Some(code),
      message: "descriptor configuration failed with errno " + int.toString(of: code)
        + "; duplicate close failed with errno " + int.toString(of: closeCode),
    )
  }
}
