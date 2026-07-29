static KEYWORDS: &[&str] = &["rename", "default", "serialize_with", "with"];
static PARSED_KEYWORDS: &[&str] = KEYWORDS.split_at(KEYWORDS.len() - 2).0;

fn main() {
    assert_eq!(PARSED_KEYWORDS, &["rename", "default"]);
}
