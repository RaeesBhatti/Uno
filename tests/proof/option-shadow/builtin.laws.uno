import "file:./opt.uno" as opt

export law wrapIsSome(n: Int):
  opt.wrap(n: n) == Some(n)
