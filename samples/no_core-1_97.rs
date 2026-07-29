#![allow(internal_features)]
#![feature(no_core,lang_items)]
#![no_core]

#[lang="sized"]
trait Sized: MetaSized {}

#[lang = "meta_sized"]
pub trait MetaSized: PointeeSized {
    // Empty
}
#[lang = "pointee_sized"]
pub trait PointeeSized {
    // Empty
}

#[lang = "coerce_unsized"]
trait CoerceUnsized<T: ?Sized> {}

#[lang = "deref"]
trait Deref {
    type Target: ?Sized;
    fn deref(&self) -> &Self::Target;
}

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

trait IteratorLike {
    fn next(&mut self);

    fn advance_by(&mut self) {
        trait SpecAdvanceBy {
            fn spec_advance_by(&mut self);
        }

        impl<I: IteratorLike + ?Sized> SpecAdvanceBy for I {
            fn spec_advance_by(&mut self) {
                self.next();
            }
        }

        self.spec_advance_by();
    }
}

trait Hash {
    fn hash(&self);
}

impl<T: ?Sized + PointeeSized> Hash for *const T {
    fn hash(&self) {}
}

fn hash_pointer<T: PointeeSized>(pointer: *const T) {
    pointer.hash();
}

struct Wrapper<T: ?Sized> {
    value: T,
}

struct Holder<P>(P);

impl<'a, T: ?Sized> Holder<&'a mut T> {
    fn get(self) {}
}

fn get_wrapped<T: ?Sized>(holder: Holder<&mut Wrapper<T>>) {
    holder.get();
}

unsafe extern "C" {
    unsafe fn explicitly_unsafe_foreign();
    safe fn explicitly_safe_foreign();
}

struct ConstGeneric<const VALUE: usize>;
type InlineLetConstGeneric = ConstGeneric<{ let value = 1; value }>;

const trait Destruct {}

const trait Try {
    type Output;
    type Residual: Residual<Self::Output>;
}

const trait Residual<Output> {
    type TryType;
}

type ChangeOutputType<T: Try<Residual: Residual<V>>, V> =
    <<T as Try>::Residual as Residual<V>>::TryType;

trait ProjectedAliasTrait {
    type Actual: ?Sized;
}

struct ProjectedAliasHelper<T: ?Sized>(T);

impl<T: ?Sized> ProjectedAliasTrait for ProjectedAliasHelper<T> {
    type Actual = T;
}

type ProjectedAlias<T> = <ProjectedAliasHelper<T> as ProjectedAliasTrait>::Actual;

const fn try_from_fn<R, const N: usize>(value: &mut R) -> ChangeOutputType<R, [R::Output; N]>
where
    R: [const] Try<
        Residual: [const] Residual<[R::Output; N]>,
        Output: [const] Destruct,
    >,
{
    loop {}
}

const fn try_map<R, const N: usize>(value: &mut R) -> ChangeOutputType<R, [R::Output; N]>
where
    R: [const] Try<
        Residual: [const] Residual<[R::Output; N]>,
        Output: [const] Destruct,
    >,
{
    try_from_fn::<R, N>(value)
}

fn hygiene_collision() {}

mod hygiene_collision {
    macro_rules! define_impl {
        () => {
            trait CollisionTrait {}
            struct CollisionType;
            impl CollisionTrait for CollisionType {}
        };
    }

    define_impl!();
}

macro_rules! cfg_impl_item {
    (
        #![$meta:meta]
        $item:item
    ) => {
        #[cfg($meta)]
        $item
    };
}

struct CfgImplItem;

impl CfgImplItem {
    cfg_impl_item! {
        #![feature = "disabled-impl-item"]
        fn disabled(_: MissingBecauseCfgIsFalse) {}
    }
}

trait DispatchBase {}
trait DispatchSpecialized: DispatchBase {}

struct Dispatcher<'a, T: DispatchBase + ?Sized>(&'a T);

trait Dispatch {
    fn dispatch(self);
}

impl<T: DispatchBase + ?Sized> Dispatch for Dispatcher<'_, T> {
    default fn dispatch(self) {}
}

impl<T: DispatchSpecialized> Dispatch for Dispatcher<'_, T> {
    fn dispatch(self) {}
}

fn dispatch_generic<T: DispatchBase + ?Sized>(value: &T) {
    Dispatch::dispatch(Dispatcher(value));
}

struct ConstUnit<const VALUE: bool>;

fn const_unit_value() {
    let _ = ConstUnit::<false>;
}

struct RevisitSpan;
struct RevisitDelimSpan;
struct RevisitOuter<T>(RevisitInner<T>);
struct RevisitInner<T>(RevisitBase<T>);
struct RevisitBase<T>(T);

impl RevisitOuter<RevisitSpan> {
    fn into_span(self) -> RevisitSpan {
        RevisitSpan
    }
}

impl RevisitInner<RevisitDelimSpan> {
    fn into_span(&self) -> RevisitSpan {
        RevisitSpan
    }
}

impl<T> RevisitBase<T> {
    fn into_span(&self) -> T {
        loop {}
    }
}

impl<T> Deref for RevisitOuter<T> {
    type Target = RevisitInner<T>;

    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl<T> Deref for RevisitInner<T> {
    type Target = RevisitBase<T>;

    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

fn revisit_get_span<T>(span: T) -> RevisitOuter<T> {
    loop {}
}

struct RevisitToken {
    span: RevisitDelimSpan,
}

struct RevisitFunction {
    token: RevisitToken,
}

fn revisit_autoderef(function: RevisitFunction) {
    let RevisitFunction { token } = function;
    let _: RevisitSpan = revisit_get_span(token.span).into_span();
}

#[no_mangle]
fn __libc_start_main()->i32{
    0
}
#[lang="start"]
fn lang_start<T>(
    main: fn() -> T,
    argc: isize,
    argv: *const *const u8,
    sigpipe: u8
)->isize {
    0
}
fn main() {
}
