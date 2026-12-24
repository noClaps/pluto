//! The parts of Pluto that may lag slightly behind typing: finding files, searching them, and comparing with git.

pub mod code;
mod ffi;
pub mod files;
pub mod git;
mod grammars;
mod install;
pub mod markdown;
pub mod search;
mod server;
