// Shared raw child-process identity for POSIX host boundaries.
//
// The value is opaque and non-linear because observation is copyable at the
// host ABI. Ordinary public process authority remains the linear `Process`
// ADT in posix:process; no standard-library API reveals this raw identity.

extern "<sys/types.h>" for posix {
  export type "pid_t" as ProcessIdentity
}
