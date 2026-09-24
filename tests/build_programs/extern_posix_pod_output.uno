type FileStatus =
  | FileStatus(regular: Bool, size: Int)

type SwitchStatus =
  | SwitchStatus(enabled: Bool)

extern "./extern_posix_pod_output.h" for posix {
  function "uno_test_inspect_file" as inspectFile(descriptor: Int): Result<FileStatus, Int> where {
    return: "int"
    output: pod("struct uno_test_file_status", maximumBytes: 32) {
      size: "size"
      regular: "mode" using "UNO_TEST_IS_REGULAR"
    }
    failure: nonzero(errno)
  }
  function "uno_test_default_status" as inspectDefault(): Result<SwitchStatus, Int> where {
    return: "int"
    output: pod("struct uno_test_switch_status", maximumBytes: 8) {
      enabled: "enabled"
    }
    failure: nonzero(errno)
  }
}

export function main(): Int {
  return match inspectFile(descriptor: 40) {
    Err(_) => 1,
    Ok(FileStatus(true, 42)) => match inspectDefault() {
      Err(_) => 2,
      Ok(SwitchStatus(false)) => 3,
      Ok(SwitchStatus(true)) => match inspectFile(descriptor: -1) | Ok(_) => 4 | Err(_) => 0,
    },
    Ok(_) => 5,
  }
}
