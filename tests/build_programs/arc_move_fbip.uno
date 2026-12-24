// Last-use moves and in-place constructor rebuilding must never change what a
// program observes. Every case returns a value that a premature release, a
// second release or a rebuild of a shared block would corrupt. Under a
// sanitizer the same run also proves that no path loses or repeats a release.
import "uno:bytes/builder" as byteBuilder
import { type =ByteBuilder, type =ByteBuilderStep, Appended, BuilderFailed } from "uno:bytes/builder"
import "uno:bytes" as bytes
import "uno:dict" as dict
import { type Entry, Entry } from "uno:dict"
import "uno:list" as list
import "uno:string" as string
import "uno:log"

type TestFailure = TestFailure(message: String)

extern "<string.h>" for posix {
  type "char *" as HostText
  type "size_t" as HostSize(value: Int)
  type "int" as HostCharacter(value: Int)
  function "strchr" as findCharacter(source: *String, character: HostCharacter): HostText
  function "strlen" as hostLength(of: HostText): HostSize
}

type Tree =
  | Leaf
  | Node(left: Tree, value: Int, label: String, right: Tree)

type Chain =
  | End
  | Link(item: String, next: Chain)

type Swapped = | Swapped(first: String, second: String)
type Boxed =
  | Empty
  | Boxed(String)
type Rejected = | Rejected(reason: String)
type Triple = | Triple(a: String, b: String, c: String)
type Either =
  | First(Swapped)
  | Second(left: String, right: String)
type =Cursor = Cursor(text: String, steps: Int, seen: List<Int>)

extern "rt:compiler/module_check" {
  function run as buildTrees(
    jobs: List<Int>,
    operation: (job: Int) => Tree,
    lanes: Int,
  ): Result<List<Tree>, Int>
  function run as growTrees(
    jobs: List<Tree>,
    operation: (job: Tree) => Tree,
    lanes: Int,
  ): Result<List<Tree>, Int>
}

type Switch =
  | On
  | Off

function plus(left: Int, right: Int): Int {
  return match left + right {
    Ok(sum) => sum,
    Err(_) => left,
  }
}

function minus(left: Int, right: Int): Int {
  return match left - right {
    Ok(difference) => difference,
    Err(_) => left,
  }
}

/// A heap string that no constant shares.
function text(stem: String, n: Int): String {
  return stem + "-" + inspect(n)
}

function check(name: String, actual: String, wanted: String): Result<void, TestFailure> {
  if (actual != wanted) {
    try Err(TestFailure(message: name + ": expected " + wanted + ", found " + actual))
  }
  return Ok(void)
}

/// `check` as one counted assertion.
function expect(name: String, actual: String, wanted: String): Result<Int, TestFailure> {
  try check(name: name, actual: actual, wanted: wanted)
  return Ok(1)
}

// ---- recursive transforms

function build(depth: Int, seed: Int): Tree {
  if (depth == 0) {
    return Leaf
  }
  let below = minus(left: depth, right: 1)
  return Node(
    left: build(depth: below, seed: plus(left: seed, right: seed)),
    value: seed,
    label: text(stem: "n", n: seed),
    right: build(depth: below, seed: plus(left: plus(left: seed, right: seed), right: 1)),
  )
}

function grow(tree: Tree): Tree {
  return match tree {
    Leaf => Leaf,
    Node(left, value, label, right) => Node(
      left: grow(tree: left),
      value: plus(left: value, right: 1),
      label: label + "+",
      right: grow(tree: right),
    ),
  }
}

function mirror(tree: Tree): Tree {
  return match tree {
    Leaf => Leaf,
    Node(left, value, label, right) => Node(left: mirror(tree: right), value: value, label: label, right: mirror(tree: left)),
  }
}

function total(tree: Tree): Int {
  return match tree {
    Leaf => 0,
    Node(left, value, label, right) => plus(
      left: plus(left: total(tree: left), right: total(tree: right)),
      right: plus(left: value, right: string.length(of: label)),
    ),
  }
}

/// Two blocks of one arity are claimed and two are rebuilt.
function rotate(tree: Tree): Tree {
  return match tree {
    Node(Node(a, x, xl, b), y, yl, c) => Node(left: a, value: x, label: xl, right: Node(left: b, value: y, label: yl, right: c)),
    other => other,
  }
}

function uniqueTree(): Result<Int, TestFailure> {
  let grown = grow(tree: grow(tree: build(depth: 6, seed: 1)))
  let turned = mirror(tree: mirror(tree: grown))
  return expect(name: "unique tree", actual: inspect(total(tree: rotate(tree: turned))), wanted: "2511")
}

function sharedTree(): Result<Int, TestFailure> {
  let original = build(depth: 5, seed: 1)
  let before = inspect(original)
  let grown = grow(tree: original)
  let turned = mirror(tree: original)
  let rotated = rotate(tree: original)
  let kept = inspect(original)
  try check(name: "shared tree", actual: kept, wanted: before)
  try check(name: "mirrored twice", actual: inspect(mirror(tree: turned)), wanted: before)
  let sums = plus(left: total(tree: rotated), right: minus(left: total(tree: grown), right: total(tree: original)))
  return expect(name: "shared totals", actual: inspect(sums), wanted: inspect(plus(left: total(tree: original), right: 62)))
}

/// Only a subtree is shared: the spine may be rebuilt, the subtree may not.
function sharedSubtree(): Result<Int, TestFailure> {
  let inner = build(depth: 3, seed: 7)
  let before = inspect(inner)
  let outer = Node(left: inner, value: 1, label: text(stem: "outer", n: 1), right: inner)
  let grown = grow(tree: outer)
  try check(name: "subtree", actual: inspect(inner), wanted: before)
  return Ok(match grown {
    Node(left, _, label, right) => try expect(
      name: "grown subtree",
      actual: label + inspect(left) + inspect(right),
      wanted: "outer-1+" + inspect(grow(tree: inner)) + inspect(grow(tree: inner)),
    ),
    Leaf => try Err(TestFailure(message: "grown tree lost its root")),
  })
}

// ---- tail calls over a list

function chain(n: Int, onto: Chain): Chain {
  if (n == 0) {
    return onto
  }
  return chain(n: minus(left: n, right: 1), onto: Link(item: text(stem: "c", n: n), next: onto))
}

function reverseOnto(from: Chain, onto: Chain): Chain {
  return match from {
    End => onto,
    Link(item, next) => reverseOnto(from: next, onto: Link(item: item, next: onto)),
  }
}

function chainLength(of: Chain, sum: Int): Int {
  return match of {
    End => sum,
    Link(_, next) => chainLength(of: next, sum: plus(left: sum, right: 1)),
  }
}

function firstItem(of: Chain): String {
  return match of {
    End => "none",
    Link(item, _) => item,
  }
}

function tailCalls(): Result<Int, TestFailure> {
  let long = chain(n: 20000, onto: End)
  let turned = reverseOnto(from: long, onto: End)
  let head = firstItem(of: turned)
  return expect(name: "tail calls", actual: head + inspect(chainLength(of: turned, sum: 0)), wanted: "c-2000020000")
}

function sharedChain(): Result<Int, TestFailure> {
  let kept = chain(n: 5, onto: End)
  let before = inspect(kept)
  let turned = reverseOnto(from: kept, onto: End)
  return expect(name: "shared chain", actual: inspect(kept) + firstItem(of: turned), wanted: before + "c-5")
}

// ---- guards

/// The first guard reads fields that later arms need after it fails.
function guarded(value: Swapped, limit: Int): Swapped {
  return match value {
    Swapped(first, second) if string.length(of: first + second) > limit => Swapped(first: second, second: first),
    Swapped(first, second) if first == second => Swapped(first: first + "=", second: second),
    Swapped(first, _) if limit < 0 => Swapped(first: first, second: "negative"),
    Swapped(first, second) => Swapped(first: first + "!", second: second + "!"),
  }
}

/// `note` is read by a guard, the arm it selects and the arm after it.
function guardKeepsOuter(value: Swapped, note: String): String {
  return match value {
    Swapped(first, _) if first + note == "a-1n-1" => note + first,
    Swapped(_, second) if string.length(of: note) > 100 => second,
    Swapped(first, second) => first + second + note,
  }
}

function pair(a: Int, b: Int): Swapped {
  return Swapped(first: text(stem: "a", n: a), second: text(stem: "b", n: b))
}

function guards(): Result<Int, TestFailure> {
  try check(name: "guard passes", actual: inspect(guarded(value: pair(a: 1, b: 2), limit: 3)), wanted: inspect(Swapped(first: "b-2", second: "a-1")))
  try check(name: "guards fail", actual: inspect(guarded(value: pair(a: 1, b: 2), limit: 50)), wanted: inspect(Swapped(first: "a-1!", second: "b-2!")))
  let same = text(stem: "s", n: 1)
  try check(
    name: "second guard",
    actual: inspect(guarded(value: Swapped(first: same, second: same), limit: 50)) + same,
    wanted: inspect(Swapped(first: "s-1=", second: "s-1")) + "s-1",
  )
  try check(name: "guard read", actual: guardKeepsOuter(value: pair(a: 1, b: 2), note: text(stem: "n", n: 1)), wanted: "n-1a-1")
  return expect(name: "guard fell through", actual: guardKeepsOuter(value: pair(a: 2, b: 2), note: text(stem: "n", n: 1)), wanted: "a-2b-2n-1")
}

// ---- nesting, partial fields, aliases

function nested(value: Option<Result<Swapped, String>>): Swapped {
  return match value {
    Some(Ok(Swapped(first, _))) => Swapped(first: first, second: text(stem: "new", n: 1)),
    Some(Err(message)) => Swapped(first: message, second: message),
    None => pair(a: 0, b: 0),
  }
}

function dropMiddle(value: Triple): Triple {
  let Triple(a, _, c) = value
  return Triple(a: c, b: a + c, c: a)
}

function dropAll(value: Triple): Triple {
  let Triple(_, _, _) = value
  return Triple(a: "x", b: "y", c: text(stem: "z", n: 1))
}

function aliased(value: Either): String {
  return match value {
    Second(left, right) as whole => {
      let changed = Second(left: right, right: left)
      produce inspect(whole) + inspect(changed)
    },
    First(inner) => inspect(First(inner)),
  }
}

function payload(value: Boxed): Boxed {
  return match value {
    Empty => Empty,
    Boxed(inner) => Boxed(inner + "!"),
  }
}

function triple(n: Int): Triple {
  return Triple(a: text(stem: "a", n: n), b: text(stem: "b", n: n), c: text(stem: "c", n: n))
}

function nesting(): Result<Int, TestFailure> {
  try check(name: "nested ok", actual: inspect(nested(value: Some(Ok(pair(a: 4, b: 5))))), wanted: inspect(Swapped(first: "a-4", second: "new-1")))
  try check(name: "nested error", actual: inspect(nested(value: Some(Err(text(stem: "e", n: 1))))), wanted: inspect(Swapped(first: "e-1", second: "e-1")))
  try check(name: "nested none", actual: inspect(nested(value: None)), wanted: inspect(pair(a: 0, b: 0)))
  let kept = triple(n: 2)
  let before = inspect(kept)
  try check(name: "shared partial", actual: inspect(dropMiddle(value: kept)), wanted: inspect(Triple(a: "c-2", b: "a-2c-2", c: "a-2")))
  try check(name: "unique partial", actual: inspect(dropMiddle(value: triple(n: 3))), wanted: inspect(Triple(a: "c-3", b: "a-3c-3", c: "a-3")))
  try check(name: "wildcards", actual: inspect(dropAll(value: triple(n: 1))) + inspect(dropAll(value: kept)), wanted: inspect(dropAll(value: triple(n: 9))) + inspect(dropAll(value: triple(n: 9))))
  try check(name: "kept", actual: inspect(kept), wanted: before)
  try check(name: "payload", actual: inspect(payload(value: payload(value: Boxed(text(stem: "p", n: 1))))), wanted: inspect(Boxed("p-1!!")))
  return expect(name: "alias", actual: aliased(value: Second(left: text(stem: "a", n: 1), right: text(stem: "b", n: 2))) + aliased(value: First(pair(a: 1, b: 2))), wanted: inspect(Second(left: "a-1", right: "b-2")) + inspect(Second(left: "b-2", right: "a-1")) + inspect(First(pair(a: 1, b: 2))))
}

// ---- control flow around one value

/// The claimed block has a use on one path and none on the others.
function earlyReturn(value: Swapped, mode: Int): Swapped {
  let Swapped(first, second) = value
  if (mode == 0) {
    return pairOf(value: first)
  }
  if (mode == 1) {
    let kept = Swapped(first: second, second: first)
    return kept
  }
  if (mode == 3) {
    return Swapped(first: second, second: "none")
  }
  return match mode == 2 ? Some(first) : None {
    Some(found) => {
      if (found == "") {
        produce pairOf(value: second)
      }
      produce Swapped(first: found, second: second + found)
    },
    None => pairOf(value: "unknown"),
  }
}

function pairOf(value: String): Swapped {
  return Swapped(first: value, second: value)
}

function failing(value: Swapped, fails: Switch): Result<Swapped, Rejected> {
  let Swapped(first, second) = value
  let checked = try fallible(value: first, fails: fails)
  return Ok(Swapped(first: checked, second: second))
}

function fallible(value: String, fails: Switch): Result<String, Rejected> {
  return fails == On ? Err(Rejected(reason: "failed " + value)) : Ok(value)
}

/// `value` dies on one branch, survives the other, and is read after both.
function branches(value: String, other: String, flag: Switch): String {
  let picked = if (flag == On) {
    produce value + other
  } else {
    produce other
  }
  let again = match flag {
    On => other,
    Off => value + picked,
  }
  return picked + again + (flag == On && string.length(of: value) > 0 ? value : "")
}

function repeated(value: String): String {
  let items = [value, value + value, value]
  let couple = Swapped(first: value, second: value)
  return inspect(items) + inspect(couple) + "${value}/${value}" + (value == value ? value : "")
}

function shortCircuit(value: String, fallback: Option<String>): String {
  let chosen = fallback ?? value
  let same = chosen == value || string.length(of: value) == 0
  return same ? chosen : chosen + value
}

function control(): Result<Int, TestFailure> {
  try check(name: "early return", actual: inspect(earlyReturn(value: pair(a: 1, b: 2), mode: 0)), wanted: inspect(Swapped(first: "a-1", second: "a-1")))
  try check(name: "rebuilt", actual: inspect(earlyReturn(value: pair(a: 1, b: 2), mode: 1)), wanted: inspect(Swapped(first: "b-2", second: "a-1")))
  try check(name: "after branches", actual: inspect(earlyReturn(value: pair(a: 1, b: 2), mode: 2)), wanted: inspect(Swapped(first: "a-1", second: "b-2a-1")))
  try check(name: "inner return", actual: inspect(earlyReturn(value: pair(a: 1, b: 2), mode: 3)), wanted: inspect(Swapped(first: "b-2", second: "none")))
  let shared = pair(a: 7, b: 8)
  try check(
    name: "shared control",
    actual: inspect(earlyReturn(value: shared, mode: 1)) + inspect(earlyReturn(value: shared, mode: 2)) + inspect(shared),
    wanted: inspect(Swapped(first: "b-8", second: "a-7")) + inspect(Swapped(first: "a-7", second: "b-8a-7")) + inspect(pair(a: 7, b: 8)),
  )
  try check(name: "try succeeds", actual: inspect(failing(value: pair(a: 1, b: 2), fails: Off)), wanted: inspect(Ok(pair(a: 1, b: 2))))
  try check(name: "try fails", actual: inspect(failing(value: pair(a: 1, b: 2), fails: On)), wanted: "Err(Rejected(reason: \"failed a-1\"))")
  try check(name: "branch taken", actual: branches(value: text(stem: "v", n: 1), other: text(stem: "o", n: 1), flag: On), wanted: "v-1o-1o-1v-1")
  try check(name: "branch skipped", actual: branches(value: text(stem: "v", n: 1), other: text(stem: "o", n: 1), flag: Off), wanted: "o-1v-1o-1")
  try check(name: "repeated reads", actual: repeated(value: text(stem: "r", n: 1)), wanted: repeated(value: "r-1"))
  try check(name: "coalesce", actual: shortCircuit(value: text(stem: "v", n: 1), fallback: None), wanted: "v-1")
  return expect(name: "coalesce some", actual: shortCircuit(value: text(stem: "v", n: 1), fallback: Some(text(stem: "f", n: 1))), wanted: "f-1v-1")
}

// ---- closures

function closures(): Result<Int, TestFailure> {
  let value = text(stem: "k", n: 1)
  let early = value + "<"
  let join = (suffix: String) => value + suffix
  let late = value + ">"
  let couple = pair(a: 1, b: 2)
  let turn = (tag: Int) => {
    let Swapped(first, second) = couple
    produce Swapped(first: second, second: first + inspect(tag))
  }
  let once = inspect(turn(tag: 1))
  let twice = inspect(turn(tag: 2))
  let maker = (stem: String) => {
    let prefix = stem + value
    produce (n: Int) => text(stem: prefix, n: n)
  }
  let made = maker(stem: "m")
  return expect(
    name: "closures",
    actual: early + join(suffix: "-") + join(suffix: "+") + late + once + twice + made(n: 1) + made(n: 2),
    wanted: "k-1<k-1-k-1+k-1>" + inspect(Swapped(first: "b-2", second: "a-11")) + inspect(Swapped(first: "b-2", second: "a-12")) + "mk-1-1mk-1-2",
  )
}

/// The host result points into `value`, whose last read comes before the
/// pointer is used.
function borrowedAddress(value: String): Int {
  let dash = findCharacter(source: *value, character: HostCharacter(value: 45))
  let length = string.length(of: value)
  let churn = text(stem: "churn", n: length)
  return plus(left: hostLength(of: dash).value, right: plus(left: length, right: string.length(of: churn)))
}

function hostBorrow(): Result<Int, TestFailure> {
  return expect(name: "host borrow", actual: inspect(borrowedAddress(value: text(stem: "address", n: 12345))), wanted: "27")
}

/// `label` and `minus` name locals only inside the first block. The lambda's own
/// `label` and its call to the function `minus` must not capture them.
function endedScopes(flag: Switch): String {
  let first = if (flag == On) {
    let label = text(stem: "outer", n: 1)
    let minus = label + "!"
    produce label + minus
  } else {
    produce "none"
  }
  let join = (n: Int) => {
    produce if (n > 0) {
      let label = text(stem: "inner", n: minus(left: n, right: 1))
      produce label + first
    } else {
      produce first
    }
  }
  return join(n: 1) + join(n: 0)
}

function captures(): Result<Int, TestFailure> {
  return expect(name: "ended scopes", actual: endedScopes(flag: On), wanted: "inner-0outer-1outer-1!outer-1outer-1!")
}

// ---- linear wrappers

function appended(step: =ByteBuilderStep): Result<=ByteBuilder, TestFailure> {
  return Ok(match step {
    Appended(=builder) => builder,
    BuilderFailed(=builder, _) => {
      byteBuilder.discard(builder: builder)
      produce try Err(TestFailure(message: "byte builder rejected a byte"))
    },
  })
}

function fill(builder: =ByteBuilder, remaining: Int): Result<=ByteBuilder, TestFailure> {
  if (remaining == 0) {
    return Ok(builder)
  }
  return fill(
    builder: try appended(step: byteBuilder.appendU8(builder: builder, value: 65)),
    remaining: minus(left: remaining, right: 1),
  )
}

function advance(cursor: =Cursor, times: Int): =Cursor {
  if (times == 0) {
    return cursor
  }
  let Cursor(text, steps, seen) = cursor
  let next = plus(left: steps, right: 1)
  let kept = times < 4 ? list.prepend(item: next, onto: seen) : seen
  return advance(cursor: Cursor(text: text, steps: next, seen: kept), times: minus(left: times, right: 1))
}

function linear(): Result<Int, TestFailure> {
  let =filled = try fill(
    builder: match byteBuilder.create(maximumBytes: 200000) {
      Ok(=created) => created,
      Err(_) => try Err(TestFailure(message: "byte builder rejected its capacity")),
    },
    remaining: 100000,
  )
  let contents = byteBuilder.finish(builder: filled)
  try check(name: "byte builder", actual: inspect(bytes.length(of: contents)), wanted: "100000")
  let Cursor(text, steps, seen) = advance(cursor: Cursor(text: text(stem: "t", n: 1), steps: 0, seen: []), times: 50000)
  return expect(name: "cursor", actual: text + inspect(steps) + inspect(seen), wanted: "t-150000[50000, 49999, 49998]")
}

// ---- blocks from other threads, and records with their own schema

function buildJob(job: Int): Tree {
  return grow(tree: build(depth: 4, seed: job))
}

function growJob(job: Tree): Tree {
  return grow(tree: job)
}

/// Joined results carry atomic counts of one; this thread rebuilds them with
/// confined counts, and hands them back to other threads afterwards.
function threads(): Result<Int, TestFailure> {
  let trees = match buildTrees(jobs: [1, 2, 3, 4, 5, 6, 7, 8], operation: buildJob, lanes: 4) {
    Ok(built) => built,
    Err(_) => try Err(TestFailure(message: "tree batch failed")),
  }
  let grown = list.map(over: trees, transform: (item: Tree) => grow(tree: item))
  let before = inspect(grown)
  let again = match growTrees(jobs: grown, operation: growJob, lanes: 4) {
    Ok(results) => results,
    Err(_) => try Err(TestFailure(message: "grow batch failed")),
  }
  try check(name: "thread inputs", actual: inspect(grown), wanted: before)
  let expected = list.map(over: [1, 2, 3, 4, 5, 6, 7, 8], transform: (seed: Int) =>
    grow(tree: grow(tree: grow(tree: build(depth: 4, seed: seed)))))
  return expect(name: "thread results", actual: inspect(again), wanted: inspect(expected))
}

function uniqueFromThread(): Result<Int, TestFailure> {
  return Ok(match buildTrees(jobs: [3], operation: buildJob, lanes: 1) {
    Ok([only]) => try expect(name: "joined tree", actual: inspect(mirror(tree: mirror(tree: only))), wanted: inspect(buildJob(job: 3))),
    Ok(_) => try Err(TestFailure(message: "tree batch returned the wrong count")),
    Err(_) => try Err(TestFailure(message: "tree batch failed")),
  })
}

function shout(entry: Entry<String, String>): Entry<String, String> {
  let Entry(key, value) = entry
  return Entry(key: key + "!", value: value + "!")
}

/// A dictionary literal's entry keeps its field names inside its own block, so
/// that block is larger than the constructor that would otherwise occupy it.
function literalEntries(): Result<Int, TestFailure> {
  let made = match dict.toList(dict: {"k": text(stem: "v", n: 1)}) {
    [only] => shout(entry: shout(entry: only)),
    _ => try Err(TestFailure(message: "dictionary literal lost its entry")),
  }
  return expect(name: "literal entry", actual: made.key + made.value, wanted: "k!!v-1!!")
}

function checks(): Result<Int, TestFailure> {
  let cases = [
    try uniqueTree(), try sharedTree(), try sharedSubtree(), try tailCalls(), try sharedChain(), try guards(), try nesting(),
    try control(), try closures(), try linear(), try threads(), try uniqueFromThread(), try literalEntries(), try hostBorrow(), try captures(),
  ]
  return Ok(list.length(of: cases) == Ok(15) ? 42 : 1)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
