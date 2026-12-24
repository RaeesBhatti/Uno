import "posix:process" as process

export function main(): Int {
  let program = match process.searchPath(name: "sh") {
    Err(error) => panic(error.message),
    Ok(found) => found,
  }
  return inspect(process.executable(path: program)) == "" ? 1 : 0
}
