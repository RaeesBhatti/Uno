// posix:ffi/descriptor — shared nominal identity for owned POSIX descriptors.
//
// The C spelling is exported only so sibling POSIX modules can use this exact
// opaque host identity in direct extern declarations. It is deliberately not
// linear: ordinary Uno File/Stream/TerminalControl ADTs carry exactly-once
// authority, while this unconstructable raw value can be passed to the host or
// moved between those private wrappers without pretending that `-1` owns a
// resource.

extern "<unistd.h>" for posix {
  export type "int" as RawDescriptor
}
