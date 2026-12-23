# A checked collection proof: reversing twice

`reverseTwice(items: List<Int>)` says that reversing a list twice returns the
original list for **every** `List<Int>`. The final proof is three displayed
steps: reverse a prepended head, reverse a one-item append, then apply the
induction hypothesis to the strict tail.

```sh
uno prove --entry src/main.uno --target posix \
  --laws proofs/list.laws.uno --proofs proofs/list.proofs.uno
```

The gate proves seven laws: four supporting stdlib lemmas and three laws in
the external root. All code blocks below are snapshots of the linked,
authoritative files; the compiler reads those files, not this document.

## Public production behavior

[`uno:list`](../lib/std/uno/list.uno) retains its normal public API. Its
reverse-relevant source delegates to a file-backed worker; other traversal
and sort functions continue below this slice in the same file.

```uno
// uno:list — list operations.

import { type Filter, Keep, Drop, type Ordering, Less, Equal, Greater } from "uno:core"
import "uno:internal/list_impl" as impl

export function prepend<T>(item: T, onto: List<T>): List<T> {
  return impl.prepend(item: item, onto: onto)
}

/// Unary view — `of` reads as "head of list" / "length of list".
export function head<T>(of: List<T>): Option<T> {
  return match of {
    [] => None,
    [x, ..._] => Some(x),
  }
}

export function length<T>(of: List<T>): Result<Int, ArithError> {
  return Ok(impl.length(of: of))
}

export function append<T>(item: T, onto: List<T>): List<T> {
  return impl.append(item: item, onto: onto)
}

export function reverse<T>(of: List<T>): List<T> {
  return impl.reverse(of: of)
}
```

## Internal production worker

[`list_impl.uno`](../lib/std/uno/internal/list_impl.uno) is the only owner of the
`rt:uno/list` declarations and target web mapping. `prepend` is cons;
`append` adds **one item at the end** (snoc). `reverseGo` is the real
self-tail-recursive worker. It is exported from this file so the standard
library's law module can inspect it, but it is not exported by the public
`uno:list` module, and importing it from outside the standard library is E0318.

```uno
// Internal List implementation shared by the public API and proof companions.
// Only standard-library modules may import `uno:internal/list_impl`; programs use
// the supported `uno:list` API.

extern "rt:uno/list" {
  function prepend as nativePrepend<T>(item: T, onto: List<T>): List<T>
  function append as nativeAppend<T>(item: T, onto: List<T>): List<T>
  function length as nativeLength<T>(of: List<T>): Int
}

function rawPrepend<T>(item: T, onto: List<T>): List<T> {
  return nativePrepend(item: item, onto: onto)
}

function rawAppend<T>(item: T, onto: List<T>): List<T> {
  return nativeAppend(item: item, onto: onto)
}

function rawReverse<T>(of: List<T>): List<T> {
  return reverseGo(rest: of, acc: [])
}

function rawLength<T>(of: List<T>): Int {
  return nativeLength(of: of)
}

extern "./list_shim.mjs" for web implements {
  prepend as rawPrepend
  append as rawAppend
  reverse as rawReverse
  length as rawLength
}

export function prepend<T>(item: T, onto: List<T>): List<T> {
  return rawPrepend(item: item, onto: onto)
}

export function append<T>(item: T, onto: List<T>): List<T> {
  return rawAppend(item: item, onto: onto)
}

export function reverse<T>(of: List<T>): List<T> {
  return rawReverse(of: of)
}

export function length<T>(of: List<T>): Int {
  return rawLength(of: of)
}

export function reverseGo<T>(rest: List<T>, acc: List<T>): List<T> {
  return match rest {
    [] => acc,
    [x, ...xs] => reverseGo(rest: xs, acc: prepend(item: x, onto: acc)),
  }
}
```

## Supporting law statements

These are all statements in
[`list.laws.uno`](../lib/std/uno/list.laws.uno). The two accumulator lemmas
name the internal worker; the next two describe the public `reverse` behavior.

```uno
// Source-level laws for the production List implementation. The worker stays
// outside the public `uno:list` API; these are erased proof declarations.

import { type List } from "uno:core"
import "uno:list" as list
import "uno:internal/list_impl" as impl

export law reverseGoSnoc(rest: List<Int>, item: Int, acc: List<Int>):
  impl.reverseGo(rest: rest, acc: list.append(item: item, onto: acc))
  == list.append(item: item, onto: impl.reverseGo(rest: rest, acc: acc))

export law reverseGoAppend(item: Int, rest: List<Int>, acc: List<Int>):
  impl.reverseGo(rest: list.append(item: item, onto: rest), acc: acc)
  == list.prepend(item: item, onto: impl.reverseGo(rest: rest, acc: acc))

export law reversePrepend(item: Int, rest: List<Int>):
  list.reverse(of: list.prepend(item: item, onto: rest))
  == list.append(item: item, onto: list.reverse(of: rest))

export law reverseAppend(item: Int, rest: List<Int>):
  list.reverse(of: list.append(item: item, onto: rest))
  == list.prepend(item: item, onto: list.reverse(of: rest))
```

## Supporting proof evidence

These are all proofs in
[`list.proofs.uno`](../lib/std/uno/list.proofs.uno). Both accumulator
proofs split `rest` into empty and cons cases, recurse only on the strict
tail, and show every intermediate equality. The public lemmas specialize
them without re-proving the worker.

```uno
// Checked evidence for the production List laws in list.laws.uno.

import { type List } from "uno:core"
import "file:./list.laws.uno" as laws
import "uno:list" as list
import "uno:internal/list_impl" as impl

proof laws.reverseGoSnoc(rest: List<Int>, item: Int, acc: List<Int>) {
  match rest {
    [] => by definition,
    [head, ...tail] => calc {
      impl.reverseGo(rest: rest, acc: list.append(item: item, onto: acc))
      == impl.reverseGo(
        rest: tail,
        acc: list.prepend(item: head, onto: list.append(item: item, onto: acc)),
      ) by definition
      == impl.reverseGo(
        rest: tail,
        acc: list.append(item: item, onto: list.prepend(item: head, onto: acc)),
      ) by definition
      == list.append(
        item: item,
        onto: impl.reverseGo(rest: tail, acc: list.prepend(item: head, onto: acc)),
      ) by laws.reverseGoSnoc(
        rest: tail,
        item: item,
        acc: list.prepend(item: head, onto: acc),
      )
      == list.append(item: item, onto: impl.reverseGo(rest: rest, acc: acc))
        by definition
    }
  }
}

proof laws.reverseGoAppend(item: Int, rest: List<Int>, acc: List<Int>) {
  match rest {
    [] => by definition,
    [head, ...tail] => calc {
      impl.reverseGo(rest: list.append(item: item, onto: rest), acc: acc)
      == impl.reverseGo(
        rest: list.append(item: item, onto: tail),
        acc: list.prepend(item: head, onto: acc),
      ) by definition
      == list.prepend(
        item: item,
        onto: impl.reverseGo(rest: tail, acc: list.prepend(item: head, onto: acc)),
      ) by laws.reverseGoAppend(
        item: item,
        rest: tail,
        acc: list.prepend(item: head, onto: acc),
      )
      == list.prepend(item: item, onto: impl.reverseGo(rest: rest, acc: acc))
        by definition
    }
  }
}

proof laws.reversePrepend(item: Int, rest: List<Int>) {
  by laws.reverseGoSnoc(rest: rest, item: item, acc: [])
}

proof laws.reverseAppend(item: Int, rest: List<Int>) {
  by laws.reverseGoAppend(item: item, rest: rest, acc: [])
}
```

## External law root

The complete [`proofs/list.laws.uno`](../proofs/list.laws.uno) imports those
stdlib obligations and adds the user-facing theorem:

```uno
// Laws for the production uno:list wrappers and Uno's specified source List
// constructor semantics. These do not establish native/web runtime fidelity.

import { type List } from "uno:core"
import "file:../lib/std/uno/list.laws.uno" as listLaws
import "uno:list" as list

export law prependHead(value: Int, rest: List<Int>):
  list.head(of: list.prepend(item: value, onto: rest)) == Some(value)

export law prependTail(value: Int, rest: List<Int>):
  list.tail(of: list.prepend(item: value, onto: rest)) == Some(rest)

export law reverseTwice(items: List<Int>):
  list.reverse(of: list.reverse(of: items)) == items
```

## External proof root

The complete [`proofs/list.proofs.uno`](../proofs/list.proofs.uno) imports the
supporting evidence and gives the final short induction:

```uno
// Proofs for production uno:list wrappers against the specified source List
// semantics. Runtime/backend correspondence remains a separate assurance.

import { type List } from "uno:core"
import "file:./list.laws.uno" as laws
import "file:../lib/std/uno/list.laws.uno" as listLaws
import "file:../lib/std/uno/list.proofs.uno" as listProofs
import "uno:list" as list

proof laws.prependHead(value: Int, rest: List<Int>) {
  by definition
}

proof laws.prependTail(value: Int, rest: List<Int>) {
  by definition
}

proof laws.reverseTwice(items: List<Int>) {
  match items {
    [] => by definition,
    [head, ...tail] => calc {
      list.reverse(of: list.reverse(of: items))
      == list.reverse(of: list.append(item: head, onto: list.reverse(of: tail)))
        by congruence(using: listLaws.reversePrepend(item: head, rest: tail))
      == list.prepend(item: head, onto: list.reverse(of: list.reverse(of: tail)))
        by listLaws.reverseAppend(item: head, rest: list.reverse(of: tail))
      == list.prepend(item: head, onto: tail)
        by congruence(using: laws.reverseTwice(items: tail))
    }
  }
}
```

## Reading the proof

| Fact | Reason |
|---|---|
| `reverseGoSnoc` | A snoc in the accumulator remains a snoc in the result. |
| `reverseGoAppend` | Reversing a one-item append puts that item first. |
| `reversePrepend` | Specializes `reverseGoSnoc` to public `reverse`. |
| `reverseAppend` | Specializes `reverseGoAppend` to public `reverse`. |
| `reverseTwice` | Uses both public lemmas, then induction on `tail`. |

The non-obvious `by definition` step uses the specified sequence equation
`prepend(head, append(item, acc)) == append(item, prepend(head, acc))`:
normalization moves snoc across a **known** cons prefix and leaves an unknown
symbolic tail opaque. Each `calc` reason is checked separately; named lemmas
are proved before use. The verifier rejects a nondecreasing proof call and a
false claim that snoc always changes a list's head.

**Assurance boundary:** these are source-function laws under Uno's specified
List sequence semantics, conditional on successful module initialization.
They use no user axioms. They do not establish that POSIX native primitives,
the web list shim, generated LLVM/JavaScript, or a host toolchain preserve
those semantics. Whole-module and `implements` web replacements are excluded
from source proof eligibility.
