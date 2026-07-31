//! Native runtime root — included by generated programs via `#[path]`.

#![allow(dead_code, unused_imports, clippy::all)]

#[path = "value.rs"]
mod value;
#[path = "shims.rs"]
mod shims;
#[path = "native_api.rs"]
mod native_api;

pub use native_api::*;
pub use shims::*;
pub use value::*;
