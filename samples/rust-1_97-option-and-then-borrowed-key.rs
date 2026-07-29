use std::collections::HashMap;

struct Export {
    import_name: Option<String>,
}

struct Rename {
    export: Export,
}

fn assert_value(value: &str) {
    assert_eq!(value, "value");
}

fn main() {
    let mut values: HashMap<String, String> = HashMap::new();
    values.insert("key".to_string(), "value".to_string());

    let renames = vec![Rename {
        export: Export {
            import_name: Some("key".to_string()),
        },
    }];

    for rename in renames {
        if let Some(value) = rename
            .export
            .import_name
            .as_ref()
            .and_then(|key| values.get(key.as_str()))
        {
            assert_value(value);
        }
    }
}
