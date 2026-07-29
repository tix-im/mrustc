#![allow(internal_features)]
#![feature(no_core)]
#![no_core]

mod source {
    pub(crate) mod branch {
        pub(crate) mod first {
            pub struct First;
        }

        pub(crate) mod second {
            pub struct Second;
        }

        pub(crate) mod third {
            pub struct Third;
        }
    }
}

mod facade {
    pub(crate) use crate::source::*;

    pub use self::branch::first::*;
    pub use self::branch::second::*;
    pub use self::branch::third::*;
}

pub use facade::*;
