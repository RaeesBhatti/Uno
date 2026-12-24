# Host extern declarations

`extern` imports host facilities using the ABI selected by the compilation
target. It does not name the host language separately:

- Web externs import ECMAScript module exports.
- POSIX externs include C headers and use Clang's C ABI for the selected target
  triple.

Target implementations replace a checked Uno fallback while retaining that
fallback as the single public contract:

```uno
function hostValue(value: Int): Int {
  return value
}

extern "./host.h" for posix implements {
  host_value as hostValue
}
```

Direct POSIX declarations expose the minimal raw facilities needed by a Uno
wrapper:

```uno
extern "./host.h" for posix {
  type "host_token" as Token
  type "host_handle" as =Handle
  constant "HOST_TOKEN" as hostToken: Token
  function "host_open" as open(seed: Int): =Handle
  function "host_close" as close(handle: =Handle): Int
}
```

Everything remains private unless an ordinary Uno wrapper is exported.
Imported types are opaque: they have no Uno constructor or fields and cannot
be coerced to or from `Int`. `type ... as =Handle` additionally makes ownership
linear, so the checker requires every returned handle to be consumed exactly
once. A constant cannot have a linear type because reading it twice would
duplicate ownership.

A raw type may be shared deliberately without exporting a constructor or a
conversion:

```uno
// posix:ffi/descriptor
extern "<unistd.h>" for posix {
  export type "int" as =Descriptor
}

// another POSIX module
import { type =Descriptor } from "posix:ffi/descriptor"
```

The import retains the defining module's nominal identity, linearity, and exact
C spelling. It is usable only as an ABI type in direct POSIX extern declarations
and as an opaque value in ordinary Uno ownership wrappers.

Clang compiles a focused generated translation unit containing only the named
header and declarations. It verifies exact function prototypes and constant
categories for the selected target. Opaque values preserve their host word bits
inside the private ABI adapter; they are not represented as Uno ADTs.

Raw host APIs remain raw and can be wrapped in ordinary Uno without asking the
compiler to invent a `Result`, an error policy, or an ownership policy:

```uno
extern "./buffer_host.h" for posix {
  type "int" as =FileDescriptor
  type "size_t" as HostSize(value: Int)
  type "ssize_t" as HostSignedSize(value: Int)
  type "void *" as =Storage {
    null as isNull(of: *Storage): Bool
  }

  variable "errno" as hostErrno: Int

  function "malloc" as allocate(capacity: HostSize): =Storage
  function "read" as read(
    descriptor: *=FileDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "close" as close(descriptor: =FileDescriptor): Int
  function "free" as release(storage: =Storage): void
}
```

`malloc` still needs ordinary Uno policy around it: reserve the exact byte
count before calling it, branch on `isNull(of: *storage)` while preserving the
sole owner, and pair every success/error path with either consuming adoption or
`free` plus reservation release. The extern declaration itself cannot invent
those transitions.

## Caller-owned C storage

Opaque host values are one-word values. C APIs that receive an address at which
to write a struct, scalar, or array instead use an explicit `storage`
declaration. Storage is always private and linear; its block names every
permitted construction, access, and lifetime operation:

```uno
extern "<time.h>" for posix {
  type "int" as CInt(value: Int)
  type "time_t" as Time(value: Int)
  type "long" as CLong(value: Int)

  storage "struct timespec" as =Timespec {
    zeroed as makeTimespec(): =Timespec
    get "tv_sec" as seconds(of: *Timespec): Time
    set "tv_sec" as setSeconds(of: *Timespec, to: Time): void
    get "tv_nsec" as nanoseconds(of: *Timespec): CLong
    set "tv_nsec" as setNanoseconds(of: *Timespec, to: CLong): void
    end as releaseTimespec(of: =Timespec): void
  }

  variable "errno" as hostErrno: CInt
  function "clock_gettime" as clockGetTime(
    clock: CInt,
    output: *Timespec,
  ): CInt
}
```

`zeroed` explicitly allocates one compiler-accounted object and initializes
every byte to zero. It does not invoke a C initializer. Allocation rejects a
negative capacity, size multiplication overflow, and the configured Uno heap
limit, and allocation failure is loud under the same rule as a Uno aggregate.

When Uno owns a private host struct rather than importing its definition from
a header, the same storage declaration owns its complete typed layout:

```uno
extern "<stdint.h>" for posix {}

extern "<stddef.h>" for posix {
  type "int32_t" as HostI32(value: Int)
  type "void *" as HostPointer

  storage "struct request_context" as =RequestContext {
    layout {
      "status": HostI32,
      "payload": HostPointer,
    }
    zeroed as makeRequestContext(): =RequestContext
    set "status" as setStatus(of: *RequestContext, to: HostI32): void
    end as endRequestContext(of: =RequestContext): void
  }
}
```

An empty direct POSIX block is an explicit header import. The native emitter
de-duplicates and emits all such literal module headers before any generated
layout or adapter. A layout is available only on fixed linear storage, must be
non-empty, and each unique C member names one exact non-linear raw host type.
Its zeroed constructor and consuming end remain mandatory. Field access through
that storage or a matching pointer view must name the schema member with the
same underlying C spelling; fixed numeric slots are not allowed.

`*storage` lends the address of that C object to exactly one synchronous call.
The host cannot retain the address. `get` and `set` are the only permitted
dereferences; a quoted selector is one literal C member, `value` is the complete
scalar object, and an integer selector is one fixed array slot. Clang validates
the selected member or slot and its exact C type.

`end` consumes the backing storage. It does not run a C resource destructor.
When a C type has an initialization protocol, ordinary linear Uno types encode
the initialized state and explicitly call the C destroy operation before
ending the storage:

```uno
type =FileActions = FileActions(storage: =FileActionsStorage)

function release(actions: =FileActions): Int {
  let FileActions(=storage) = actions
  let status = hostDestroy(actions: *storage)
  releaseFileActionsStorage(of: storage)
  return status.value
}
```

Fixed C arrays name their accessible slots literally:

```uno
storage "int[2]" as =PipeSlots {
  zeroed as makePipeSlots(): =PipeSlots
  get 0 as readSlot(of: *PipeSlots): CInt
  get 1 as writeSlot(of: *PipeSlots): CInt
  end as releasePipeSlots(of: =PipeSlots): void
}
```

No source-level pointer arithmetic or unchecked dynamic fixed-array index is
introduced.

### Owned dynamic arrays

Dynamic storage spells the C element type followed by `array`. Its `zeroed`
constructor receives the capacity explicitly. Indexed operations check the
stored capacity before accessing the element and fail loudly when it is out of
range; they do not construct a `Result` or choose an application error policy.

```uno
extern "<stdlib.h>" for posix {
  type "char *" as =OwnedCString

  storage "char *" array as =CStringArray {
    zeroed as allocateCStringArray(capacity: Int): =CStringArray
    set index as putCString(
      of: *CStringArray,
      index: Int,
      value: =OwnedCString,
    ): void
    take index as takeCString(
      of: *CStringArray,
      index: Int,
    ): =OwnedCString
    end as releaseCStringArray(of: =CStringArray): void
  }
}
```

The allocation is zero-filled, so a capacity of `arguments + 1` has an explicit
null terminator until the last slot. A `set index` with a linear pointer consumes
that owner into the array. `take index` is valid only for a linear pointer
element: it returns the owner and clears the slot in one indivisible operation.
The private Uno wrapper records its logical length, fills each empty slot once,
takes every owned slot after the host call, and only then ends the array. The
compiler does not marshal a `List<String>`, call `strdup`, retry, read `errno`,
or free pointed-to elements implicitly.

An imported `char **environ` is not owned storage. It uses a separate
non-owning view with indexed read as its only operation:

```uno
extern "<unistd.h>" for posix {
  type "char *" as CStringPointer

  view "char **" as EnvironmentView {
    get index as entry(
      of: EnvironmentView,
      index: Int,
    ): CStringPointer
  }

  variable "environ" as environment: EnvironmentView
}
```

A view has no `zeroed`, `set`, `take`, or `end`, and its element type must be
non-linear. It conveys neither ownership nor capacity. Code reads one raw
element at a time, stops at `NULL`, and explicitly duplicates any selected
string into owned storage. The indexed primitive rejects negative indices and
address arithmetic overflow, but the host's null-termination contract is the
only bound. A synchronous `*String` borrow is never stored in an owned array.

`HostSize(value: n)` and `result.value` are explicit construction and
observation of a one-word integral host scalar; they compile to identity
transport and Clang rejects a non-integral C type. `=Storage` stays opaque and
linear. `NULL` observations and `errno` reads are explicit host operations; a
`variable` is read each time its Uno name is evaluated, whereas a `constant`
denotes the selected C constant expression.

The `*` is valid only on a direct parameter in a POSIX extern and on the
corresponding named-local call argument. It means “borrow this host value for
this synchronous call without consuming its Uno ownership.” It does not
dereference, allocate, convert, retry, inspect `errno`, or change the C ABI.
`destination: *Storage` still has exact C type `void *`, not `void **`;
`descriptor: *=FileDescriptor` still has exact C type `int`, not `int *`.
The borrow cannot be stored in a Uno value or returned, and the checker rejects
omitted `*`, extra `*`, temporary expressions, and non-extern uses.

`*String` contributes one synchronous `const char *` view of the string
contents. It does not scan for embedded NUL bytes; Uno code must validate that
contract before calling a C API that treats NUL as a terminator.

`*Bytes` is the corresponding immutable byte-content view. It contributes one
`const void *` argument and never inserts a length; an API that needs a length
must declare and receive it as a separate explicit host scalar. Likewise, an
imported `void *` storage value may be borrowed into a header parameter whose
type is a more specific C object pointer. Clang validates the generated call;
no cast, allocation, or copy is observable in Uno.

This makes scalar host authorities linear without pretending they are C
pointers:

```uno
import { type =Storage } from "uno:ffi/storage"
import { type HostSignedSize, type HostSize } from "posix:ffi/memory"

extern "<unistd.h>" for posix {
  type "int" as =FileDescriptor
  type "int" as HostStatus(value: Int)
  function "read" as read(
    descriptor: *=FileDescriptor,
    destination: *Storage,
    capacity: HostSize,
  ): HostSignedSize
  function "close" as close(descriptor: =FileDescriptor): HostStatus
}
```

`read(descriptor: *descriptor, ...)` preserves the descriptor. `close`
consumes it, so later use is a compile-time error. The two sigils stay visible:
`=` identifies the owned type and `*` identifies this particular use as a
borrow.

Ownership is then visible ordinary Uno. A private linear `=Buffer` pairs the
non-null `=Storage` owner with its exact `=Reservation`; its consuming release
function calls `free` and releases the reservation exactly once. The wrapper
itself decides capacity bounds, when to snapshot `errno`, whether to retry
`EINTR`, how much of the initialized prefix becomes `Bytes`, and how errors
enter the public domain ADT.

Malloc-backed input buffers can transfer their allocation into immutable
`Bytes` without copying. The state transition remains explicit in Uno:

```uno
type =ReadBuffer = ReadBuffer(
  storage: =Storage,
  reservation: =Reservation,
  capacity: Int,
)

function freezeReadBuffer(
  buffer: =ReadBuffer,
  initializedBytes: Int,
): Bytes {
  let ReadBuffer(=storage, =reservation, capacity) = buffer
  let allocatedBytes = match capacity + 1 {
    Ok(value) => value,
    Err(_) => panic("buffer allocation size overflow"),
  }
  if (initializedBytes < 0 || initializedBytes >= allocatedBytes) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("initialized bytes exceed buffer capacity")
  }
  hostFill(
    destination: *storage atBytes initializedBytes,
    value: CInt(value: 0),
    count: HostSize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initializedBytes,
    reservation: reservation,
  )
}
```

Allocation reserves `capacity + 1` bytes from the managed budget before calling
`malloc`, because a valid `Bytes` value may later be validated and observed as
a Uno `String`, whose native backing is NUL-terminated. The host read receives
only the logical `capacity`; freezing visibly writes the terminator, consumes
both linear owners, and transfers the external charge into the immutable ARC
`Bytes` backing. Error and EOF paths consume the same owners by calling `free`
and releasing the reservation. There is no implicit retry, errno mapping,
allocation, terminator write, or copy in `*storage`.

`bytes.adoptStorage` is the public consuming transition over a private compiler
representation primitive. It accepts only a live malloc-compatible `=Storage`,
an unforgeable active `=Reservation`, and an initialized prefix strictly within
the reserved allocation. It verifies the explicit NUL byte, atomically consumes
the reservation, and arranges for the ARC backing destructor to call `free`
exactly once. Borrowed storage such as `argv` cannot use this operation and must
still be copied.

Linearity describes ownership, not the spelling of a C typedef. An owned file,
pipe, or terminal descriptor is linear because exactly one path must eventually
close it. `STDOUT_FILENO` and `STDERR_FILENO` are borrowed process-global
descriptors, so their imported values remain copyable and the program never
claims ownership of them. A process PID likewise remains a copyable identity
inside the linear `Process` capability: operations can observe that identity,
while only the outer capability grants signaling and reaping authority. This
avoids pretending that every host integer has resource ownership.

Borrowed call-only views and errno failures are declared inside `extern`; the
ordinary Uno signature stays free of host pointers and lengths:

```uno
extern "<unistd.h>" for posix {
  type "int" as Descriptor
  function "write" as hostWrite(
    descriptor: Descriptor,
    contents: Bytes,
  ): Result<Int, Int> where {
    contents: borrowedBytes
    return: "ssize_t"
    failure: negative(errno)
  }
}
```

`borrowedBytes` projects one `Bytes` value to `const void *, size_t` for the
duration of exactly one C call. `borrowedCString` projects `String` to
`const char *` and rejects embedded NUL with `Err(EINVAL)` before calling C.
Neither pointer can be returned, stored, or observed by Uno.

The failure predicates are `negative(errno)`, `minusOne(errno)`,
`nonzero(errno)`, and `null(errno)`. A generated adapter performs one foreign
call, snapshots `errno` immediately, then constructs `Err(savedErrno)` or
`Ok(value)`. It never retries or loops implicitly. Such declarations use the
private boundary type `Result<T, Int>`; exported Uno wrappers should translate
the integer into their domain error ADT. `return: "ssize_t"` supplies the exact
C return spelling used in Clang's prototype assertion while `T` remains the
public Uno success type.

`negative` and `minusOne` accept `Int` or an imported opaque success type,
including a linear opaque type. For an opaque success, the generated C adapter
statically asserts that the header's return typedef is integral; pointer and
floating-point typedefs are rejected at C compile time. `nonzero` remains
`Int`-only, while `null` requires an opaque success type.

One fixed-size, trailing C output pointer can be projected into a local Uno
product without exposing a pointer or C layout to ordinary source:

```uno
type FileStatus = FileStatus(regular: Bool, size: Int) // private: see below

extern "<sys/stat.h>" for posix {
  type "int" as CInt(value: Int)
  function "fstat" as inspectFile(
    descriptor: CInt,
  ): Result<FileStatus, Int> where {
    return: "int"
    output: pod("struct stat", maximumBytes: 512) {
      size: "st_size"
      regular: "st_mode" using "S_ISREG"
    }
    failure: nonzero(errno)
  }
}
```

This form is deliberately narrow. It requires an explicit C `int` status,
`nonzero(errno)`, and a local, non-linear, single-constructor result whose
fields are only `Int` or `Bool`. Because C chooses those field types, this
unexported shape is the one place a user type may store a `Bool`. Exporting it,
or naming it in an exported type, function or value, is E0410, so convert it to a
domain type before it leaves the module. Member and optional unary macro names are C
identifiers, not expressions; a macro is valid only for a `Bool` field. The
adapter allocates at most `maximumBytes` on its stack, calls the function once
with exactly one trailing pointer, snapshots `errno` immediately, and only on
success copies the selected scalars into an ordinary Uno record. Mapping order
does not affect the Uno constructor's declaration order.

Clang asserts the complete function prototype, output size bound, member
existence/category/size, and macro invocation. The output pointer cannot be
returned, retained, indexed, or named by Uno code.

## Deliberate initial boundary

The direct C ABI currently accepts:

- Uno `Int` ↔ exact C `int64_t`
- Uno `Bool` ↔ exact C `bool`
- Uno `Float` ↔ exact C `double`
- Uno `void` ↔ C `void`. A C function that returns a value must declare its type,
  so that callers handle it (E0423); declaring it `void` fails the native build.
  `memcpy`, `memmove` and `memset` may be declared `void`, because their result
  is their first argument
- Imported opaque integer, enum, or pointer-sized typedefs
- Transparent one-word integral host scalars with explicit `Int` construction
  and observation
- Integral, Boolean, floating-point, and opaque typed constants
- Host variables read explicitly at each source use
- Scoped `*` borrowing of an imported host value for one synchronous call
- Linear caller-owned scalar, struct, fixed-array, and bounded dynamic-array
  storage with explicitly declared zeroed/get/set/take/address/end operations
- Exact imported C function-pointer types with explicit symbol/call/end
  operations; `symbol` interprets one already-checked `dlsym` address and does
  not perform lookup, null checking, error translation, or library lifetime
  management
- Program-lifetime static callback addresses (`callback`) implemented by
  private, non-generic, capture-free top-level Uno functions whose ABI contains
  only non-managed scalars or imported host observations, plus compiler-verified
  foreign-thread callbacks (`thread callback`) whose transitive call graph is
  restricted to host-only operations with no managed allocation or panics
- Typed `view` / `mutable view` pointers with declared `get`/`set`/`offset`/`interpret`
  operations and non-owning storage `address` views
- Fixed-signature and `variadic` C functions, with Clang prototype assertions
  and `-Werror=conversion` scalar-conversion checking on direct calls
- Call-scoped borrowed `String` and `Bytes` parameters, including runtime
  bounds-checked byte offsets (`*value atBytes offset`)
- Scalar or opaque `Result<T, Int>` returns with an immediate errno snapshot
- One bounded trailing POD output projected to a local `Int`/`Bool` product

Functions must be synchronous and non-generic. Type and constant declarations
must precede function declarations in a direct POSIX block.

The compiler still rejects unions, arbitrary pointer casts or unchecked
dereference, retained storage borrows, managed callback arguments/results,
dynamic callback closures, and values wider than one host word. Ordinary
`callback` declarations remain synchronous on the invoking Uno thread; only
`thread callback` declarations may be entered from a foreign thread. A storage
`address` is non-owning; ordinary Uno must keep the linear owner alive while
the view is in use and visibly unregister any host reference before `end`.
