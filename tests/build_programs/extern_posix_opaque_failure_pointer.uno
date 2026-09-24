extern "./extern_posix_opaque_failure_pointer.h" for posix {
  type "uno_test_pointer_result" as PointerResult
  function "uno_test_pointer_failure" as pointerFailure(mode: Int): Result<PointerResult, Int> where {
    failure: minusOne(errno)
  }
}

export function main(): Int {
  return match pointerFailure(mode: 0) | Ok(_) => 0 | Err(code) => code
}
