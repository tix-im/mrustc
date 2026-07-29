#![allow(internal_features)]
#![feature(no_core, lang_items)]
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

struct Tail<T: ?Sized> {
    prefix: usize,
    value: T,
}

fn require_meta_sized<T: MetaSized>() {}

fn forwards_tail_bound<T: ?Sized>() {
    require_meta_sized::<Tail<T>>();
}
