macro_rules! legacy_expr {
    ($value:expr_2021) => {
        $value
    };
}

fn double(value: u32) -> u32 {
    value * 2
}

fn main() {
    assert_eq!(legacy_expr!(21 + 21), 42);
    assert_eq!(legacy_expr!(double(21)), 42);
}
