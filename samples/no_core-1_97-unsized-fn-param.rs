#![allow(internal_features)]
#![feature(no_core, lang_items, unsized_fn_params)]
#![no_core]

#[lang = "sized"]
trait Sized: MetaSized {}

#[lang = "meta_sized"]
trait MetaSized: PointeeSized {}

#[lang = "pointee_sized"]
trait PointeeSized {}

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

struct Sink;

impl Sink {
    fn consume(&mut self, value: &[u8]) {
        let _ = value;
    }
}

#[no_mangle]
pub fn forward_unsized(value: [u8], sink: &mut Sink) {
    sink.consume(&value);
}
