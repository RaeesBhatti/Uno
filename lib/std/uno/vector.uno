// uno:vector — immutable persistent 16-way radix-balanced vector trie.

import { type Filter, Keep, Drop, OutOfRange } from "uno:core"
import "uno:list" as list

type Slots<A> = Slots(
  s0: Option<A>,
  s1: Option<A>,
  s2: Option<A>,
  s3: Option<A>,
  s4: Option<A>,
  s5: Option<A>,
  s6: Option<A>,
  s7: Option<A>,
  s8: Option<A>,
  s9: Option<A>,
  s10: Option<A>,
  s11: Option<A>,
  s12: Option<A>,
  s13: Option<A>,
  s14: Option<A>,
  s15: Option<A>,
)

type Node<T> =
  | Leaf(slots: Slots<T>)
  | Branch(slots: Slots<Node<T>>)

/// Result of popping the last element from a non-empty `Vector<T>`.
export type Popped<T> = Popped(item: T, rest: Vector<T>)

/// Emptiness classification for `vector.isEmpty`.
export type Emptiness =
  | Empty
  | NonEmpty

/// Immutable indexed sequence backed by a 16-way persistent radix trie.
/// Representation is private and canonical for any given element sequence.
export type Vector<T> = Vector(
  private len: Int,
  private stride: Int,
  private root: Option<Node<T>>,
)

export function empty<T>(): Vector<T> {
  return Vector(len: 0, stride: 1, root: None)
}

export function length<T>(of: Vector<T>): Int {
  return of.len
}

export function isEmpty<T>(of: Vector<T>): Emptiness {
  return of.len == 0 ? Empty : NonEmpty
}

/// Truthiness protocol: non-empty vector is `true`, empty vector is `false`.
export function toBool<T>(of: Vector<T>): Bool {
  return of.len > 0
}

export function get<T>(of: Vector<T>, at: Int): Option<T> {
  if (at < 0 || at >= of.len) {
    return None
  }
  return match of.root {
    None => None,
    Some(node) => nodeGet(node: node, stride: of.stride, at: at),
  }
}

export function set<T>(
  in: Vector<T>,
  at: Int,
  value: T,
): Result<Vector<T>, OutOfRange> {
  if (at < 0 || at >= in.len) {
    return Err(OutOfRange)
  }
  return match in.root {
    None => Err(OutOfRange),
    Some(node) => Ok(Vector(
      len: in.len,
      stride: in.stride,
      root: Some(nodeSet(node: node, stride: in.stride, at: at, value: value)),
    )),
  }
}

export function push<T>(onto: Vector<T>, item: T): Vector<T> {
  return match onto.root {
    None => Vector(
      len: 1,
      stride: 1,
      root: Some(Leaf(slots: slotsSingle(value: item))),
    ),
    Some(node) => {
      let capacity = exactMul(left: onto.stride, right: 16)
      if (onto.len == capacity) {
        let promotedSlots = slotsSet(
          slots: slotsSingle(value: node),
          at: 1,
          value: Some(newPath(stride: onto.stride, item: item)),
        )
        produce Vector(
          len: exactAdd(left: onto.len, right: 1),
          stride: capacity,
          root: Some(Branch(slots: promotedSlots)),
        )
      } else {
        produce pushWithin(onto: onto, item: item)
      }
    },
  }
}

/// Append below the current root, which must exist and have a free slot.
function pushWithin<T>(onto: Vector<T>, item: T): Vector<T> {
  return match onto.root {
    None => panic("vector.push root invariant"),
    Some(node) => Vector(
      len: exactAdd(left: onto.len, right: 1),
      stride: onto.stride,
      root: Some(nodePush(
        node: node,
        stride: onto.stride,
        at: onto.len,
        item: item,
      )),
    ),
  }
}

export function pop<T>(of: Vector<T>): Option<Popped<T>> {
  if (of.len == 0) {
    return None
  }
  let lastIndex = exactSub(left: of.len, right: 1)
  let item = match get(of: of, at: lastIndex) {
    Some(found) => found,
    None => panic("vector.pop index invariant"),
  }
  if (of.len == 1) {
    return Some(Popped(item: item, rest: empty()))
  }
  let rootNode = match of.root {
    Some(node) => node,
    None => panic("vector.pop root invariant"),
  }
  let updatedRoot = nodePop(node: rootNode, stride: of.stride, at: lastIndex)
  let shrunk = collapseRoot(
    len: lastIndex,
    stride: of.stride,
    root: updatedRoot,
  )
  return Some(Popped(item: item, rest: shrunk))
}

export function slice<T>(of: Vector<T>, from: Int, to: Int): Vector<T> {
  let start = clampIndex(value: from, maximum: of.len)
  let end = clampIndex(value: to, maximum: of.len)
  if (start >= end) {
    return empty()
  }
  if (start == 0 && end == of.len) {
    return of
  }
  return match of.root {
    None => empty(),
    Some(node) => nodeSlice(
      node: node,
      stride: of.stride,
      base: 0,
      start: start,
      end: end,
      acc: empty(),
    ),
  }
}

export function concat<T>(left: Vector<T>, right: Vector<T>): Vector<T> {
  if (left.len == 0) {
    return right
  }
  if (right.len == 0) {
    return left
  }
  return fold(
    over: right,
    from: left,
    with: (accumulated, item) => push(onto: accumulated, item: item),
  )
}

export function fromList<T>(items: List<T>): Vector<T> {
  return fromListGo(rest: items, acc: empty())
}

export function toList<T>(of: Vector<T>): List<T> {
  return match of.root {
    None => [],
    Some(node) => nodeFoldRight(
      node: node,
      from: [],
      with: (accumulated, item) => list.prepend(item: item, onto: accumulated),
    ),
  }
}

export function map<A, B>(
  over: Vector<A>,
  transform: (item: A) => B,
): Vector<B> {
  return match over.root {
    None => empty(),
    Some(node) => Vector(
      len: over.len,
      stride: over.stride,
      root: Some(nodeMap(node: node, transform: transform)),
    ),
  }
}

export function filter<T>(
  over: Vector<T>,
  where: (item: T) => Filter,
): Vector<T> {
  return fold(
    over: over,
    from: empty(),
    with: (accumulated, item) => match where(item: item) {
      Keep => push(onto: accumulated, item: item),
      Drop => accumulated,
    },
  )
}

export function fold<T, S>(
  over: Vector<T>,
  from: S,
  with: (accumulated: S, item: T) => S,
): S {
  return match over.root {
    None => from,
    Some(node) => nodeFold(node: node, from: from, with: with),
  }
}

export function findIndex<T>(
  in: Vector<T>,
  where: (item: T) => Filter,
): Option<Int> {
  return match in.root {
    None => None,
    Some(node) => nodeFindIndex(
      node: node,
      stride: in.stride,
      base: 0,
      where: where,
    ),
  }
}

function fromListGo<T>(rest: List<T>, acc: Vector<T>): Vector<T> {
  return match rest {
    [] => acc,
    [item, ...tail] => fromListGo(
      rest: tail,
      acc: push(onto: acc, item: item),
    ),
  }
}

function collapseRoot<T>(
  len: Int,
  stride: Int,
  root: Option<Node<T>>,
): Vector<T> {
  return match root {
    None => empty(),
    Some(node) => if (stride > 1 && len <= stride) {
      produce match node {
        Leaf(_) => Vector(len: len, stride: stride, root: Some(node)),
        Branch(slots) => match slots.s0 {
          Some(onlyChild) => collapseRoot(
            len: len,
            stride: exactDiv(left: stride, right: 16),
            root: Some(onlyChild),
          ),
          None => empty(),
        },
      }
    } else {
      produce Vector(len: len, stride: stride, root: Some(node))
    },
  }
}

function newPath<T>(stride: Int, item: T): Node<T> {
  if (stride == 1) {
    return Leaf(slots: slotsSingle(value: item))
  }
  let childStride = exactDiv(left: stride, right: 16)
  return Branch(slots: slotsSingle(value: newPath(stride: childStride, item: item)))
}

function nodeGet<T>(node: Node<T>, stride: Int, at: Int): Option<T> {
  return match node {
    Leaf(slots) => slotsGet(slots: slots, at: at),
    Branch(slots) => {
      let childIndex = exactDiv(left: at, right: stride)
      let childOffset = exactRem(left: at, right: stride)
      let childStride = exactDiv(left: stride, right: 16)
      produce match slotsGet(slots: slots, at: childIndex) {
        None => None,
        Some(child) => nodeGet(
          node: child,
          stride: childStride,
          at: childOffset,
        ),
      }
    },
  }
}

function nodeSet<T>(
  node: Node<T>,
  stride: Int,
  at: Int,
  value: T,
): Node<T> {
  return match node {
    Leaf(slots) => Leaf(slots: slotsSet(slots: slots, at: at, value: Some(value))),
    Branch(slots) => {
      let childIndex = exactDiv(left: at, right: stride)
      let childOffset = exactRem(left: at, right: stride)
      let childStride = exactDiv(left: stride, right: 16)
      let updatedChild = match slotsGet(slots: slots, at: childIndex) {
        None => panic("vector.set child invariant"),
        Some(child) => nodeSet(
          node: child,
          stride: childStride,
          at: childOffset,
          value: value,
        ),
      }
      produce Branch(slots: slotsSet(
        slots: slots,
        at: childIndex,
        value: Some(updatedChild),
      ))
    },
  }
}

function nodePush<T>(
  node: Node<T>,
  stride: Int,
  at: Int,
  item: T,
): Node<T> {
  return match node {
    Leaf(slots) => Leaf(slots: slotsSet(slots: slots, at: at, value: Some(item))),
    Branch(slots) => {
      let childIndex = exactDiv(left: at, right: stride)
      let childOffset = exactRem(left: at, right: stride)
      let childStride = exactDiv(left: stride, right: 16)
      let updatedChild = match slotsGet(slots: slots, at: childIndex) {
        None => newPath(stride: childStride, item: item),
        Some(child) => nodePush(
          node: child,
          stride: childStride,
          at: childOffset,
          item: item,
        ),
      }
      produce Branch(slots: slotsSet(
        slots: slots,
        at: childIndex,
        value: Some(updatedChild),
      ))
    },
  }
}

function nodePop<T>(
  node: Node<T>,
  stride: Int,
  at: Int,
): Option<Node<T>> {
  return match node {
    Leaf(slots) => {
      if (at == 0) {
        produce None
      } else {
        produce Some(Leaf(slots: slotsSet(slots: slots, at: at, value: None)))
      }
    },
    Branch(slots) => {
      let childIndex = exactDiv(left: at, right: stride)
      let childOffset = exactRem(left: at, right: stride)
      let childStride = exactDiv(left: stride, right: 16)
      let updatedChild = match slotsGet(slots: slots, at: childIndex) {
        None => panic("vector.pop child invariant"),
        Some(child) => nodePop(
          node: child,
          stride: childStride,
          at: childOffset,
        ),
      }
      let nextSlots = slotsSet(
        slots: slots,
        at: childIndex,
        value: updatedChild,
      )
      produce match updatedChild {
        None => if (childIndex == 0) {
          produce None
        } else {
          produce Some(Branch(slots: nextSlots))
        },
        Some(_) => Some(Branch(slots: nextSlots)),
      }
    },
  }
}

function nodeSlice<T>(
  node: Node<T>,
  stride: Int,
  base: Int,
  start: Int,
  end: Int,
  acc: Vector<T>,
): Vector<T> {
  let subtreeEnd = exactAdd(left: base, right: exactMul(left: stride, right: 16))
  if (subtreeEnd <= start || base >= end) {
    return acc
  }
  return match node {
    Leaf(slots) => leafSlice(
      slots: slots,
      base: base,
      start: start,
      end: end,
      acc: acc,
    ),
    Branch(slots) => {
      let childStride = exactDiv(left: stride, right: 16)
      produce branchSlice(
        slots: slots,
        stride: stride,
        childStride: childStride,
        base: base,
        start: start,
        end: end,
        index: 0,
        acc: acc,
      )
    },
  }
}

function leafSlice<T>(
  slots: Slots<T>,
  base: Int,
  start: Int,
  end: Int,
  acc: Vector<T>,
): Vector<T> {
  return leafSliceSlot(
    slots: slots,
    base: base,
    start: start,
    end: end,
    index: 0,
    acc: acc,
  )
}

function leafSliceSlot<T>(
  slots: Slots<T>,
  base: Int,
  start: Int,
  end: Int,
  index: Int,
  acc: Vector<T>,
): Vector<T> {
  if (index >= 16) {
    return acc
  }
  let pos = exactAdd(left: base, right: index)
  let nextAcc = if (pos >= start && pos < end) {
    produce match slotsGet(slots: slots, at: index) {
      None => acc,
      Some(item) => push(onto: acc, item: item),
    }
  } else {
    produce acc
  }
  return leafSliceSlot(
    slots: slots,
    base: base,
    start: start,
    end: end,
    index: exactAdd(left: index, right: 1),
    acc: nextAcc,
  )
}

function branchSlice<T>(
  slots: Slots<Node<T>>,
  stride: Int,
  childStride: Int,
  base: Int,
  start: Int,
  end: Int,
  index: Int,
  acc: Vector<T>,
): Vector<T> {
  if (index >= 16) {
    return acc
  }
  let childBase = exactAdd(left: base, right: exactMul(left: index, right: stride))
  let nextAcc = match slotsGet(slots: slots, at: index) {
    None => acc,
    Some(child) => nodeSlice(
      node: child,
      stride: childStride,
      base: childBase,
      start: start,
      end: end,
      acc: acc,
    ),
  }
  return branchSlice(
    slots: slots,
    stride: stride,
    childStride: childStride,
    base: base,
    start: start,
    end: end,
    index: exactAdd(left: index, right: 1),
    acc: nextAcc,
  )
}

function nodeMap<A, B>(
  node: Node<A>,
  transform: (item: A) => B,
): Node<B> {
  return match node {
    Leaf(slots) => Leaf(slots: slotsMap(slots: slots, transform: transform)),
    Branch(slots) => Branch(slots: slotsMap(
      slots: slots,
      transform: (child) => nodeMap(node: child, transform: transform),
    )),
  }
}

function nodeFold<T, S>(
  node: Node<T>,
  from: S,
  with: (accumulated: S, item: T) => S,
): S {
  return match node {
    Leaf(slots) => slotsFold(slots: slots, from: from, with: with),
    Branch(slots) => slotsFold(
      slots: slots,
      from: from,
      with: (accumulated, child) => nodeFold(
        node: child,
        from: accumulated,
        with: with,
      ),
    ),
  }
}

function nodeFoldRight<T, S>(
  node: Node<T>,
  from: S,
  with: (accumulated: S, item: T) => S,
): S {
  return match node {
    Leaf(slots) => slotsFoldRight(slots: slots, from: from, with: with),
    Branch(slots) => slotsFoldRight(
      slots: slots,
      from: from,
      with: (accumulated, child) => nodeFoldRight(
        node: child,
        from: accumulated,
        with: with,
      ),
    ),
  }
}

function nodeFindIndex<T>(
  node: Node<T>,
  stride: Int,
  base: Int,
  where: (item: T) => Filter,
): Option<Int> {
  return match node {
    Leaf(slots) => leafFindIndex(
      slots: slots,
      base: base,
      index: 0,
      where: where,
    ),
    Branch(slots) => branchFindIndex(
      slots: slots,
      stride: stride,
      childStride: exactDiv(left: stride, right: 16),
      base: base,
      index: 0,
      where: where,
    ),
  }
}

function leafFindIndex<T>(
  slots: Slots<T>,
  base: Int,
  index: Int,
  where: (item: T) => Filter,
): Option<Int> {
  if (index >= 16) {
    return None
  }
  return match slotsGet(slots: slots, at: index) {
    None => None,
    Some(item) => match where(item: item) {
      Keep => Some(exactAdd(left: base, right: index)),
      Drop => leafFindIndex(
        slots: slots,
        base: base,
        index: exactAdd(left: index, right: 1),
        where: where,
      ),
    },
  }
}

function branchFindIndex<T>(
  slots: Slots<Node<T>>,
  stride: Int,
  childStride: Int,
  base: Int,
  index: Int,
  where: (item: T) => Filter,
): Option<Int> {
  if (index >= 16) {
    return None
  }
  return match slotsGet(slots: slots, at: index) {
    None => None,
    Some(child) => {
      let childBase = exactAdd(
        left: base,
        right: exactMul(left: index, right: stride),
      )
      produce match nodeFindIndex(
        node: child,
        stride: childStride,
        base: childBase,
        where: where,
      ) {
        Some(found) => Some(found),
        None => branchFindIndex(
          slots: slots,
          stride: stride,
          childStride: childStride,
          base: base,
          index: exactAdd(left: index, right: 1),
          where: where,
        ),
      }
    },
  }
}

function slotsSingle<A>(value: A): Slots<A> {
  return Slots(
    s0: Some(value),
    s1: None,
    s2: None,
    s3: None,
    s4: None,
    s5: None,
    s6: None,
    s7: None,
    s8: None,
    s9: None,
    s10: None,
    s11: None,
    s12: None,
    s13: None,
    s14: None,
    s15: None,
  )
}

function slotsGet<A>(slots: Slots<A>, at: Int): Option<A> {
  return match at {
    0 => slots.s0,
    1 => slots.s1,
    2 => slots.s2,
    3 => slots.s3,
    4 => slots.s4,
    5 => slots.s5,
    6 => slots.s6,
    7 => slots.s7,
    8 => slots.s8,
    9 => slots.s9,
    10 => slots.s10,
    11 => slots.s11,
    12 => slots.s12,
    13 => slots.s13,
    14 => slots.s14,
    15 => slots.s15,
    _ => None,
  }
}

function slotsSet<A>(slots: Slots<A>, at: Int, value: Option<A>): Slots<A> {
  return match at {
    0 => Slots(s0: value, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    1 => Slots(s0: slots.s0, s1: value, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    2 => Slots(s0: slots.s0, s1: slots.s1, s2: value, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    3 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: value, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    4 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: value, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    5 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: value, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    6 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: value, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    7 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: value, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    8 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: value, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    9 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: value, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    10 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: value, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    11 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: value, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    12 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: value, s13: slots.s13, s14: slots.s14, s15: slots.s15),
    13 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: value, s14: slots.s14, s15: slots.s15),
    14 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: value, s15: slots.s15),
    15 => Slots(s0: slots.s0, s1: slots.s1, s2: slots.s2, s3: slots.s3, s4: slots.s4, s5: slots.s5, s6: slots.s6, s7: slots.s7, s8: slots.s8, s9: slots.s9, s10: slots.s10, s11: slots.s11, s12: slots.s12, s13: slots.s13, s14: slots.s14, s15: value),
    _ => panic("vector slot index out of range"),
  }
}

// POSIX walks and copies the same trie directly (no per-field label lookup).
// Copies reuse the constructor schemas they read, so values are identical.
extern "rt:uno/vector" for posix implements {
  get as get
  set as set
  pushWithin as pushWithin
  fold as fold
  slotsGet as slotsGet
  slotsSet as slotsSet
}

function mapOpt<A, B>(item: Option<A>, transform: (item: A) => B): Option<B> {
  return match item {
    None => None,
    Some(value) => Some(transform(item: value)),
  }
}

function slotsMap<A, B>(
  slots: Slots<A>,
  transform: (item: A) => B,
): Slots<B> {
  let r0 = mapOpt(item: slots.s0, transform: transform)
  let r1 = mapOpt(item: slots.s1, transform: transform)
  let r2 = mapOpt(item: slots.s2, transform: transform)
  let r3 = mapOpt(item: slots.s3, transform: transform)
  let r4 = mapOpt(item: slots.s4, transform: transform)
  let r5 = mapOpt(item: slots.s5, transform: transform)
  let r6 = mapOpt(item: slots.s6, transform: transform)
  let r7 = mapOpt(item: slots.s7, transform: transform)
  let r8 = mapOpt(item: slots.s8, transform: transform)
  let r9 = mapOpt(item: slots.s9, transform: transform)
  let r10 = mapOpt(item: slots.s10, transform: transform)
  let r11 = mapOpt(item: slots.s11, transform: transform)
  let r12 = mapOpt(item: slots.s12, transform: transform)
  let r13 = mapOpt(item: slots.s13, transform: transform)
  let r14 = mapOpt(item: slots.s14, transform: transform)
  let r15 = mapOpt(item: slots.s15, transform: transform)
  return Slots(
    s0: r0,
    s1: r1,
    s2: r2,
    s3: r3,
    s4: r4,
    s5: r5,
    s6: r6,
    s7: r7,
    s8: r8,
    s9: r9,
    s10: r10,
    s11: r11,
    s12: r12,
    s13: r13,
    s14: r14,
    s15: r15,
  )
}

function foldOpt<A, S>(
  item: Option<A>,
  acc: S,
  with: (accumulated: S, item: A) => S,
): S {
  return match item {
    None => acc,
    Some(value) => with(accumulated: acc, item: value),
  }
}

function slotsFold<A, S>(
  slots: Slots<A>,
  from: S,
  with: (accumulated: S, item: A) => S,
): S {
  let a0 = foldOpt(item: slots.s0, acc: from, with: with)
  let a1 = foldOpt(item: slots.s1, acc: a0, with: with)
  let a2 = foldOpt(item: slots.s2, acc: a1, with: with)
  let a3 = foldOpt(item: slots.s3, acc: a2, with: with)
  let a4 = foldOpt(item: slots.s4, acc: a3, with: with)
  let a5 = foldOpt(item: slots.s5, acc: a4, with: with)
  let a6 = foldOpt(item: slots.s6, acc: a5, with: with)
  let a7 = foldOpt(item: slots.s7, acc: a6, with: with)
  let a8 = foldOpt(item: slots.s8, acc: a7, with: with)
  let a9 = foldOpt(item: slots.s9, acc: a8, with: with)
  let a10 = foldOpt(item: slots.s10, acc: a9, with: with)
  let a11 = foldOpt(item: slots.s11, acc: a10, with: with)
  let a12 = foldOpt(item: slots.s12, acc: a11, with: with)
  let a13 = foldOpt(item: slots.s13, acc: a12, with: with)
  let a14 = foldOpt(item: slots.s14, acc: a13, with: with)
  return foldOpt(item: slots.s15, acc: a14, with: with)
}

function slotsFoldRight<A, S>(
  slots: Slots<A>,
  from: S,
  with: (accumulated: S, item: A) => S,
): S {
  let a15 = foldOpt(item: slots.s15, acc: from, with: with)
  let a14 = foldOpt(item: slots.s14, acc: a15, with: with)
  let a13 = foldOpt(item: slots.s13, acc: a14, with: with)
  let a12 = foldOpt(item: slots.s12, acc: a13, with: with)
  let a11 = foldOpt(item: slots.s11, acc: a12, with: with)
  let a10 = foldOpt(item: slots.s10, acc: a11, with: with)
  let a9 = foldOpt(item: slots.s9, acc: a10, with: with)
  let a8 = foldOpt(item: slots.s8, acc: a9, with: with)
  let a7 = foldOpt(item: slots.s7, acc: a8, with: with)
  let a6 = foldOpt(item: slots.s6, acc: a7, with: with)
  let a5 = foldOpt(item: slots.s5, acc: a6, with: with)
  let a4 = foldOpt(item: slots.s4, acc: a5, with: with)
  let a3 = foldOpt(item: slots.s3, acc: a4, with: with)
  let a2 = foldOpt(item: slots.s2, acc: a3, with: with)
  let a1 = foldOpt(item: slots.s1, acc: a2, with: with)
  return foldOpt(item: slots.s0, acc: a1, with: with)
}

function clampIndex(value: Int, maximum: Int): Int {
  if (value < 0) {
    return 0
  }
  if (value > maximum) {
    return maximum
  }
  return value
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("vector integer addition invariant"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("vector integer subtraction invariant"),
  }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right {
    Ok(value) => value,
    Err(_) => panic("vector integer multiplication invariant"),
  }
}

function exactDiv(left: Int, right: Int): Int {
  return match left / right {
    Ok(value) => value,
    Err(_) => panic("vector integer division invariant"),
  }
}

function exactRem(left: Int, right: Int): Int {
  return match left % right {
    Ok(value) => value,
    Err(_) => panic("vector integer remainder invariant"),
  }
}
