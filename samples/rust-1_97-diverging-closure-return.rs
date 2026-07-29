use std::collections::HashMap;

#[derive(Clone, Copy)]
struct SymbolOffsets {
    index: u32,
}

fn get_or_fail<'a>(value: Option<&'a u32>) -> &'a u32 {
    value.unwrap_or_else(|| unreachable!("missing value"))
}

fn main() {
    let value = 42;
    assert_eq!(*get_or_fail(Some(&value)), value);

    let mut offsets: HashMap<usize, SymbolOffsets> = HashMap::new();
    offsets.insert(1usize, SymbolOffsets { index: 42 });
    let offset = offsets
        .get(&1usize)
        .unwrap_or_else(|| unreachable!("missing offset"));
    assert_eq!(offset.index, 42);
}
