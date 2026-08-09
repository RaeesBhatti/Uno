import "posix:clock" as clock

export function main(): Int {
  let invalid = clock.unixMilliseconds(unused: 1)
  let before = clock.monotonicMilliseconds(unused: 0)
  let slept = clock.sleepMilliseconds(milliseconds: 2)
  let after = clock.monotonicMilliseconds(unused: 0)

  return match invalid {
    Ok(_) => 1,
    Err(_) => match before {
      Err(_) => 2,
      Ok(startedAt) => match slept {
        Err(_) => 3,
        Ok(_) => match after | Err(_) => 4 | Ok(finishedAt) => finishedAt >= startedAt ? 42 : 5,
      },
    },
  }
}
