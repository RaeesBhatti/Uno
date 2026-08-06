// A purpose-built linear collection can own any number of resources without
// permitting them to escape into a copyable generic container.
import { type =Reactor } from "posix:net"
type =File = File(descriptor: Int)

type =Files =
  | NoFiles
  | MoreFiles(file: =File, rest: =Files)

type =TaggedFiles<Tag> =
  | NoTaggedFiles
  | MoreTaggedFiles(tag: Tag, file: =File, rest: =TaggedFiles<Tag>)

function close(file: =File): Int {
  let File(descriptor) = file
  return descriptor
}

function keepReactor(reactor: =Reactor): =Reactor {
  return reactor
}

function keepReactorTagged<Tag>(reactor: =Reactor, tag: Tag): =Reactor {
  return if (inspect(tag) == "") { produce reactor } else { produce reactor }
}

function closeAll(files: =Files): Int {
  return match files {
    NoFiles => 0,
    MoreFiles(=file, =rest) => {
      let left = close(file: file)
      let right = closeAll(files: rest)
      produce match left + right | Ok(total) => total | Err(_) => 0
    },
  }
}

function closeTagged<Tag>(files: =TaggedFiles<Tag>): Int {
  return match files {
    NoTaggedFiles => 0,
    MoreTaggedFiles(_, =file, =rest) => {
      let left = close(file: file)
      let right = closeTagged(files: rest)
      produce match left + right | Ok(total) => total | Err(_) => 0
    },
  }
}

export function main(): Int {
  let =files = MoreFiles(
    file: File(descriptor: 1),
    rest: MoreFiles(file: File(descriptor: 2), rest: NoFiles),
  )
  let =tagged = MoreTaggedFiles(
    tag: "owned",
    file: File(descriptor: 3),
    rest: NoTaggedFiles,
  )
  return match closeAll(files: files) + closeTagged(files: tagged) {
    Ok(total) => total,
    Err(_) => 0,
  }
}
