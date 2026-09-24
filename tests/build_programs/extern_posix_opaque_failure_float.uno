extern "./extern_posix_opaque_failure_float.h" for posix {
  type "uno_test_float_result" as FloatResult
  function "uno_test_float_failure" as floatFailure(mode: Int): Result<FloatResult, Int> where {
    failure: negative(errno)
  }
}

export function main(): Int {
  return match floatFailure(mode: 0) | Ok(_) => 0 | Err(code) => code
}
