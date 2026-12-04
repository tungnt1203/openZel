//! Kiểu dữ liệu của giao thức HTTP. App Swift phải khớp với file này.


mod account;
mod social;
mod device;
mod chat;
mod group;
mod post;
mod profile;

pub use account::*;
pub use social::*;
pub use device::*;
pub use chat::*;
pub use group::*;
pub use post::*;
pub use profile::*;
