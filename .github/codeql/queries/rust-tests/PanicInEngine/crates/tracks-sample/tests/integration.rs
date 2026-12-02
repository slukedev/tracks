#[test]
fn integration() {
    let value: u32 = "4".parse().unwrap();
    assert_eq!(value, 4);
}
