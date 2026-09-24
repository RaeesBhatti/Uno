// posix:fs — filesystem read/write (POSIX target).
// Trust surface: direct libc externs. Descriptor-to-stream transfer is
// ordinary Uno over the shared nominal POSIX descriptor capability.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:int" as int
import "uno:list" as list
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import { type U32 } from "uno:u32"
import "uno:u32" as u32
import {
  type HostInt,
  type HostSignedSize,
  type HostSize,
} from "posix:host_memory"
import "uno:string" as string
import { type Written, Written } from "posix:io"
import { type Path } from "posix:path"
import "posix:path" as hostPath
import { type RawDescriptor } from "posix:descriptor"
import { type =ReadStream, type =WriteStream } from "posix:stream"
import "posix:stream" as stream
import "posix:system" as system
import {
  type SystemError,
  SystemError,
  InvalidData,
  InvalidInput,
  NotFound,
  Other,
  ResourceLimit,
  Unsupported,
} from "posix:system"

type FileKindMatch = MatchingFileKind | DifferentFileKind
type FileStatus = FileStatus(regular: FileKindMatch, size: Int)
type DirectoryStatus = DirectoryStatus(directory: FileKindMatch)
type DestinationStatus = DestinationStatus(regular: FileKindMatch, mode: Int)
type HostErrno = HostErrno(code: Int)

// Filesystem policy remains ordinary Uno. This direct boundary exposes only
// raw POSIX calls, constants, and caller-owned status storage. Uno composes
// flags, snapshots errno, classifies modes, and constructs public errors.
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
  type "void *" as StorageObservation
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    length: HostSize,
  ): StorageObservation
}

extern "<unistd.h>" for posix {
  type "off_t" as HostOffset(value: Int)
  function "read" as hostRead(
    descriptor: RawDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "pread" as hostReadAt(
    descriptor: RawDescriptor,
    destination: *Storage,
    capacity: HostSize,
    offset: HostOffset,
  ): HostSignedSize
  function "write" as hostWrite(
    descriptor: RawDescriptor,
    contents: *Bytes,
    length: HostSize,
  ): HostSignedSize
}

extern "<fcntl.h>" for posix {
  constant "-1" as invalidDescriptor: RawDescriptor
  constant "O_RDONLY" as openReadOnly: HostInt
  constant "O_WRONLY" as openWriteOnly: HostInt
  constant "O_CREAT" as openCreate: HostInt
  constant "O_TRUNC" as openTruncate: HostInt
  constant "O_APPEND" as openAppend: HostInt
  constant "O_EXCL" as openExclusive: HostInt
  constant "O_DIRECTORY" as openDirectoryOnly: HostInt
  constant "O_NOFOLLOW" as openNoFollow: HostInt
  constant "O_CLOEXEC" as openCloseOnExec: HostInt
  constant "AT_SYMLINK_NOFOLLOW" as inspectNoFollow: HostInt
  constant "AT_REMOVEDIR" as removeDirectoryFlag: HostInt
  constant "0666" as defaultFileMode: HostInt

  variadic function "open" as rawOpen(
    path: *String,
    flags: HostInt,
  ): RawDescriptor
  variadic function "open" as rawCreate(
    path: *String,
    flags: HostInt,
    mode: HostInt,
  ): RawDescriptor
  variadic function "openat" as rawOpenAt(
    directory: RawDescriptor,
    name: *String,
    flags: HostInt,
  ): RawDescriptor
  variadic function "openat" as rawCreateAt(
    directory: RawDescriptor,
    name: *String,
    flags: HostInt,
    mode: HostInt,
  ): RawDescriptor
}

extern "<sys/stat.h>" for posix {
  type "mode_t" as HostMode(value: Int)
  type "off_t" as HostStatOffset(value: Int)

  storage "struct stat" as =FileStatusStorage {
    zeroed as makeFileStatus(): =FileStatusStorage
    get "st_mode" as fileStatusMode(of: *FileStatusStorage): HostMode
    get "st_size" as fileStatusSize(of: *FileStatusStorage): HostStatOffset
    end as releaseFileStatus(of: =FileStatusStorage): void
  }

  constant "S_IFMT" as fileTypeMask: HostInt
  constant "S_IFREG" as regularFileType: HostInt
  constant "S_IFDIR" as directoryFileType: HostInt
  constant "07777" as permissionMask: HostInt
  constant "0700" as privateDirectoryMode: HostInt

  function "fstat" as rawInspectFile(
    descriptor: RawDescriptor,
    status: *FileStatusStorage,
  ): HostInt
  function "fstatat" as rawInspectFileAt(
    directory: RawDescriptor,
    name: *String,
    status: *FileStatusStorage,
    flags: HostInt,
  ): HostInt
  function "fchmod" as rawChangeMode(
    descriptor: RawDescriptor,
    mode: HostMode,
  ): HostInt
  function "mkdirat" as rawCreateDirectoryAt(
    directory: RawDescriptor,
    name: *String,
    mode: HostMode,
  ): HostInt
}

extern "<unistd.h>" for posix {
  type "pid_t" as HostProcessId(value: Int)

  function "getpid" as hostProcessId(): HostProcessId
  function "unlinkat" as rawRemoveAt(
    directory: RawDescriptor,
    name: *String,
    flags: HostInt,
  ): HostInt
}

extern "<stdio.h>" for posix {
  function "renameat" as rawRenameAt(
    fromDirectory: RawDescriptor,
    from: *String,
    toDirectory: RawDescriptor,
    to: *String,
  ): HostInt
}

extern "<unistd.h>" for posix {
  function "fsync" as hostSynchronizeStatus(
    descriptor: RawDescriptor,
  ): HostInt
  function "close" as hostCloseStatus(
    descriptor: RawDescriptor,
  ): HostInt
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: HostInt
  constant "EINVAL" as errnoInvalidArgument: HostInt
  constant "EILSEQ" as errnoInvalidSequence: HostInt
  constant "EINTR" as errnoInterrupted: HostInt
  constant "ENOENT" as errnoNotFound: HostInt
  constant "EEXIST" as errnoExists: HostInt
}

function hostOpenRead(path: String): Result<RawDescriptor, HostErrno> {
  let descriptor = rawOpen(
    path: *path,
    flags: HostInt(value: addOpenFlag(
      flags: openReadOnly.value,
      flag: openCloseOnExec,
    )),
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostCreateWrite(path: String): Result<RawDescriptor, HostErrno> {
  let descriptor = rawCreate(
    path: *path,
    flags: HostInt(value: addOpenFlag(
      flags: addOpenFlag(
        flags: addOpenFlag(flags: openWriteOnly.value, flag: openCreate),
        flag: openTruncate,
      ),
      flag: openCloseOnExec,
    )),
    mode: defaultFileMode,
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostAppendWrite(path: String): Result<RawDescriptor, HostErrno> {
  let descriptor = rawCreate(
    path: *path,
    flags: HostInt(value: addOpenFlag(
      flags: addOpenFlag(
        flags: addOpenFlag(flags: openWriteOnly.value, flag: openCreate),
        flag: openAppend,
      ),
      flag: openCloseOnExec,
    )),
    mode: defaultFileMode,
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostOpenDirectory(path: String): Result<RawDescriptor, HostErrno> {
  let descriptor = rawOpen(
    path: *path,
    flags: HostInt(value: directoryOpenFlags(unused: 0)),
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostOpenDirectoryAt(
  directory: RawDescriptor,
  name: String,
): Result<RawDescriptor, HostErrno> {
  let descriptor = rawOpenAt(
    directory: directory,
    name: *name,
    flags: HostInt(value: directoryOpenFlags(unused: 0)),
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostOpenFileAt(
  directory: RawDescriptor,
  name: String,
): Result<RawDescriptor, HostErrno> {
  let descriptor = rawOpenAt(
    directory: directory,
    name: *name,
    flags: HostInt(value: addOpenFlag(
      flags: addOpenFlag(flags: openReadOnly.value, flag: openNoFollow),
      flag: openCloseOnExec,
    )),
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostCreateFileAt(
  directory: RawDescriptor,
  name: String,
): Result<RawDescriptor, HostErrno> {
  let descriptor = rawCreateAt(
    directory: directory,
    name: *name,
    flags: HostInt(value: addOpenFlag(
      flags: addOpenFlag(
        flags: addOpenFlag(
          flags: addOpenFlag(flags: openWriteOnly.value, flag: openCreate),
          flag: openExclusive,
        ),
        flag: openNoFollow,
      ),
      flag: openCloseOnExec,
    )),
    mode: defaultFileMode,
  )
  let code = hostErrno.value
  return descriptorResult(descriptor: descriptor, code: code)
}

function hostInspectFileAt(
  directory: RawDescriptor,
  name: String,
): Result<DestinationStatus, HostErrno> {
  let =status = makeFileStatus()
  let result = rawInspectFileAt(
    directory: directory,
    name: *name,
    status: *status,
    flags: inspectNoFollow,
  )
  let code = hostErrno.value
  if (result.value != 0) {
    releaseFileStatus(of: status)
    return Err(HostErrno(code: code))
  }
  let mode = fileStatusMode(of: *status)
  releaseFileStatus(of: status)
  return Ok(DestinationStatus(
    regular: modeHasType(mode: mode, kind: regularFileType.value),
    mode: maskedMode(mode: mode, mask: permissionMask.value),
  ))
}

function hostRemoveFileAt(
  directory: RawDescriptor,
  name: String,
): Result<Int, HostErrno> {
  let status = rawRemoveAt(
    directory: directory,
    name: *name,
    flags: HostInt(value: 0),
  )
  let code = hostErrno.value
  return hostStatus(status: status, code: code)
}

function hostRenameWithin(
  directory: RawDescriptor,
  from: String,
  to: String,
): Result<Int, HostErrno> {
  let status = rawRenameAt(
    fromDirectory: directory,
    from: *from,
    toDirectory: directory,
    to: *to,
  )
  let code = hostErrno.value
  return hostStatus(status: status, code: code)
}

function hostChangeMode(
  descriptor: RawDescriptor,
  mode: HostMode,
): Result<Int, HostErrno> {
  let status = rawChangeMode(descriptor: descriptor, mode: mode)
  let code = hostErrno.value
  return hostStatus(status: status, code: code)
}

function hostCreateDirectoryAt(
  directory: RawDescriptor,
  name: String,
): Result<Int, HostErrno> {
  let status = rawCreateDirectoryAt(
    directory: directory,
    name: *name,
    mode: HostMode(value: privateDirectoryMode.value),
  )
  let code = hostErrno.value
  return hostStatus(status: status, code: code)
}

function hostInspectDirectoryAt(
  directory: RawDescriptor,
  name: String,
): Result<DirectoryStatus, HostErrno> {
  let =status = makeFileStatus()
  let result = rawInspectFileAt(
    directory: directory,
    name: *name,
    status: *status,
    flags: inspectNoFollow,
  )
  let code = hostErrno.value
  if (result.value != 0) {
    releaseFileStatus(of: status)
    return Err(HostErrno(code: code))
  }
  let mode = fileStatusMode(of: *status)
  releaseFileStatus(of: status)
  return Ok(DirectoryStatus(directory: modeHasType(
    mode: mode,
    kind: directoryFileType.value,
  )))
}

function hostRemoveDirectoryAt(
  directory: RawDescriptor,
  name: String,
): Result<Int, HostErrno> {
  let status = rawRemoveAt(
    directory: directory,
    name: *name,
    flags: removeDirectoryFlag,
  )
  let code = hostErrno.value
  return hostStatus(status: status, code: code)
}

function inspectFile(descriptor: RawDescriptor): Result<FileStatus, HostErrno> {
  let =status = makeFileStatus()
  let result = rawInspectFile(descriptor: descriptor, status: *status)
  let code = hostErrno.value
  if (result.value != 0) {
    releaseFileStatus(of: status)
    return Err(HostErrno(code: code))
  }
  let mode = fileStatusMode(of: *status)
  let size = fileStatusSize(of: *status).value
  releaseFileStatus(of: status)
  return Ok(FileStatus(
    regular: modeHasType(mode: mode, kind: regularFileType.value),
    size: size,
  ))
}

function descriptorResult(
  descriptor: RawDescriptor,
  code: Int,
): Result<RawDescriptor, HostErrno> {
  return if (descriptor == invalidDescriptor) {
    produce Err(HostErrno(code: code))
  } else {
    produce Ok(descriptor)
  }
}

function hostStatus(status: HostInt, code: Int): Result<Int, HostErrno> {
  return if (status.value == 0) {
    produce Ok(status.value)
  } else {
    produce Err(HostErrno(code: code))
  }
}

function directoryOpenFlags(unused: Int): Int {
  if (unused != 0) {
    return panic("fs directoryOpenFlags unused argument must be zero")
  }
  return addOpenFlag(
    flags: addOpenFlag(
      flags: addOpenFlag(flags: openReadOnly.value, flag: openDirectoryOnly),
      flag: openNoFollow,
    ),
    flag: openCloseOnExec,
  )
}

function addOpenFlag(flags: Int, flag: HostInt): Int {
  return match flags + flag.value {
    Ok(value) => value,
    Err(_) => panic("fs host flag combination overflow"),
  }
}

function modeHasType(mode: HostMode, kind: Int): FileKindMatch {
  return if (maskedMode(mode: mode, mask: fileTypeMask.value) == kind) {
    produce MatchingFileKind
  } else {
    produce DifferentFileKind
  }
}

function maskedMode(mode: HostMode, mask: Int): Int {
  let modeBits = hostModeU32(value: mode.value)
  let maskBits = hostModeU32(value: mask)
  return u32.toInt(of: u32.bitAnd(left: modeBits, right: maskBits))
}

function hostModeU32(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(bits) => bits,
    Err(_) => panic("fs host returned mode bits outside U32"),
  }
}

/// Private linear ownership around raw host storage. The imported pointer is
/// deliberately not Uno-managed: only this constructor couples it to the one
/// matching `free` call.
type =ReadBuffer = ReadBuffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)
type =ReadBufferAllocation =
  | BufferAllocated(buffer: =ReadBuffer)
  | BufferAllocationFailed(code: Int)

type =ParentFile = ParentFile(directory: RawDescriptor, name: String)
type =TemporaryFile = TemporaryFile(
  parent: RawDescriptor,
  descriptor: RawDescriptor,
  name: String,
)

/// An owned file descriptor. Its constructors and descriptor are private to
/// this module; callers can only obtain one from an open operation.
export type =File =
  | Reading(private descriptor: RawDescriptor)
  | Writing(private descriptor: RawDescriptor)

/// State-specific capabilities prevent reads from write-only descriptors and
/// writes to read-only descriptors while `close` accepts either capability.
export type =ReadFile = { Reading } of File
export type =WriteFile = { Writing } of File

/// `read` always returns ownership of the file, including on EOF or failure.
export type =ReadStep =
  | ReadChunk(file: =ReadFile, bytes: Bytes)
  | ReadEnd(file: =ReadFile)
  | ReadFailed(file: =ReadFile, error: SystemError)

/// `write` reports partial progress and always returns ownership of the file.
export type =WriteStep =
  | WriteComplete(file: =WriteFile, bytesWritten: Int)
  | WriteFailed(file: =WriteFile, bytesWritten: Int, error: SystemError)

/// Proof that ownership was consumed by `close`.
export type Closed = | Closed

/// A successful path probe distinguishes absence from host failures such as
/// permission denial. This prevents inaccessible paths from masquerading as
/// missing files.
export type Presence =
  | Present
  | Missing

/// Read an entire UTF-8 text file within an explicit byte bound.
export function readText(path: Path, maximumBytes: Int): Result<String, SystemError> {
  let operation = "fs.readText"
  let subject = pathSubject(path: path)
  return match readWholeFile(
    path: path,
    maximumBytes: maximumBytes,
    operation: operation,
    subject: subject,
  ) {
    Err(error) => Err(error),
    Ok(contents) => match bytes.toUtf8(of: contents) {
      Some(text) => Ok(text),
      None => Err(SystemError(
        kind: InvalidData,
        operation: operation,
        subject: Some(subject),
        code: Some(errnoInvalidSequence.value),
        message: "file is not valid UTF-8",
      )),
    },
  }
}

/// Write `contents` as UTF-8, replacing the file.
export function writeText(path: Path, contents: String): Result<Written, SystemError> {
  return writeBytes(path: path, contents: bytes.fromUtf8(of: contents))
}

/// Read an entire file as bytes within an explicit byte bound.
export function readBytes(path: Path, maximumBytes: Int): Result<Bytes, SystemError> {
  let operation = "fs.readBytes"
  return readWholeFile(
    path: path,
    maximumBytes: maximumBytes,
    operation: operation,
    subject: pathSubject(path: path),
  )
}

function readWholeFile(
  path: Path,
  maximumBytes: Int,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  if (maximumBytes < 0 || maximumBytes > 67108864) {
    return Err(SystemError(
      kind: InvalidInput,
      operation: operation,
      subject: Some(subject),
      code: Some(errnoInvalidArgument.value),
      message: "maximumBytes must be between 0 and 67108864",
    ))
  }
  return match openRead(path: path) {
    Err(error) => Err(contextualError(
      error: error,
      operation: operation,
      subject: subject,
      message: error.message,
    )),
    Ok(=file) => inspectWholeFile(
      file: file,
      maximumBytes: maximumBytes,
      operation: operation,
      subject: subject,
    ),
  }
}

function inspectWholeFile(
  file: =ReadFile,
  maximumBytes: Int,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  let Reading(descriptor) = file
  let inspected = inspectFile(descriptor: descriptor)
  let =next = readingFile(descriptor: descriptor)
  return match inspected {
    Err(HostErrno(code)) => failAndClose(
      file: next,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "fstat failed with errno " + int.toString(of: code),
      ),
      operation: operation,
      subject: subject,
    ),
    Ok(FileStatus(regular, size)) => if (regular == DifferentFileKind) {
      produce failAndClose(
        file: next,
        error: SystemError(
          kind: Unsupported,
          operation: operation,
          subject: Some(subject),
          code: None,
          message: "bounded whole-file reads require a regular file",
        ),
        operation: operation,
        subject: subject,
      )
    } else if (size < 0 || size > maximumBytes) {
      produce failAndClose(
        file: next,
        error: SystemError(
          kind: ResourceLimit,
          operation: operation,
          subject: Some(subject),
          code: None,
          message: "file exceeds maximumBytes",
        ),
        operation: operation,
        subject: subject,
      )
    } else {
      produce readWholeFileChunks(
        file: next,
        remaining: maximumBytes,
        expectedRemaining: size,
        reversedChunks: [],
        operation: operation,
        subject: subject,
      )
    },
  }
}

function readingFile(descriptor: RawDescriptor): =ReadFile {
  return Reading(descriptor: descriptor)
}

function writingFile(descriptor: RawDescriptor): =WriteFile {
  return Writing(descriptor: descriptor)
}

function readWholeFileChunks(
  file: =ReadFile,
  remaining: Int,
  expectedRemaining: Int,
  reversedChunks: List<Bytes>,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  // Once the declared allowance is exhausted, one proof byte distinguishes
  // EOF from concurrent growth without ever retaining more than maximumBytes.
  let requested = if (remaining == 0) {
    produce 1
  } else if (expectedRemaining > 0) {
    produce if (expectedRemaining > 1048576 && remaining > 1048576) {
      produce 1048576
    } else if (expectedRemaining < remaining) {
      produce expectedRemaining
    } else {
      produce remaining
    }
  } else {
    // This is either the EOF proof after consuming the stat size or the first
    // read of a file that was empty at fstat time.
    produce 1
  }
  return match read(file: file, maximumBytes: requested) {
    ReadEnd(=next) => finishRead(
      file: next,
      reversedChunks: reversedChunks,
      operation: operation,
      subject: subject,
    ),
    ReadFailed(=next, error) => failAndClose(
      file: next,
      error: contextualError(
        error: error,
        operation: operation,
        subject: subject,
        message: error.message,
      ),
      operation: operation,
      subject: subject,
    ),
    ReadChunk(=next, chunk) => {
      let length = bytes.length(of: chunk)
      produce if (remaining == 0) {
        produce failAndClose(
          file: next,
          error: SystemError(
            kind: ResourceLimit,
            operation: operation,
            subject: Some(subject),
            code: None,
            message: "file grew beyond maximumBytes while reading",
          ),
          operation: operation,
          subject: subject,
        )
      } else if (length <= 0 || length > requested || length > remaining) {
        produce failAndClose(
          file: next,
          error: SystemError(
            kind: Other,
            operation: operation,
            subject: Some(subject),
            code: None,
            message: "host read returned an invalid byte count",
          ),
          operation: operation,
          subject: subject,
        )
      } else {
        let nextRemaining = exactSub(left: remaining, right: length)
        produce readWholeFileChunks(
          file: next,
          remaining: nextRemaining,
          expectedRemaining: nextExpectedRead(
            expectedRemaining: expectedRemaining,
            bytesRead: length,
            remaining: nextRemaining,
          ),
          reversedChunks: list.prepend(item: chunk, onto: reversedChunks),
          operation: operation,
          subject: subject,
        )
      }
    },
  }
}

function nextExpectedRead(
  expectedRemaining: Int,
  bytesRead: Int,
  remaining: Int,
): Int {
  if (expectedRemaining > bytesRead) {
    return exactSub(left: expectedRemaining, right: bytesRead)
  }
  // A successful one-byte proof observed concurrent growth. Subsequent reads
  // use bounded chunks instead of one syscall per byte.
  return if (expectedRemaining == 0 && remaining > 1048576) {
    produce 1048576
  } else if (expectedRemaining == 0) {
    produce remaining
  } else {
    produce 0
  }
}

function finishRead(
  file: =ReadFile,
  reversedChunks: List<Bytes>,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  return match close(file: file) {
    Ok(_) => Ok(bytes.concatAll(chunks: list.reverse(of: reversedChunks))),
    Err(error) => Err(contextualError(
      error: error,
      operation: operation,
      subject: subject,
      message: "file read succeeded but close failed: " + error.message,
    )),
  }
}

function failAndClose(
  file: =ReadFile,
  error: SystemError,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  return match close(file: file) {
    Ok(_) => Err(error),
    Err(closeError) => Err(contextualError(
      error: error,
      operation: operation,
      subject: subject,
      message: error.message + "; close failed: " + closeError.message,
    )),
  }
}

function contextualError(
  error: SystemError,
  operation: String,
  subject: String,
  message: String,
): SystemError {
  return SystemError(
    kind: error.kind,
    operation: operation,
    subject: Some(subject),
    code: error.code,
    message: message,
  )
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("fs bounded-read subtraction invariant"),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("fs write progress invariant"),
  }
}

function writeRemaining(
  file: =WriteFile,
  contents: Bytes,
  bytesWritten: Int,
): =WriteStep {
  let length = bytes.length(of: contents)
  if (length == 0) {
    return WriteComplete(file: file, bytesWritten: bytesWritten)
  }
  let Writing(descriptor) = file
  let result = hostWrite(
    descriptor: descriptor,
    contents: *contents,
    length: HostSize(value: length),
  )
  let code = hostErrno.value
  let count = result.value
  let =next = writingFile(descriptor: descriptor)
  return if (count < 0) {
    produce if (code == errnoInterrupted.value) {
      produce writeRemaining(
        file: next,
        contents: contents,
        bytesWritten: bytesWritten,
      )
    } else {
      produce WriteFailed(
        file: next,
        bytesWritten: bytesWritten,
        error: system.fromHostErrno(
          operation: "fs.write",
          subject: None,
          code: code,
          message: "write failed with errno " + int.toString(of: code),
        ),
      )
    }
  } else if (count <= 0 || count > length) {
      produce WriteFailed(
        file: next,
        bytesWritten: bytesWritten,
        error: SystemError(
          kind: Other,
          operation: "fs.write",
          subject: None,
          code: None,
          message: "host write returned an invalid byte count",
        ),
      )
  } else {
    let total = exactAdd(left: bytesWritten, right: count)
    produce if (count == length) {
      produce WriteComplete(file: next, bytesWritten: total)
    } else {
      produce writeRemaining(
        file: next,
        contents: bytes.slice(of: contents, from: count, to: length),
        bytesWritten: total,
      )
    }
  }
}

function closeDescriptor(descriptor: RawDescriptor): Result<Closed, SystemError> {
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Ok(Closed),
    Err(HostErrno(code)) => Err(system.fromHostErrno(
      operation: "fs.close",
      subject: None,
      code: code,
      message: "close failed with errno " + int.toString(of: code),
    )),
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

function hostSynchronize(descriptor: RawDescriptor): Result<Int, HostErrno> {
  let status = hostSynchronizeStatus(descriptor: descriptor).value
  let code = hostErrno.value
  return if (status == 0) {
    produce Ok(status)
  } else {
    produce Err(HostErrno(code: code))
  }
}

/// Write raw bytes, replacing the file.
export function writeBytes(path: Path, contents: Bytes): Result<Written, SystemError> {
  let operation = "fs.writeBytes"
  let subject = pathSubject(path: path)
  return match createWrite(path: path) {
    Err(error) => Err(contextualError(
      error: error,
      operation: operation,
      subject: subject,
      message: error.message,
    )),
    Ok(=file) => match write(file: file, contents: contents) {
      WriteComplete(=next, bytesWritten: _) => match close(file: next) {
        Err(error) => Err(contextualError(
          error: error,
          operation: operation,
          subject: subject,
          message: "file write succeeded but close failed: " + error.message,
        )),
        Ok(_) => Ok(Written),
      },
      WriteFailed(=next, bytesWritten: _, error) => {
        let contextual = contextualError(
          error: error,
          operation: operation,
          subject: subject,
          message: error.message,
        )
        produce match close(file: next) {
          Err(closeError) => Err(contextualError(
            error: contextual,
            operation: operation,
            subject: subject,
            message: contextual.message + "; close failed: " + closeError.message,
          )),
          Ok(_) => Err(contextual),
        }
      },
    },
  }
}

/// Probe a path without conflating absence with permission or I/O failures.
export function presence(path: Path): Result<Presence, SystemError> {
  return match openRead(path: path) {
    Err(error) => match error.kind {
      NotFound => Ok(Missing),
      _ => Err(error),
    },
    Ok(=file) => match close(file: file) {
      Err(error) => Err(error),
      Ok(_) => Ok(Present),
    },
  }
}

function pathSubject(path: Path): String {
  return hostPath.display(path: path)
}

/// Open an existing file for sequential reads.
export function openRead(path: Path): Result<=ReadFile, SystemError> {
  let subject = pathSubject(path: path)
  return match hostOpenRead(path: subject) {
    Ok(descriptor) => Ok(readingFile(descriptor: descriptor)),
    Err(HostErrno(code)) => Err(openError(
      operation: "fs.openRead",
      subject: subject,
      code: code,
    )),
  }
}

/// Create or truncate a file for sequential writes.
export function createWrite(path: Path): Result<=WriteFile, SystemError> {
  let subject = pathSubject(path: path)
  return match hostCreateWrite(path: subject) {
    Ok(descriptor) => Ok(writingFile(descriptor: descriptor)),
    Err(HostErrno(code)) => Err(openError(
      operation: "fs.createWrite",
      subject: subject,
      code: code,
    )),
  }
}

/// Create or open a file and position writes at its end.
export function appendWrite(path: Path): Result<=WriteFile, SystemError> {
  let subject = pathSubject(path: path)
  return match hostAppendWrite(path: subject) {
    Ok(descriptor) => Ok(writingFile(descriptor: descriptor)),
    Err(HostErrno(code)) => Err(openError(
      operation: "fs.appendWrite",
      subject: subject,
      code: code,
    )),
  }
}

function openError(operation: String, subject: String, code: Int): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: Some(subject),
    code: code,
    message: "open failed with errno " + int.toString(of: code),
  )
}

/// Read at most `maximumBytes` (1 through 64 MiB). Ownership is threaded
/// through every result variant, so EOF and errors cannot leak the handle.
export function read(file: =ReadFile, maximumBytes: Int): =ReadStep {
  if (maximumBytes <= 0 || maximumBytes > 67108864) {
    return ReadFailed(
      file: file,
      error: SystemError(
        kind: InvalidInput,
        operation: "fs.read",
        subject: None,
        code: Some(errnoInvalidArgument.value),
        message: "maximumBytes must be between 1 and 67108864",
      ),
    )
  }
  let Reading(descriptor) = file
  return match allocateReadBuffer(capacity: maximumBytes) {
    BufferAllocationFailed(code) => ReadFailed(
      file: readingFile(descriptor: descriptor),
      error: system.fromHostErrno(
        operation: "fs.read",
        subject: None,
        code: code,
        message: "out of memory allocating read buffer",
      ),
    ),
    BufferAllocated(=buffer) => readIntoBuffer(
      descriptor: descriptor,
      buffer: buffer,
      maximumBytes: maximumBytes,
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
    PresentStorage(=present) => BufferAllocated(
      buffer: ReadBuffer(
        storage: present,
        reservation: reservation,
        capacity: capacity,
      ),
    ),
  }
}

function bufferAllocationSize(capacity: Int): Int {
  return exactAdd(left: capacity, right: 1)
}

/// Freeze the initialized prefix and transfer the malloc allocation to
/// immutable `Bytes`. The consumed linear wrapper makes a later `free`
/// unrepresentable on the success path.
function freezeReadBuffer(
  buffer: =ReadBuffer,
  initializedBytes: Int,
): Bytes {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  if (initializedBytes < 0 || initializedBytes > capacity) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("fs read initialized bytes exceed buffer capacity")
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
  maximumBytes: Int,
): =ReadStep {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  let hostResult = hostRead(
    descriptor: descriptor,
    destination: *storage,
    capacity: HostSize(value: capacity),
  )
  let readErrno = hostErrno.value
  let initializedBytes = hostResult.value
  if (initializedBytes < 0) {
    if (readErrno == errnoInterrupted.value) {
      return readIntoBuffer(
        descriptor: descriptor,
        buffer: ReadBuffer(
          storage: storage,
          reservation: reservation,
          capacity: capacity,
        ),
        maximumBytes: maximumBytes,
      )
    } else {
      hostRelease(storage: storage)
      managedStorage.release(reservation: reservation)
      return ReadFailed(
        file: readingFile(descriptor: descriptor),
        error: system.fromHostErrno(
          operation: "fs.read",
          subject: None,
          code: readErrno,
          message: "read failed with errno " + int.toString(of: readErrno),
        ),
      )
    }
  } else if (initializedBytes == 0) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return ReadEnd(file: readingFile(descriptor: descriptor))
  } else {
    let contents = freezeReadBuffer(
      buffer: ReadBuffer(
        storage: storage,
        reservation: reservation,
        capacity: capacity,
      ),
      initializedBytes: initializedBytes,
    )
    return ReadChunk(
      file: readingFile(descriptor: descriptor),
      bytes: contents,
    )
  }
}

/// Write all of `contents` unless the host reports an error. Partial progress
/// is explicit and the write capability is returned in either case.
export function write(file: =WriteFile, contents: Bytes): =WriteStep {
  return writeRemaining(file: file, contents: contents, bytesWritten: 0)
}

/// Close either a read or write capability, consuming it exactly once.
export function close(file: =File): Result<Closed, SystemError> {
  return match file {
    Reading(descriptor) => closeDescriptor(descriptor: descriptor),
    Writing(descriptor) => closeDescriptor(descriptor: descriptor),
  }
}

/// Read a regular file relative to `root` without following symlinks in any
/// path component. The host traverses with descriptor-relative opens, so a
/// rename cannot turn source validation into a time-of-check/time-of-use
/// escape. `relative` must be non-empty, relative, and contain no `.`/`..`.
export function readBytesBeneath(
  root: Path,
  relative: Path,
  maximumBytes: Int,
): Result<Bytes, SystemError> {
  let operation = "fs.readBytesBeneath"
  let subject = pathSubject(path: relative)
  if (maximumBytes < 0 || maximumBytes > 67108864) {
    return Err(invalidRelative(
      operation: operation,
      subject: subject,
      message: "maximumBytes must be between 0 and 67108864",
    ))
  }
  let segments = try relativeSegments(relative: relative, operation: operation)
  return match openBeneath(
    root: root,
    segments: segments,
    operation: operation,
    subject: subject,
  ) {
    Err(error) => Err(error),
    Ok(descriptor) => inspectWholeFile(
      file: Reading(descriptor: descriptor),
      maximumBytes: maximumBytes,
      operation: operation,
      subject: subject,
    ),
  }
}

/// Read at most `maximumBytes` from `offset` in a regular workspace-relative
/// file without following symlinks. Unlike a whole-file read, the file itself
/// may be larger than the 64 MiB per-operation memory bound.
export function readBytesRangeBeneath(
  root: Path,
  relative: Path,
  offset: Int,
  maximumBytes: Int,
): Result<Bytes, SystemError> {
  let operation = "fs.readBytesRangeBeneath"
  let subject = pathSubject(path: relative)
  if (offset < 0) {
    return Err(invalidRelative(
      operation: operation,
      subject: subject,
      message: "offset must not be negative",
    ))
  }
  if (maximumBytes < 0 || maximumBytes > 67108864) {
    return Err(invalidRelative(
      operation: operation,
      subject: subject,
      message: "maximumBytes must be between 0 and 67108864",
    ))
  }
  let segments = try relativeSegments(relative: relative, operation: operation)
  return match openBeneath(
    root: root,
    segments: segments,
    operation: operation,
    subject: subject,
  ) {
    Err(error) => Err(error),
    Ok(descriptor) => inspectRangeFile(
      descriptor: descriptor,
      offset: offset,
      maximumBytes: maximumBytes,
      operation: operation,
      subject: subject,
    ),
  }
}

function relativeSegments(
  relative: Path,
  operation: String,
): Result<List<String>, SystemError> {
  let subject = pathSubject(path: relative)
  let source = bytes.fromUtf8(of: subject)
  let length = bytes.length(of: source)
  if (length == 0
    || readPathByte(source: source, at: 0) == 47
    || readPathByte(source: source, at: exactSub(left: length, right: 1)) == 47) {
    return Err(invalidRelative(
      operation: operation,
      subject: subject,
      message: "relative path must be non-empty and relative",
    ))
  }
  return collectSegments(
    source: source,
    start: 0,
    at: 0,
    length: length,
    reversed: [],
    operation: operation,
    subject: subject,
  )
}

function collectSegments(
  source: Bytes,
  start: Int,
  at: Int,
  length: Int,
  reversed: List<String>,
  operation: String,
  subject: String,
): Result<List<String>, SystemError> {
  if (at == length || readPathByte(source: source, at: at) == 47) {
    let segment = try pathSegment(
      source: source,
      from: start,
      to: at,
      operation: operation,
      subject: subject,
    )
    let nextReversed = list.prepend(item: segment, onto: reversed)
    if (at == length) {
      return Ok(list.reverse(of: nextReversed))
    }
    let next = exactAdd(left: at, right: 1)
    return collectSegments(
      source: source,
      start: next,
      at: next,
      length: length,
      reversed: nextReversed,
      operation: operation,
      subject: subject,
    )
  }
  return collectSegments(
    source: source,
    start: start,
    at: exactAdd(left: at, right: 1),
    length: length,
    reversed: reversed,
    operation: operation,
    subject: subject,
  )
}

function pathSegment(
  source: Bytes,
  from: Int,
  to: Int,
  operation: String,
  subject: String,
): Result<String, SystemError> {
  let segment = match bytes.toUtf8(of: bytes.slice(of: source, from: from, to: to)) {
    Some(value) => value,
    None => panic("Path String must remain valid UTF-8 when split at ASCII slash"),
  }
  return if (segment == "" || segment == "." || segment == "..") {
    produce Err(invalidRelative(
      operation: operation,
      subject: subject,
      message: "relative path contains an invalid component",
    ))
  } else {
    produce Ok(segment)
  }
}

function readPathByte(source: Bytes, at: Int): Int {
  return match bytes.readU8(of: source, at: at) {
    Ok(value) => value,
    Err(_) => panic("path byte offset invariant"),
  }
}

function invalidRelative(
  operation: String,
  subject: String,
  message: String,
): SystemError {
  return SystemError(
    kind: InvalidInput,
    operation: operation,
    subject: Some(subject),
    code: Some(errnoInvalidArgument.value),
    message: message,
  )
}

function openBeneath(
  root: Path,
  segments: List<String>,
  operation: String,
  subject: String,
): Result<RawDescriptor, SystemError> {
  let rootSubject = pathSubject(path: root)
  return match hostOpenDirectory(path: rootSubject) {
    Err(HostErrno(code)) => Err(system.fromHostErrno(
      operation: operation,
      subject: Some(rootSubject),
      code: code,
      message: "open root directory failed with errno " + int.toString(of: code),
    )),
    Ok(descriptor) => traverseBeneath(
      directory: descriptor,
      segments: segments,
      operation: operation,
      subject: subject,
    ),
  }
}

function traverseBeneath(
  directory: RawDescriptor,
  segments: List<String>,
  operation: String,
  subject: String,
): Result<RawDescriptor, SystemError> {
  return match segments {
    [] => closeTraversalFailure(
      descriptor: directory,
      error: invalidRelative(
        operation: operation,
        subject: subject,
        message: "relative path must contain a file name",
      ),
    ),
    [name] => finishTraversalOpen(
      directory: directory,
      opened: hostOpenFileAt(directory: directory, name: name),
      operation: operation,
      subject: subject,
    ),
    [name, ...rest] => match hostOpenDirectoryAt(
      directory: directory,
      name: name,
    ) {
      Err(HostErrno(code)) => closeTraversalFailure(
        descriptor: directory,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "open path component failed with errno " + int.toString(of: code),
        ),
      ),
      Ok(next) => match hostClose(descriptor: directory) {
        Ok(_) => traverseBeneath(
          directory: next,
          segments: rest,
          operation: operation,
          subject: subject,
        ),
        Err(HostErrno(code)) => closeTraversalFailure(
          descriptor: next,
          error: system.fromHostErrno(
            operation: operation,
            subject: Some(subject),
            code: code,
            message: "close traversed directory failed with errno " + int.toString(of: code),
          ),
        ),
      },
    },
  }
}

function finishTraversalOpen(
  directory: RawDescriptor,
  opened: Result<RawDescriptor, HostErrno>,
  operation: String,
  subject: String,
): Result<RawDescriptor, SystemError> {
  return match opened {
    Err(HostErrno(code)) => closeTraversalFailure(
      descriptor: directory,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "open file beneath root failed with errno " + int.toString(of: code),
      ),
    ),
    Ok(file) => match hostClose(descriptor: directory) {
      Ok(_) => Ok(file),
      Err(HostErrno(code)) => closeTraversalFailure(
        descriptor: file,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "close parent directory failed with errno " + int.toString(of: code),
        ),
      ),
    },
  }
}

function closeTraversalFailure(
  descriptor: RawDescriptor,
  error: SystemError,
): Result<RawDescriptor, SystemError> {
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Err(error),
    Err(HostErrno(code)) => Err(SystemError(
      kind: error.kind,
      operation: error.operation,
      subject: error.subject,
      code: error.code,
      message: error.message + "; close failed with errno " + int.toString(of: code),
    )),
  }
}

function inspectRangeFile(
  descriptor: RawDescriptor,
  offset: Int,
  maximumBytes: Int,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  let inspected = inspectFile(descriptor: descriptor)
  return match inspected {
    Err(HostErrno(code)) => closeRangeFailure(
      descriptor: descriptor,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "fstat failed with errno " + int.toString(of: code),
      ),
    ),
    Ok(FileStatus(regular, _)) => if (regular == DifferentFileKind) {
      produce closeRangeFailure(
        descriptor: descriptor,
        error: SystemError(
          kind: Unsupported,
          operation: operation,
          subject: Some(subject),
          code: None,
          message: "bounded range reads require a regular file",
        ),
      )
    } else {
      produce readRangeChunks(
        descriptor: descriptor,
        offset: offset,
        remaining: maximumBytes,
        reversedChunks: [],
        operation: operation,
        subject: subject,
      )
    },
  }
}

function readRangeChunks(
  descriptor: RawDescriptor,
  offset: Int,
  remaining: Int,
  reversedChunks: List<Bytes>,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  if (remaining == 0) {
    return finishRangeRead(
      descriptor: descriptor,
      reversedChunks: reversedChunks,
      operation: operation,
      subject: subject,
    )
  }
  let requested = if (remaining > 1048576) { produce 1048576 } else { produce remaining }
  return match allocateReadBuffer(capacity: requested) {
    BufferAllocationFailed(code) => closeRangeFailure(
      descriptor: descriptor,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "out of memory reading file range",
      ),
    ),
    BufferAllocated(=buffer) => readRangeIntoBuffer(
      descriptor: descriptor,
      buffer: buffer,
      offset: offset,
      remaining: remaining,
      reversedChunks: reversedChunks,
      operation: operation,
      subject: subject,
    ),
  }
}

function readRangeIntoBuffer(
  descriptor: RawDescriptor,
  buffer: =ReadBuffer,
  offset: Int,
  remaining: Int,
  reversedChunks: List<Bytes>,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  let result = hostReadAt(
    descriptor: descriptor,
    destination: *storage,
    capacity: HostSize(value: capacity),
    offset: HostOffset(value: offset),
  )
  let code = hostErrno.value
  let count = result.value
  if (count < 0) {
    if (code == errnoInterrupted.value) {
      return readRangeIntoBuffer(
        descriptor: descriptor,
        buffer: ReadBuffer(
          storage: storage,
          reservation: reservation,
          capacity: capacity,
        ),
        offset: offset,
        remaining: remaining,
        reversedChunks: reversedChunks,
        operation: operation,
        subject: subject,
      )
    }
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return closeRangeFailure(
      descriptor: descriptor,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "pread failed with errno " + int.toString(of: code),
      ),
    )
  }
  if (count == 0) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return finishRangeRead(
      descriptor: descriptor,
      reversedChunks: reversedChunks,
      operation: operation,
      subject: subject,
    )
  }
  let contents = freezeReadBuffer(
    buffer: ReadBuffer(
      storage: storage,
      reservation: reservation,
      capacity: capacity,
    ),
    initializedBytes: count,
  )
  return readRangeChunks(
    descriptor: descriptor,
    offset: exactAdd(left: offset, right: count),
    remaining: exactSub(left: remaining, right: count),
    reversedChunks: list.prepend(item: contents, onto: reversedChunks),
    operation: operation,
    subject: subject,
  )
}

function finishRangeRead(
  descriptor: RawDescriptor,
  reversedChunks: List<Bytes>,
  operation: String,
  subject: String,
): Result<Bytes, SystemError> {
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Ok(bytes.concatAll(chunks: list.reverse(of: reversedChunks))),
    Err(HostErrno(code)) => Err(system.fromHostErrno(
      operation: operation,
      subject: Some(subject),
      code: code,
      message: "close file range failed with errno " + int.toString(of: code),
    )),
  }
}

function closeRangeFailure(
  descriptor: RawDescriptor,
  error: SystemError,
): Result<Bytes, SystemError> {
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Err(error),
    Err(HostErrno(code)) => Err(SystemError(
      kind: error.kind,
      operation: error.operation,
      subject: error.subject,
      code: error.code,
      message: error.message + "; close failed with errno " + int.toString(of: code),
    )),
  }
}

/// Atomically replace a regular file relative to `root` without following
/// symlinks in any parent component. The host writes a uniquely named file in
/// the destination directory, flushes it, and renames it into place, so a
/// failed write cannot leave a partially updated destination. `relative` must
/// be non-empty, relative, and contain no `.`/`..`; contents are limited to
/// 64 MiB. Existing non-regular destinations are rejected.
export function writeBytesBeneath(
  root: Path,
  relative: Path,
  contents: Bytes,
): Result<Written, SystemError> {
  let operation = "fs.writeBytesBeneath"
  let subject = pathSubject(path: relative)
  if (bytes.length(of: contents) > 67108864) {
    return Err(SystemError(
      kind: ResourceLimit,
      operation: operation,
      subject: Some(subject),
      code: None,
      message: "contents exceed the 67108864 byte limit",
    ))
  }
  let segments = try relativeSegments(relative: relative, operation: operation)
  return match openParentBeneath(
    root: root,
    segments: segments,
    operation: operation,
    subject: subject,
  ) {
    Err(error) => Err(error),
    Ok(=parentFile) => inspectWriteDestination(
      parentFile: parentFile,
      contents: contents,
      operation: operation,
      subject: subject,
    ),
  }
}

function openParentBeneath(
  root: Path,
  segments: List<String>,
  operation: String,
  subject: String,
): Result<=ParentFile, SystemError> {
  let rootSubject = pathSubject(path: root)
  return match hostOpenDirectory(path: rootSubject) {
    Err(HostErrno(code)) => Err(system.fromHostErrno(
      operation: operation,
      subject: Some(rootSubject),
      code: code,
      message: "open root directory failed with errno " + int.toString(of: code),
    )),
    Ok(directory) => traverseToParent(
      directory: directory,
      segments: segments,
      operation: operation,
      subject: subject,
    ),
  }
}

function traverseToParent(
  directory: RawDescriptor,
  segments: List<String>,
  operation: String,
  subject: String,
): Result<=ParentFile, SystemError> {
  return match segments {
    [] => closeParentFileFailure(
      directory: directory,
      error: invalidRelative(
        operation: operation,
        subject: subject,
        message: "relative path must contain a file name",
      ),
    ),
    [name] => Ok(ParentFile(directory: directory, name: name)),
    [name, ...rest] => match hostOpenDirectoryAt(
      directory: directory,
      name: name,
    ) {
      Err(HostErrno(code)) => closeParentFileFailure(
        directory: directory,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "open path component failed with errno " + int.toString(of: code),
        ),
      ),
      Ok(next) => match hostClose(descriptor: directory) {
        Ok(_) => traverseToParent(
          directory: next,
          segments: rest,
          operation: operation,
          subject: subject,
        ),
        Err(HostErrno(code)) => closeParentFileFailure(
          directory: next,
          error: system.fromHostErrno(
            operation: operation,
            subject: Some(subject),
            code: code,
            message: "close traversed directory failed with errno " + int.toString(of: code),
          ),
        ),
      },
    },
  }
}

function closeParentFileFailure(
  directory: RawDescriptor,
  error: SystemError,
): Result<=ParentFile, SystemError> {
  return match hostClose(descriptor: directory) {
    Ok(_) => Err(error),
    Err(HostErrno(code)) => Err(appendDirectoryCleanupFailure(
      error: error,
      action: "close parent directory",
      code: code,
    )),
  }
}

function inspectWriteDestination(
  parentFile: =ParentFile,
  contents: Bytes,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  let ParentFile(directory: directory, name: name) = parentFile
  return match hostInspectFileAt(directory: directory, name: name) {
    Err(HostErrno(code)) => if (code == errnoNotFound.value) {
      produce prepareTemporaryWrite(
        directory: directory,
        finalName: name,
        contents: contents,
        mode: None,
        operation: operation,
        subject: subject,
      )
    } else {
      produce failParentWrite(
        directory: directory,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "inspect destination failed with errno " + int.toString(of: code),
        ),
      )
    },
    Ok(DestinationStatus(regular, mode)) => if (regular == DifferentFileKind) {
      produce failParentWrite(
        directory: directory,
        error: SystemError(
          kind: Unsupported,
          operation: operation,
          subject: Some(subject),
          code: None,
          message: "destination exists and is not a regular file",
        ),
      )
    } else {
      produce prepareTemporaryWrite(
        directory: directory,
        finalName: name,
        contents: contents,
        mode: Some(mode),
        operation: operation,
        subject: subject,
      )
    },
  }
}

function prepareTemporaryWrite(
  directory: RawDescriptor,
  finalName: String,
  contents: Bytes,
  mode: Option<Int>,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  return match createTemporary(
    directory: directory,
    attempt: 0,
    processId: hostProcessId().value,
    operation: operation,
    subject: subject,
  ) {
    Err(error) => Err(error),
    Ok(=temporary) => configureTemporary(
      temporary: temporary,
      finalName: finalName,
      contents: contents,
      mode: mode,
      operation: operation,
      subject: subject,
    ),
  }
}

function createTemporary(
  directory: RawDescriptor,
  attempt: Int,
  processId: Int,
  operation: String,
  subject: String,
): Result<=TemporaryFile, SystemError> {
  if (attempt >= 128) {
    return closeTemporaryCreationFailure(
      directory: directory,
      error: SystemError(
        kind: ResourceLimit,
        operation: operation,
        subject: Some(subject),
        code: None,
        message: "could not allocate a unique temporary file",
      ),
    )
  }
  let name = ".uno-write-" + int.toString(of: processId) + "-"
    + int.toString(of: attempt)
  return match hostCreateFileAt(directory: directory, name: name) {
    Ok(descriptor) => Ok(TemporaryFile(
      parent: directory,
      descriptor: descriptor,
      name: name,
    )),
    Err(HostErrno(code)) => if (code == errnoExists.value) {
      produce createTemporary(
        directory: directory,
        attempt: exactAdd(left: attempt, right: 1),
        processId: processId,
        operation: operation,
        subject: subject,
      )
    } else {
      produce closeTemporaryCreationFailure(
        directory: directory,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "create temporary file failed with errno " + int.toString(of: code),
        ),
      )
    },
  }
}

function closeTemporaryCreationFailure(
  directory: RawDescriptor,
  error: SystemError,
): Result<=TemporaryFile, SystemError> {
  return match hostClose(descriptor: directory) {
    Ok(_) => Err(error),
    Err(HostErrno(code)) => Err(appendDirectoryCleanupFailure(
      error: error,
      action: "close parent directory",
      code: code,
    )),
  }
}

function configureTemporary(
  temporary: =TemporaryFile,
  finalName: String,
  contents: Bytes,
  mode: Option<Int>,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  let TemporaryFile(
    parent: directory,
    descriptor: descriptor,
    name: temporaryName,
  ) = temporary
  return match mode {
    None => writeTemporary(
      directory: directory,
      descriptor: descriptor,
      temporaryName: temporaryName,
      finalName: finalName,
      contents: contents,
      operation: operation,
      subject: subject,
    ),
    Some(value) => match hostChangeMode(
      descriptor: descriptor,
      mode: HostMode(value: value),
    ) {
      Err(HostErrno(code)) => cleanupOpenTemporary(
        directory: directory,
        descriptor: descriptor,
        temporaryName: temporaryName,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "preserve destination mode failed with errno " + int.toString(of: code),
        ),
      ),
      Ok(_) => writeTemporary(
        directory: directory,
        descriptor: descriptor,
        temporaryName: temporaryName,
        finalName: finalName,
        contents: contents,
        operation: operation,
        subject: subject,
      ),
    },
  }
}

function writeTemporary(
  directory: RawDescriptor,
  descriptor: RawDescriptor,
  temporaryName: String,
  finalName: String,
  contents: Bytes,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  return match write(file: Writing(descriptor: descriptor), contents: contents) {
    WriteFailed(=file, bytesWritten: _, error) => {
      let Writing(next) = file
      produce cleanupOpenTemporary(
        directory: directory,
        descriptor: next,
        temporaryName: temporaryName,
        error: contextualError(
          error: error,
          operation: operation,
          subject: subject,
          message: error.message,
        ),
      )
    },
    WriteComplete(=file, bytesWritten: _) => {
      let Writing(next) = file
      produce synchronizeTemporary(
        directory: directory,
        descriptor: next,
        temporaryName: temporaryName,
        finalName: finalName,
        operation: operation,
        subject: subject,
      )
    },
  }
}

function synchronizeTemporary(
  directory: RawDescriptor,
  descriptor: RawDescriptor,
  temporaryName: String,
  finalName: String,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  return match hostSynchronize(descriptor: descriptor) {
    Err(HostErrno(code)) => cleanupOpenTemporary(
      directory: directory,
      descriptor: descriptor,
      temporaryName: temporaryName,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "synchronize temporary file failed with errno " + int.toString(of: code),
      ),
    ),
    Ok(_) => match hostClose(descriptor: descriptor) {
      Err(HostErrno(code)) => cleanupClosedTemporary(
        directory: directory,
        temporaryName: temporaryName,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "close temporary file failed with errno " + int.toString(of: code),
        ),
      ),
      Ok(_) => renameTemporary(
        directory: directory,
        temporaryName: temporaryName,
        finalName: finalName,
        operation: operation,
        subject: subject,
      ),
    },
  }
}

function renameTemporary(
  directory: RawDescriptor,
  temporaryName: String,
  finalName: String,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  return match hostRenameWithin(
    directory: directory,
    from: temporaryName,
    to: finalName,
  ) {
    Err(HostErrno(code)) => cleanupClosedTemporary(
      directory: directory,
      temporaryName: temporaryName,
      error: system.fromHostErrno(
        operation: operation,
        subject: Some(subject),
        code: code,
        message: "rename temporary file failed with errno " + int.toString(of: code),
      ),
    ),
    Ok(_) => match hostSynchronize(descriptor: directory) {
      Err(HostErrno(code)) => failParentWrite(
        directory: directory,
        error: system.fromHostErrno(
          operation: operation,
          subject: Some(subject),
          code: code,
          message: "synchronize parent directory failed with errno " + int.toString(of: code),
        ),
      ),
      Ok(_) => closeDirectorySuccess(
        descriptor: directory,
        operation: operation,
        subject: subject,
      ),
    },
  }
}

function cleanupOpenTemporary(
  directory: RawDescriptor,
  descriptor: RawDescriptor,
  temporaryName: String,
  error: SystemError,
): Result<Written, SystemError> {
  let afterClose = match hostClose(descriptor: descriptor) {
    Ok(_) => error,
    Err(HostErrno(code)) => appendDirectoryCleanupFailure(
      error: error,
      action: "close temporary file",
      code: code,
    ),
  }
  return cleanupClosedTemporary(
    directory: directory,
    temporaryName: temporaryName,
    error: afterClose,
  )
}

function cleanupClosedTemporary(
  directory: RawDescriptor,
  temporaryName: String,
  error: SystemError,
): Result<Written, SystemError> {
  let afterRemove = match hostRemoveFileAt(
    directory: directory,
    name: temporaryName,
  ) {
    Ok(_) => error,
    Err(HostErrno(code)) => appendDirectoryCleanupFailure(
      error: error,
      action: "remove temporary file",
      code: code,
    ),
  }
  return failParentWrite(directory: directory, error: afterRemove)
}

function failParentWrite(
  directory: RawDescriptor,
  error: SystemError,
): Result<Written, SystemError> {
  return match hostClose(descriptor: directory) {
    Ok(_) => Err(error),
    Err(HostErrno(code)) => Err(appendDirectoryCleanupFailure(
      error: error,
      action: "close parent directory",
      code: code,
    )),
  }
}

/// Create one owner-only directory directly beneath an already trusted root.
/// The child must be a single relative component and creation is exclusive;
/// an existing path is an error rather than an implicit reuse of old state.
export function createDirectoryBeneath(
  root: Path,
  relative: Path,
): Result<Written, SystemError> {
  let operation = "fs.createDirectoryBeneath"
  let rootSubject = pathSubject(path: root)
  let child = pathSubject(path: relative)
  let name = try directChild(name: child, operation: operation)
  return match hostOpenDirectory(path: rootSubject) {
    Err(HostErrno(code)) => Err(directoryHostError(
      operation: operation,
      subject: rootSubject,
      action: "open root directory",
      code: code,
    )),
    Ok(descriptor) => match hostCreateDirectoryAt(
      directory: descriptor,
      name: name,
    ) {
      Err(HostErrno(code)) => closeAfterDirectoryFailure(
        descriptor: descriptor,
        error: directoryHostError(
          operation: operation,
          subject: child,
          action: "create directory",
          code: code,
        ),
      ),
      Ok(_) => match hostSynchronize(descriptor: descriptor) {
        Err(HostErrno(code)) => {
          let synchronization = directoryHostError(
            operation: operation,
            subject: child,
            action: "synchronize parent directory",
            code: code,
          )
          let afterRollback = match hostRemoveDirectoryAt(
            directory: descriptor,
            name: name,
          ) {
            Ok(_) => synchronization,
            Err(HostErrno(rollbackCode)) => appendDirectoryCleanupFailure(
              error: synchronization,
              action: "rollback directory creation",
              code: rollbackCode,
            ),
          }
          produce closeAfterDirectoryFailure(
            descriptor: descriptor,
            error: afterRollback,
          )
        },
        Ok(_) => closeDirectorySuccess(
          descriptor: descriptor,
          operation: operation,
          subject: child,
        ),
      },
    },
  }
}

/// Remove an empty directory created directly beneath `root`, without
/// following symlinks. Non-empty directories fail explicitly.
export function removeEmptyDirectoryBeneath(
  root: Path,
  relative: Path,
): Result<Written, SystemError> {
  let operation = "fs.removeEmptyDirectoryBeneath"
  let rootSubject = pathSubject(path: root)
  let child = pathSubject(path: relative)
  let name = try directChild(name: child, operation: operation)
  return match hostOpenDirectory(path: rootSubject) {
    Err(HostErrno(code)) => Err(directoryHostError(
      operation: operation,
      subject: rootSubject,
      action: "open root directory",
      code: code,
    )),
    Ok(descriptor) => match hostInspectDirectoryAt(
      directory: descriptor,
      name: name,
    ) {
      Err(HostErrno(code)) => closeAfterDirectoryFailure(
        descriptor: descriptor,
        error: directoryHostError(
          operation: operation,
          subject: child,
          action: "inspect directory",
          code: code,
        ),
      ),
      Ok(DirectoryStatus(directory)) => if (directory == DifferentFileKind) {
        produce closeAfterDirectoryFailure(
          descriptor: descriptor,
          error: SystemError(
            kind: Unsupported,
            operation: operation,
            subject: Some(child),
            code: None,
            message: "target exists and is not a directory",
          ),
        )
      } else {
        produce match hostRemoveDirectoryAt(directory: descriptor, name: name) {
          Err(HostErrno(code)) => closeAfterDirectoryFailure(
            descriptor: descriptor,
            error: directoryHostError(
              operation: operation,
              subject: child,
              action: "remove directory",
              code: code,
            ),
          ),
          Ok(_) => match hostSynchronize(descriptor: descriptor) {
            Err(HostErrno(code)) => closeAfterDirectoryFailure(
              descriptor: descriptor,
              error: directoryHostError(
                operation: operation,
                subject: child,
                action: "synchronize parent directory",
                code: code,
              ),
            ),
            Ok(_) => closeDirectorySuccess(
              descriptor: descriptor,
              operation: operation,
              subject: child,
            ),
          },
        }
      },
    },
  }
}

function directChild(
  name: String,
  operation: String,
): Result<String, SystemError> {
  return if (name == ""
    || string.utf8ByteLength(of: name) > 255
    || string.contains(of: name, substring: "/")
    || name == "."
    || name == "..") {
    produce Err(SystemError(
      kind: InvalidInput,
      operation: operation,
      subject: Some(name),
      code: Some(errnoInvalidArgument.value),
      message: "directory name must be one non-dot relative component",
    ))
  } else {
    produce Ok(name)
  }
}

function directoryHostError(
  operation: String,
  subject: String,
  action: String,
  code: Int,
): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: Some(subject),
    code: code,
    message: action + " failed with errno " + int.toString(of: code),
  )
}

function appendDirectoryCleanupFailure(
  error: SystemError,
  action: String,
  code: Int,
): SystemError {
  return SystemError(
    kind: error.kind,
    operation: error.operation,
    subject: error.subject,
    code: error.code,
    message: error.message + "; " + action + " failed with errno "
      + int.toString(of: code),
  )
}

function closeAfterDirectoryFailure(
  descriptor: RawDescriptor,
  error: SystemError,
): Result<Written, SystemError> {
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Err(error),
    Err(HostErrno(code)) => Err(appendDirectoryCleanupFailure(
      error: error,
      action: "close parent directory",
      code: code,
    )),
  }
}

function closeDirectorySuccess(
  descriptor: RawDescriptor,
  operation: String,
  subject: String,
): Result<Written, SystemError> {
  return match hostClose(descriptor: descriptor) {
    Ok(_) => Ok(Written),
    Err(HostErrno(code)) => Err(directoryHostError(
      operation: operation,
      subject: subject,
      action: "close parent directory",
      code: code,
    )),
  }
}

/// Transfer an open read-only file into the generic byte-stream capability.
export function intoReadStream(file: =ReadFile): =ReadStream {
  let Reading(descriptor) = file
  return stream.fromReadDescriptor(descriptor: descriptor)
}

/// Transfer an open write-only file into the generic byte-stream capability.
export function intoWriteStream(file: =WriteFile): =WriteStream {
  let Writing(descriptor) = file
  return stream.fromWriteDescriptor(descriptor: descriptor)
}
