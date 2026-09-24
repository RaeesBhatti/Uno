import "posix:process" as process

export function main(): Int {
  let program = match process.searchPath(name: "sh") {
    Err(error) => panic(error.message),
    Ok(found) => found,
  }
  let _ = process.executable(path: program)
  return 0
}
