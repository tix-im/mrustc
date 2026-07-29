#![allow(internal_features)]
#![feature(no_core, lang_items, naked_functions, rustc_attrs)]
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

#[naked]
#[no_mangle]
pub unsafe extern "C" fn naked_cfi() {
    naked_asm!(".cfi_startproc", "ret", ".cfi_endproc");
}
