// POSIX file capabilities cannot be closed twice.
import "posix:path"
import "posix:fs"

// Must fail E0420: the imported subset-to-parent coercion permits the first
// close, but exact ownership rejects the second use.
export function main(): Int {
  return match path.fromString(value: "/tmp/uno-linear-double-close") {
    Err(_) => 1,
    Ok(filePath) => match fs.openRead(path: filePath) {
      Err(_) => 2,
      Ok(=file) => {
        let first = fs.close(file: file)
        let second = fs.close(file: file)
        produce match first {
          Ok(_) => match second { Ok(_) => 0, Err(_) => 0 },
          Err(_) => match second { Ok(_) => 0, Err(_) => 0 },
        }
      },
    },
  }
}
