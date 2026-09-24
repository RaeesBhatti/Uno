extern "./extern_posix_declarations.h" for posix {
  type "uno_test_token" as Token
  type "uno_test_handle" as =Handle
  constant "UNO_TEST_TOKEN" as testToken: Token
  constant "UNO_TEST_OFFSET" as testOffset: Int
  constant "UNO_TEST_ENABLED" as testEnabled: Bool
  function "uno_test_token_matches" as tokenMatches(token: Token): Bool
  function "uno_test_open" as open(seed: Int): =Handle
  function "uno_test_close" as close(handle: =Handle): Int
}

export function main(): Int {
  if (tokenMatches(token: testToken) && testEnabled && testOffset == 2) {
    let =handle = open(seed: 40)
    let result = close(handle)

    return result == 42 ? 0 : 2
  }

  return 1
}
