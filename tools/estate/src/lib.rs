// SPDX-License-Identifier: MPL-2.0
//! `estate`: estate housekeeping without scripting.
//!
//! The first command is a read-only inventory of local git clones. It reads
//! each clone with `git` and asks GitHub about it through `gh api` (REST only),
//! using the caller's own `gh` login, so the tool stores no token.

pub mod lookup;
pub mod remote;
pub mod report;
pub mod rulesets;
pub mod scan;
