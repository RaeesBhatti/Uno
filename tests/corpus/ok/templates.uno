// §2.3 templates: hole-free, single hole, nested braces inside a hole,
// and a nested template inside a hole.
let plain = `no holes here`
let hello = `hello ${name}`
let record = `user: ${User(name: "ada", tags: { admin: 1 })}`
let nested = `outer ${`inner ${x}`} done`
