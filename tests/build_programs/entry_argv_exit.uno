import "uno:list" as list
import "posix:env" as env

type EntryFailure =
  | EntryFailure(message: String)

export function main(): Result<Int, EntryFailure> {
  let arguments = try match env.args(unused: 0) {
    Ok(found) => Ok(found),
    Err(error) => Err(EntryFailure(message: error.message)),
  }
  return match list.tail(of: arguments) {
    None => Ok(42),
    Some(rest) => match list.head(of: rest) {
      None => Ok(42),
      Some(argument) => match argument {
        "error" => Err(EntryFailure(message: "requested failure")),
        "code" => Ok(37),
        _ => Ok(64),
      },
    },
  }
}
