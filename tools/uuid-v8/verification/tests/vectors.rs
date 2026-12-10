// SPDX-License-Identifier: MPL-2.0
use estate_uuid_v8::{from_v7, validate_domain};
use uuid::Uuid;

fn domain_case(domain: &str) {
    println!("{}", u8::from(validate_domain(domain).is_ok()));
}

fn main() {
    domain_case("");
    for b in 0_u8..=127 {
        let ch = char::from(b);
        domain_case(&ch.to_string());
        domain_case(&format!("A{ch}Z"));
    }
    domain_case("é");
    domain_case("😀");

    for seed in 0_u8..=255 {
        let mut bytes = std::array::from_fn(|i| seed.wrapping_add(i as u8));
        bytes[6] = 0x70 | (seed & 0x0f);
        let result = from_v7(Uuid::from_bytes(bytes)).expect("valid v7 input");
        println!("{}", result.simple());
    }
}
