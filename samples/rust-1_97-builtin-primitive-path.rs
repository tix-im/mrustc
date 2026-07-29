extern crate core;

macro_rules! primitive_bytes {
    ($value:literal) => {
        ::core::primitive::str::bytes($value)
    };
}

fn main() {
    assert_eq!(primitive_bytes!("mrustc").count(), 6);
}
