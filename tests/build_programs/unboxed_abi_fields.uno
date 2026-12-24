// Static field positions, untagged call operands and owning wrapper cells must
// never change what a program observes. Fields are read from every kind of
// value that shares a name with another layout, tail calls are deep enough to
// overflow a stack that grows, and a sanitizer run of the same program proves
// that no path loses or repeats a release.
import "uno:dict" as dict
import { type Entry } from "uno:dict"
import "uno:list" as list
import "uno:string" as string
import "file:./unboxed_abi_fields_module.uno" as shapes
import { type Panel, type PanelState, Open, Shut, type Size, Size } from "file:./unboxed_abi_fields_module.uno"
import "uno:log"

type TestFailure = TestFailure(message: String)

extern "<string.h>" for posix {
  type "size_t" as HostSize(value: Int)
  function "strlen" as hostLength(of: *String): HostSize
}

type FileStatus = FileStatus(regular: Bool, size: Int)

extern "./extern_posix_pod_output.h" for posix {
  function "uno_test_inspect_file" as inspectFile(descriptor: Int): Result<FileStatus, Int> where {
    return: "int"
    output: pod("struct uno_test_file_status", maximumBytes: 32) {
      size: "size"
      regular: "mode" using "UNO_TEST_IS_REGULAR"
    }
    failure: nonzero(errno)
  }
}

type Point = Point(x: Int, y: Int, name: String)
type Line = Line(from: Point, to: Point, style: String)
type Drawing = DrawingOf(outline: Line, caption: String, depth: Int)
/// `Pair` and `Tagged` have other layouts in the imported module.
type Pair = Pair(first: String, second: String)
type Tagged =
  | Tagged(weight: String, note: String)
  | Bare(note: String)
type Crate<T> = Crate(content: T, count: Int)
type Holder = Holder(value: String, count: Int)
type Handler = Handler(run: (n: Int) => Int, name: String)
type =Meter = Meter(label: String, total: Int)
type Bad = | Bad(reason: String)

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

// ---- fields

function point(n: Int): Point {
  return Point(x: n, y: plus(left: n, right: 1), name: text(stem: "p", n: n))
}

function drawing(n: Int): Drawing {
  return DrawingOf(outline: Line(from: point(n: n), to: point(n: plus(left: n, right: 10)), style: text(stem: "s", n: n)), caption: text(stem: "c", n: n), depth: n)
}

function describe(of: Drawing): String {
  let start = of.outline.from
  let end: Point = of.outline.to
  return start.name + end.name + of.outline.style + of.caption + inspect([of.depth, start.x, start.y, end.x, of.outline.to.y])
}

/// The base is the result of a call, so nothing else keeps it alive.
function temporaries(): Result<Int, TestFailure> {
  return expect(name: "temporary bases", actual: drawing(n: 3).outline.to.name + drawing(n: 4).caption + inspect(point(n: 5).y), wanted: "p-13c-46")
}

function nestedFields(): Result<Int, TestFailure> {
  let shared = drawing(n: 1)
  let first = describe(of: shared)
  let again = describe(of: shared)
  try check(name: "nested fields", actual: first, wanted: "p-1p-11s-1c-1[1, 1, 2, 11, 12]")
  return expect(name: "nested fields again", actual: again + shared.caption, wanted: first + "c-1")
}

/// The last read of a base releases it; the field must outlive it.
function lastRead(n: Int): String {
  let made = point(n: n)
  let scalar = made.x
  let name = made.name
  return name + inspect(scalar)
}

function joined(state: PanelState): String {
  let chosen = if (state == Open) { produce point(n: 1) } else { produce point(n: 2) }
  let other = match state { Open => chosen, Shut => point(n: 3) }
  return chosen.name + other.name
}

function foreignLayouts(): Result<Int, TestFailure> {
  let local = Pair(first: text(stem: "a", n: 1), second: text(stem: "b", n: 2))
  let foreign = shapes.pair(first: 9)
  try check(name: "same type name", actual: local.first + local.second + inspect(foreign.first) + foreign.second, wanted: "a-1b-29s9")
  let panel = shapes.panel(title: "t", width: 5)
  let size: Size = panel.size
  let resized = Size(width: size.height, height: size.width)
  return expect(
    name: "imported fields",
    actual: panel.title + inspect([panel.size.width, size.height, resized.width, resized.height]) + inspect(panel.state) + inspect(panel.scale) + openTitle(of: panel),
    wanted: "t![5, 7, 7, 5]Open0.5t!",
  )
}

function openTitle(of: Panel): String {
  return of.state == Open ? of.title : "closed"
}

/// `Tagged` here is the imported constructor, chosen by the scrutinee's type.
function foreignConstructor(weight: Int): String {
  let made = weight == 0 ? shapes.untagged() : shapes.tagged(weight: weight)
  return match made {
    Tagged(note, weight: found) => note + inspect(plus(left: found, right: 1)),
    Untagged => "none",
  }
}

function severalConstructors(of: Tagged): String {
  return match of {
    Tagged(weight, note) => weight + note,
    Bare(note) => note,
  }
}

/// Here `Point` is a type variable, not the record above.
function hidden<Point>(value: Point, rest: List<Point>): Point {
  let kept: Point = value
  return match rest { [] => kept, [only, ..._] => only }
}

function crateCount<T>(of: Crate<T>): Int {
  return of.count
}

function genericFields(): Result<Int, TestFailure> {
  let words = Crate(content: text(stem: "w", n: 1), count: 2)
  let numbers: Crate<Int> = Crate(content: 40, count: 3)
  try check(name: "generic fields", actual: words.content + inspect([numbers.content, crateCount(of: words), crateCount(of: numbers)]), wanted: "w-1[40, 2, 3]")
  return expect(name: "type variable", actual: hidden(value: text(stem: "h", n: 1), rest: []) + inspect(hidden(value: 4, rest: [5])), wanted: "h-15")
}

function otherLayouts(): Result<Int, TestFailure> {
  let holder = Holder(value: text(stem: "v", n: 1), count: 6)
  let source = text(stem: "host", n: 1)
  let length = hostLength(of: *source)
  let entries: List<Entry<String, String>> = dict.toList(dict: {"k": text(stem: "e", n: 1)})
  let status = match inspectFile(descriptor: 40) { Ok(found) => found, Err(_) => try Err(TestFailure(message: "host status failed")) }
  let viewed: FileStatus = status
  try check(name: "value field", actual: holder.value + inspect([holder.count, length.value]), wanted: "v-1[6, 6]")
  try check(name: "host record", actual: inspect(viewed.regular) + inspect(viewed.size), wanted: "true42")
  return expect(name: "literal entry", actual: list.fold(over: entries, from: "", with: (accumulated: String, item: Entry<String, String>) => accumulated + item.key + item.value), wanted: "ke-1")
}

function measure(meter: =Meter, by: Int): =Meter {
  let Meter(label, total) = meter
  return Meter(label: label, total: plus(left: total, right: by))
}

function callableField(): Result<Int, TestFailure> {
  let offset = plus(left: 3, right: 4)
  let handler = Handler(run: (n: Int) => plus(left: n, right: offset), name: text(stem: "f", n: 1))
  let Meter(label, total) = measure(meter: measure(meter: Meter(label: text(stem: "m", n: 1), total: 1), by: 2), by: 3)
  return expect(name: "callable field", actual: inspect(handler.run(n: 1)) + handler.name + label + inspect(total), wanted: "8f-1m-16")
}

function captured(): Result<Int, TestFailure> {
  let made = point(n: 8)
  let names = list.map(over: [1, 2], transform: (item: Int) => made.name + inspect(plus(left: made.x, right: item)))
  return expect(name: "captured record", actual: inspect(names) + made.name, wanted: "[\"p-89\", \"p-810\"]p-8")
}

// ---- untagged operands and results

function countDown(n: Int, total: Int): Int {
  if (n == 0) {
    return total
  }
  return countDown(n: minus(left: n, right: 1), total: plus(left: total, right: n))
}

/// Whether `even` is even, by way of whether its predecessor is odd.
function has(even: Int): Bool {
  return even == 0 ? true : contains(odd: minus(left: even, right: 1))
}

function contains(odd: Int): Bool {
  return odd == 0 ? false : has(even: minus(left: odd, right: 1))
}

/// The loop alternates between an Int result, a closure's result and a type
/// variable's result, all in tail position.
function bounce(n: Int, next: (n: Int) => Int): Int {
  return n == 0 ? 7 : next(n: minus(left: n, right: 1))
}

function relay(n: Int): Int {
  return n == 0 ? 8 : bounce(n: minus(left: n, right: 1), next: relay)
}

function through<T>(n: Int, last: T): T {
  return n == 0 ? last : apply(n: minus(left: n, right: 1), last: last)
}

function apply<T>(n: Int, last: T): T {
  return n == 0 ? last : through(n: minus(left: n, right: 1), last: last)
}

function viaVariable(n: Int): Int {
  return n < 0 ? viaVariable(n: 0) : through(n: n, last: 9)
}

function regionTail(n: Int, limit: Int): Int {
  return match n < limit {
    true => {
      let next = plus(left: n, right: 3)
      if (next == 30) {
        produce regionTail(n: next, limit: 20)
      }
      produce regionTail(n: next, limit: limit)
    },
    false => n,
  }
}

function half(of: Float): Float {
  return match of * 0.5 { Ok(halved) => halved, Err(_) => of }
}

function shrink(of: Float, times: Int): Float {
  return times == 0 ? of : shrink(of: half(of: of), times: minus(left: times, right: 1))
}

function checked(n: Int, scale: Int): Result<Int, Bad> {
  if (n < 0) {
    return Err(Bad(reason: text(stem: "negative", n: n)))
  }
  return match n * scale { Ok(product) => Ok(product), Err(_) => Err(Bad(reason: "overflow")) }
}

function chained(n: Int): Result<Int, Bad> {
  let once = try checked(n: n, scale: 2)
  let twice = try checked(n: minus(left: once, right: 10), scale: 3)
  return Ok(plus(left: once, right: twice))
}

function deepCalls(): Result<Int, TestFailure> {
  try check(name: "self tail call", actual: inspect(countDown(n: 3000000, total: 0)), wanted: "4500001500000")
  try check(name: "mutual tail call", actual: inspect(has(even: 3000001)), wanted: "false")
  try check(name: "closure tail call", actual: inspect(relay(n: 3000000)), wanted: "8")
  return expect(name: "variable tail call", actual: inspect(viaVariable(n: 3000000)), wanted: "9")
}

function words(): Result<Int, TestFailure> {
  let one = plus(left: 0, right: 1)
  let label = text(stem: "l", n: one)
  let mixed = shapes.mixed(a: one, label: label, b: one == 1 ? Open : Shut, c: half(of: 3.0), d: 2, e: 3, f: 4, g: 5, h: -6, tail: label, i: Shut, j: 1e-3)
  try check(name: "mixed operands", actual: mixed, wanted: "[1, 2, 3, 4, 5, -6]l-1[Open, Shut][1.5, 0.001]l-1")
  try check(
    name: "imported words",
    actual: inspect([shapes.clamp(value: 9, low: 0, high: 5), shapes.clamp(value: -9, low: -4, high: 5)]) + inspect(shapes.has(text: label, atLeast: 4))
      + inspect(shapes.pick(state: one == 2 ? Open : Shut, left: 1.0, right: 2.25)),
    wanted: "[5, -4]false2.25",
  )
  try check(name: "region tail", actual: inspect(regionTail(n: 0, limit: 100)), wanted: "30")
  try check(name: "float loop", actual: inspect(shrink(of: 1024.0, times: 12)), wanted: "0.25")
  return expect(name: "extreme", actual: inspect(shapes.clamp(value: -9007199254740991, low: -9007199254740991, high: 0)), wanted: "-9007199254740991")
}

/// A function value keeps the tagged convention at both of its entries.
function references(): Result<Int, TestFailure> {
  let summed = list.fold(over: [1, 2, 3], from: 0, with: (accumulated: Int, item: Int) => plus(left: accumulated, right: item))
  let halves = list.map(over: [1.0, 3.0], transform: (item: Float) => half(of: item))
  let direct = list.map(over: [4, 5], transform: (item: Int) => has(even: item))
  let clamp = shapes.clamp
  return expect(name: "references", actual: inspect(summed) + inspect(halves) + inspect(direct) + inspect(clamp(value: 12, low: 1, high: 6)), wanted: "6[0.5, 1.5][true, false]6")
}

function outcome(of: Result<Int, Bad>): String {
  return match of { Ok(value) => "ok" + inspect(value), Err(Bad(reason)) => reason }
}

function results(): Result<Int, TestFailure> {
  return expect(
    name: "results",
    actual: outcome(of: chained(n: 6)) + outcome(of: chained(n: 2)) + outcome(of: chained(n: -1)) + outcome(of: checked(n: 9007199254740991, scale: 9007199254740991)),
    wanted: "ok18negative--6negative--1overflow",
  )
}

// ---- owning cells

function wrap(item: String, kind: Int): Option<Result<String, String>> {
  return if (kind == 0) { produce None } else if (kind == 1) { produce Some(Ok(item)) } else { produce Some(Err(item)) }
}

function unwrap(of: Option<Result<String, String>>): String {
  return match of { None => "none", Some(Ok(item)) => "ok:" + item, Some(Err(item)) => "err:" + item }
}

function churn(n: Int, seen: List<String>): List<String> {
  if (n == 0) {
    return seen
  }
  let item = text(stem: "i", n: n)
  let result = unwrap(of: wrap(item: item, kind: n % 3 == Ok(0) ? 0 : (n % 3 == Ok(1) ? 1 : 2)))
  return churn(n: minus(left: n, right: 1), seen: n < 4 ? list.prepend(item: result + item, onto: seen) : seen)
}

function cells(): Result<Int, TestFailure> {
  let shared = text(stem: "c", n: 1)
  let listed = [shared, text(stem: "c", n: 2), shared]
  let grown = list.append(item: shared, onto: list.prepend(item: text(stem: "c", n: 0), onto: listed))
  // A full traversal caches the list; extending it afterwards copies the cache.
  let traversed = list.fold(over: grown, from: 0, with: (accumulated: Int, item: String) => plus(left: accumulated, right: string.length(of: item)))
  let extended = list.prepend(item: shared, onto: grown)
  let both = [Some(shared), Some(shared), None]
  try check(name: "wrapper churn", actual: inspect(churn(n: 1000, seen: [])), wanted: "[\"ok:i-1i-1\", \"err:i-2i-2\", \"nonei-3\"]")
  try check(name: "lists", actual: inspect(extended) + inspect(traversed) + inspect(list.length(of: listed) == Ok(3)), wanted: "[\"c-1\", \"c-0\", \"c-1\", \"c-2\", \"c-1\", \"c-1\"]15true")
  return expect(name: "shared wrappers", actual: inspect(both) + inspect(grown) + shared, wanted: "[Some(\"c-1\"), Some(\"c-1\"), None][\"c-0\", \"c-1\", \"c-2\", \"c-1\", \"c-1\"]c-1")
}

function shadowedParamTail(n: Int, shadowedParamTail: (n: Int) => Int): Int {
  return shadowedParamTail(n: n)
}

function bounceShadowedParam(n: Int): Int {
  return n == 0 ? 5 : shadowedParamTail(n: minus(left: n, right: 1), shadowedParamTail: bounceShadowedParam)
}

function shadowedLetTail(n: Int): Int {
  let shadowedLetTail = bounceShadowedLet
  return shadowedLetTail(n: n)
}

function bounceShadowedLet(n: Int): Int {
  return n == 0 ? 7 : shadowedLetTail(n: minus(left: n, right: 1))
}

function shadowedTailCalls(): Result<Int, TestFailure> {
  return expect(
    name: "shadowed tail calls",
    actual: inspect(bounceShadowedParam(n: 500000)) + ":" + inspect(bounceShadowedLet(n: 500000)),
    wanted: "5:7",
  )
}

function checks(): Result<Int, TestFailure> {
  let cases = [
    try temporaries(), try nestedFields(), try expect(name: "last read", actual: lastRead(n: 2), wanted: "p-22"),
    try expect(name: "joined records", actual: joined(state: Open) + joined(state: Shut), wanted: "p-1p-1p-2p-3"),
    try foreignLayouts(), try expect(name: "imported constructor", actual: foreignConstructor(weight: 4) + foreignConstructor(weight: 0), wanted: "n45none"),
    try expect(name: "several constructors", actual: severalConstructors(of: Tagged(weight: "w", note: "n")) + severalConstructors(of: Bare(note: "b")), wanted: "wnb"),
    try genericFields(), try otherLayouts(), try callableField(), try captured(), try deepCalls(), try words(), try references(), try results(), try cells(), try shadowedTailCalls(),
  ]
  return Ok(list.length(of: cases) == Ok(17) ? 42 : 1)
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
