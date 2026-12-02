pub fn parse(text: &str) -> u32 {
    text.parse().unwrap() // flagged
}

pub fn first(items: &[u32]) -> u32 {
    *items.first().expect("never empty") // flagged
}

pub fn pick(kind: u8) -> &'static str {
    match kind {
        0 => "a",
        1 => todo!(), // flagged
        _ => panic!("bad kind"), // flagged
    }
}

pub fn safe(text: &str) -> Option<u32> {
    let value = text.parse().ok()?;
    Some(value)
}

pub fn unwrap_or(text: &str) -> u32 {
    text.parse().unwrap_or(0)
}

#[cfg(test)]
mod tests {
    #[test]
    fn parses() {
        assert_eq!(super::parse("1"), 1);
        let value: u32 = "2".parse().unwrap();
        assert_eq!(value, 2);
    }
}

#[cfg(test)]
mod weighted_tests {
    fn helper() -> u32 {
        "3".parse().expect("number")
    }
}
