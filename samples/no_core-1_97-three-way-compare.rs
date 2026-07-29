#![allow(internal_features)]
#![feature(no_core, lang_items, rustc_attrs)]
#![no_core]

#[lang = "sized"]
trait Sized: MetaSized {}

#[lang = "meta_sized"]
trait MetaSized: PointeeSized {}

#[lang = "pointee_sized"]
trait PointeeSized {}

#[lang = "coerce_unsized"]
trait CoerceUnsized<T: ?Sized> {}

#[lang = "fn_ptr_trait"]
trait FnPtr {}

#[lang = "discriminant_kind"]
trait DiscriminantKind {
    type Discriminant;
}

#[lang = "pointee_trait"]
trait Pointee {
    type Metadata;
}

#[lang = "tuple_trait"]
trait Tuple {}

#[lang = "RangeFull"]
struct RangeFull;

#[lang = "unsafe_cell"]
struct UnsafeCell<T: ?Sized> {
    value: T,
}

#[lang = "Ordering"]
#[repr(i8)]
enum Ordering {
    Less = 0xFF_u8 as i8,
    Equal = 0,
    Greater = 1,
}

#[rustc_intrinsic]
const fn three_way_compare<T>(lhs: T, rhs: T) -> Ordering;

const fn null_mut<T>() -> *mut T {
    0_usize as *mut T
}

trait AtomicPrimitive {
    type Storage;
}

impl<T> AtomicPrimitive for *mut T {
    type Storage = *mut T;
}

struct Atomic<T: AtomicPrimitive> {
    value: UnsafeCell<T::Storage>,
}

type AtomicPtr<T> = Atomic<*mut T>;

impl<T> AtomicPtr<T> {
    const fn new(value: *mut T) -> Self {
        Self {
            value: UnsafeCell { value },
        }
    }
}

struct LazyPtr<T>(AtomicPtr<T>);

impl<T> LazyPtr<T> {
    const fn new() -> Self {
        Self(AtomicPtr::new(null_mut()))
    }
}

static GENERIC_CONST_CALL: LazyPtr<u8> = LazyPtr::new();

const SIGNED_LESS: Ordering = three_way_compare(0xFFFF_FFFF_FFFF_FFF9_u64 as i64, 0);
const SIGNED_EQUAL: Ordering =
    three_way_compare(0xFFFF_FFFF_FFFF_FFF9_u64 as i64, 0xFFFF_FFFF_FFFF_FFF9_u64 as i64);
const SIGNED_GREATER: Ordering = three_way_compare(7_i64, 0);

const UNSIGNED_LESS: Ordering = three_way_compare(7_u128, 9);
const UNSIGNED_EQUAL: Ordering = three_way_compare(9_u128, 9);
const UNSIGNED_GREATER: Ordering = three_way_compare(11_u128, 9);

const CHAR_LESS: Ordering = three_way_compare('A', 'B');
const CHAR_EQUAL: Ordering = three_way_compare('B', 'B');
const CHAR_GREATER: Ordering = three_way_compare('C', 'B');

const SIGNED_LESS_CAST: Ordering = three_way_compare(SIGNED_LESS as i64, 0);

static SIGNED_LESS_CHECK: [u8; match SIGNED_LESS { Ordering::Less => 0, _ => 1 }] = [];
static SIGNED_EQUAL_CHECK: [u8; match SIGNED_EQUAL { Ordering::Equal => 0, _ => 1 }] = [];
static SIGNED_GREATER_CHECK: [u8; match SIGNED_GREATER { Ordering::Greater => 0, _ => 1 }] = [];
static SIGNED_LESS_CAST_CHECK: [u8; match SIGNED_LESS_CAST { Ordering::Less => 0, _ => 1 }] = [];

static UNSIGNED_LESS_CHECK: [u8; match UNSIGNED_LESS { Ordering::Less => 0, _ => 1 }] = [];
static UNSIGNED_EQUAL_CHECK: [u8; match UNSIGNED_EQUAL { Ordering::Equal => 0, _ => 1 }] = [];
static UNSIGNED_GREATER_CHECK: [u8; match UNSIGNED_GREATER { Ordering::Greater => 0, _ => 1 }] = [];

static CHAR_LESS_CHECK: [u8; match CHAR_LESS { Ordering::Less => 0, _ => 1 }] = [];
static CHAR_EQUAL_CHECK: [u8; match CHAR_EQUAL { Ordering::Equal => 0, _ => 1 }] = [];
static CHAR_GREATER_CHECK: [u8; match CHAR_GREATER { Ordering::Greater => 0, _ => 1 }] = [];
