// §4.3 String + String concatenation (operator form).

export function main(): Int {
  let msg = "hello" + " " + "world"
  if (!(msg == "hello world")) {
    panic("assertion failed")
  }

  let name = "Uno"
  if (!("hi " + name + "!" == "hi Uno!")) {
    panic("assertion failed")
  }

  // Int + yields Result (R-ARITH-RESULT)
  if (!match 1 + 2 {
    Ok(n) => n == 3,
    Err(e) => {
      e
      produce false
    },
  }) {
    panic("assertion failed")
  }

  return 0
}
