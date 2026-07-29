#![allow(internal_features)]
#![feature(no_core, lang_items)]
#![no_core]

#[macro_export]
#[rustc_builtin_macro(pattern_type)]
macro_rules! pattern_type {
    ($($t:tt)*) => {
        /* compiler built-in */
    };
}

#[macro_export]
#[rustc_builtin_macro(cfg_select)]
macro_rules! cfg_select {
    ($($t:tt)*) => {
        /* compiler built-in */
    };
}

#[lang = "sized"]
trait Sized: MetaSized {}

#[lang = "meta_sized"]
trait MetaSized: PointeeSized {}

#[lang = "pointee_sized"]
trait PointeeSized {}

trait ZeroablePrimitive {}
trait PartialEq {}
trait Copy {}
const trait TruncateTarget<Target> {}
const unsafe trait TrivialClone: [const] PartialEq {}
const trait BorrowMut<T>: [const] PartialEq + const Copy + ~const ZeroablePrimitive {}

trait GenericBound<T: [const] PartialEq> {}
trait Residual<T> {}
trait Try {
    type Residual;
}

#[lang = "offset_of"]
pub const fn offset_of<T: PointeeSized>(variant: u32, field: u32) -> usize;

#[lang = "maybe_dangling"]
struct MaybeDangling<T>(T);

#[lang = "RangeToInclusiveCopy"]
struct RangeToInclusiveCopy<T>(T);

fn accepts_const_trait_bound<T>()
where
    T: ZeroablePrimitive + [const] PartialEq + const Copy + ~const TruncateTarget<T>,
{
}

fn accepts_impl_const_trait_bound(value: impl [const] PartialEq + [const] Copy) {}

fn accepts_hrtb_const_impl_bound(value: impl for<'a> [const] FnOnce(&'a u8)) {}

fn accepts_const_associated_bound<T>()
where
    T: Try<Residual: [const] Residual<u8>>,
{
}

const fn accepts_const_closure() {
    let _ = const move |value: u8| value;
}

fn accepts_leading_const_closure() {
    const move |value: u8| value;
}

struct ConstImpl<T>(T);
const impl<T: [const] Copy> ConstImpl<T> {}

const trait ConstItemTrait {}
macro_rules! capture_item {
    ($item:item) => {
        $item
    };
}
capture_item! {
    impl<T> const ConstItemTrait for ConstImpl<T> {}
}

trait AssocBase {
    type Target;
}
trait AssocDerived: AssocBase {}
trait AssocHelper {
    type Target;
}
struct AssocWrapper<T>(T);
struct AssocHelperType<T>(T);
impl<T> AssocBase for AssocWrapper<T> {
    type Target = T;
}
impl<T> AssocHelper for AssocHelperType<T> {
    type Target = T;
}
impl<T> AssocDerived for AssocWrapper<T>
where
    AssocHelperType<T>: AssocHelper<Target = Self::Target>,
{
}

struct PatternType(pattern_type!(u32 is 1..));

macro_rules! define_pattern_type {
    ($name:ident($ty:ident is $pat:pat);) => {
        struct $name(pattern_type!($ty is $pat));
    };
}

define_pattern_type!(RightOpenRange(u8 is 1..););
define_pattern_type!(DisjointOpenRanges(i8 is ..0 | 1..););
define_pattern_type!(NegativeOpenRange(i8 is ..-1 | 0..););

macro_rules! define_with_cfg {
    ($enabled:literal, $name:ident) => {
        #[cfg($enabled)]
        struct $name;
    };
}

struct DisabledByBooleanCfg;
define_with_cfg!(false, DisabledByBooleanCfg);
define_with_cfg!(true, EnabledByBooleanCfg);

fn boolean_cfg_keeps_true(_: EnabledByBooleanCfg) {}

macro_rules! accept_expr {
    ($value:expr) => {};
}

accept_expr!(const { 0 });
accept_expr!(unsafe { 0 });

macro_rules! forward_const_block {
    ($value:block) => {
        accept_expr!(const $value);
    };
}

forward_const_block!({ 0 });

fn cfg_select_expression(value: u32) -> u32 {
    cfg_select! {
        target_endian = "big" => value,
        _ => value.swap_bytes(),
    }
}

type CfgSelectType = cfg_select! {
    target_pointer_width = "16" => u16,
    _ => u32,
};

enum Category {
    Zero,
    Other,
}

struct Float;
impl Float {
    const MASK: u32 = 1;

    const fn classify(self) -> Category {
        let bits = 0;
        match (bits & Self::MASK, bits & Self::MASK) {
            (0, Self::MASK) => Category::Zero,
            _ => Category::Other,
        }
    }
}
