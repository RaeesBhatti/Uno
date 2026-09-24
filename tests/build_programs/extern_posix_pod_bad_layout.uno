type Status =
  | Status(value: Int)

extern "./extern_posix_pod_bad_layout.h" for posix {
  function "uno_test_oversized" as inspectPod(descriptor: Int): Result<Status, Int> where {
    return: "int"
    output: pod("struct uno_test_oversized_status", maximumBytes: 8) {
      value: "value"
    }
    failure: nonzero(errno)
  }
}

export function main(): Int {
  return match inspectPod(descriptor: 0) | Ok(_) => 0 | Err(_) => 1
}
