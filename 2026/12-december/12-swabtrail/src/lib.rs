//! Swabtrail: how much of a ward's antimicrobial-resistant colonisation is
//! patient-to-patient spread, who picked it up where, and which screening
//! policy would prevent the most for the money.
#![forbid(unsafe_code)]

pub mod data;
pub mod exact;
pub mod filter;
pub mod fit;
pub mod model;
pub mod numeric;
pub mod policy;
pub mod report;
pub mod scan;
pub mod sha256;
pub mod validate;
