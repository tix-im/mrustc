#![allow(internal_features)]
#![feature(no_core, lang_items)]
#![no_core]

#[lang = "sized"]
trait Sized: MetaSized {}

#[lang = "meta_sized"]
trait MetaSized: PointeeSized {}

#[lang = "pointee_sized"]
trait PointeeSized {}

#[lang = "RangeFull"]
struct RangeFull;

fn classify_range(value: usize) -> usize {
    match value {
        0..10 => 0,
        10..100 => 1,
        _ => 2,
    }
}

#[no_mangle]
fn __libc_start_main() -> i32 {
    0
}

#[lang = "start"]
fn lang_start<T>(
    main: fn() -> T,
    argc: isize,
    argv: *const *const u8,
    sigpipe: u8,
) -> isize {
    0
}

fn main() {}
