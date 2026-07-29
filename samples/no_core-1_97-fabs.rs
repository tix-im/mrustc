#![allow(internal_features)]
#![feature(no_core, lang_items, rustc_attrs, f16, f128)]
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
const unsafe fn fabs<T>(value: T) -> T;

#[no_mangle]
pub unsafe fn abs_f16(value: f16) -> f16 {
    fabs(value)
}

#[no_mangle]
pub unsafe fn abs_f32(value: f32) -> f32 {
    fabs(value)
}

#[no_mangle]
pub unsafe fn abs_f64(value: f64) -> f64 {
    fabs(value)
}

#[no_mangle]
pub unsafe fn abs_f128(value: f128) -> f128 {
    fabs(value)
}

#[no_mangle]
pub fn f16_to_i128(value: f16) -> i128 {
    value as i128
}

#[no_mangle]
pub fn i128_to_f16(value: i128) -> f16 {
    value as f16
}

#[no_mangle]
pub fn f128_to_u128(value: f128) -> u128 {
    value as u128
}

#[no_mangle]
pub fn u128_to_f128(value: u128) -> f128 {
    value as f128
}
