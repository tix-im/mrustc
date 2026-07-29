struct StatusAnd<T> {
    value: T,
}

struct Float<S>(*const S);

trait Semantics {}

impl<S: Semantics> Float<S> {
    fn normalize(self, loss: u32) -> StatusAnd<Self> {
        let _ = loss;
        StatusAnd { value: self }
    }
}

struct F32;

impl Semantics for F32 {}

fn parse<S: Semantics>() -> Result<StatusAnd<Float<S>>, ()> {
    let r = Float(0 as *const S);
    Ok(r.normalize(0))
}

fn main() {
    let _ = parse::<F32>().unwrap().value;
}
