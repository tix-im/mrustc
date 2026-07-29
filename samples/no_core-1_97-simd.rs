#![allow(internal_features)]
#![feature(no_core, lang_items, repr_simd, rustc_attrs)]
#![no_core]

#[lang = "sized"]
trait Sized: MetaSized {}

#[lang = "meta_sized"]
trait MetaSized: PointeeSized {}

#[lang = "pointee_sized"]
trait PointeeSized {}

#[lang = "RangeFull"]
struct RangeFull;

#[lang = "unsafe_cell"]
struct UnsafeCell<T: ?Sized> {
    value: T,
}

#[rustc_intrinsic]
const unsafe fn simd_splat<T, U>(value: U) -> T;

#[repr(simd)]
struct F64x8([f64; 8]);

const ZERO: F64x8 = unsafe { simd_splat::<F64x8, f64>(0.0) };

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
