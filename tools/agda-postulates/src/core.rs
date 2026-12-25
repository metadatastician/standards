// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath)
//
// The decision core of agda-postulates, kept free of strings, maps and I/O so
// that it can be specified and checked with Creusot (PROOF-POLICY section
// 1.2). The shell in lib.rs reads the HTML, decodes entities, interns names
// as integers and turns each token into the booleans below; these functions
// decide which tokens are postulate definitions, whether a name repeats, and
// which tokens delimit each pragma.
//
// The contracts are Pearlite. They are written with `cfg_attr(creusot, ...)`
// so that an ordinary build needs no dependency and ignores them; `cargo
// creusot` turns them on (README.adoc, "Verification status").
//
// STATUS: the contracts below have NOT been checked by Creusot yet. Until a
// Creusot run discharges them they are a specification, not a proof.

#[cfg(creusot)]
use creusot_std::prelude::*;

/// The indices `i` with `is_def[i]`, in increasing order: every such index,
/// and nothing else.
#[cfg_attr(creusot, ensures(forall<k> 0 <= k && k < result@.len() ==> result@[k]@ < is_def@.len() && is_def@[result@[k]@]))]
#[cfg_attr(creusot, ensures(forall<a, b> 0 <= a && a < b && b < result@.len() ==> result@[a]@ < result@[b]@))]
#[cfg_attr(creusot, ensures(forall<i> 0 <= i && i < is_def@.len() && is_def@[i] ==> exists<k> 0 <= k && k < result@.len() && result@[k]@ == i))]
pub fn selected(is_def: &[bool]) -> Vec<usize> {
    let mut out: Vec<usize> = Vec::new();
    let mut i = 0;
    #[cfg_attr(creusot, invariant(i@ <= is_def@.len()))]
    #[cfg_attr(creusot, invariant(forall<k> 0 <= k && k < out@.len() ==> out@[k]@ < i@ && is_def@[out@[k]@]))]
    #[cfg_attr(creusot, invariant(forall<a, b> 0 <= a && a < b && b < out@.len() ==> out@[a]@ < out@[b]@))]
    #[cfg_attr(creusot, invariant(forall<j> 0 <= j && j < i@ && is_def@[j] ==> exists<k> 0 <= k && k < out@.len() && out@[k]@ == j))]
    while i < is_def.len() {
        if is_def[i] {
            out.push(i);
        }
        i += 1;
    }
    out
}

/// The first position whose name already occurred earlier, if any. `None`
/// means the names are pairwise distinct.
#[cfg_attr(creusot, ensures(match result {
    None => forall<a, b> 0 <= a && a < b && b < names@.len() ==> names@[a] != names@[b],
    Some(j) => j@ < names@.len()
        && (exists<a> 0 <= a && a < j@ && names@[a] == names@[j@])
        && (forall<a, b> 0 <= a && a < b && b < j@ ==> names@[a] != names@[b]),
}))]
pub fn first_repeat(names: &[u64]) -> Option<usize> {
    let mut j = 0;
    #[cfg_attr(creusot, invariant(j@ <= names@.len()))]
    #[cfg_attr(creusot, invariant(forall<a, b> 0 <= a && a < b && b < j@ ==> names@[a] != names@[b]))]
    while j < names.len() {
        let mut a = 0;
        #[cfg_attr(creusot, invariant(a@ <= j@))]
        #[cfg_attr(creusot, invariant(forall<c> 0 <= c && c < a@ ==> names@[c] != names@[j@]))]
        while a < j {
            if names[a] == names[j] {
                return Some(j);
            }
            a += 1;
        }
        j += 1;
    }
    None
}

/// The pragmas of a page: each opener `{-#` paired with the first closer
/// `#-}` after it, scanning on from that closer. Tokens inside a pragma are
/// its body, so an opener there starts nothing. The second value is an
/// opener with no closer after it, which ends the scan.
#[cfg_attr(creusot, requires(open@.len() == close@.len()))]
#[cfg_attr(creusot, ensures(forall<n> 0 <= n && n < result.0@.len() ==>
    result.0@[n].0@ < result.0@[n].1@ && result.0@[n].1@ < open@.len()
    && open@[result.0@[n].0@] && close@[result.0@[n].1@]
    && (forall<k> result.0@[n].0@ < k && k < result.0@[n].1@ ==> !close@[k])))]
#[cfg_attr(creusot, ensures(forall<n> 0 <= n && n + 1 < result.0@.len() ==> result.0@[n].1@ < result.0@[n + 1].0@))]
#[cfg_attr(creusot, ensures(match result.1 {
    None => true,
    Some(i) => i@ < open@.len() && open@[i@]
        && (forall<k> i@ < k && k < close@.len() ==> !close@[k])
        && (forall<n> 0 <= n && n < result.0@.len() ==> result.0@[n].1@ < i@),
}))]
pub fn pragma_spans(open: &[bool], close: &[bool]) -> (Vec<(usize, usize)>, Option<usize>) {
    let mut spans: Vec<(usize, usize)> = Vec::new();
    let mut i = 0;
    #[cfg_attr(creusot, invariant(i@ <= open@.len()))]
    #[cfg_attr(creusot, invariant(forall<n> 0 <= n && n < spans@.len() ==>
        spans@[n].0@ < spans@[n].1@ && spans@[n].1@ < i@
        && open@[spans@[n].0@] && close@[spans@[n].1@]
        && (forall<k> spans@[n].0@ < k && k < spans@[n].1@ ==> !close@[k])))]
    #[cfg_attr(creusot, invariant(forall<n> 0 <= n && n + 1 < spans@.len() ==> spans@[n].1@ < spans@[n + 1].0@))]
    while i < open.len() {
        if !open[i] {
            i += 1;
            continue;
        }
        let mut j = i + 1;
        #[cfg_attr(creusot, invariant(i@ < j@ && j@ <= close@.len()))]
        #[cfg_attr(creusot, invariant(forall<k> i@ < k && k < j@ ==> !close@[k]))]
        while j < close.len() && !close[j] {
            j += 1;
        }
        if j == close.len() {
            return (spans, Some(i));
        }
        spans.push((i, j));
        i = j + 1;
    }
    (spans, None)
}

/// The largest Unicode scalar value.
pub const MAX_SCALAR: u32 = 0x10FFFF;

/// Whether `cp` is a Unicode scalar value: at most U+10FFFF and not a
/// surrogate (U+D800 to U+DFFF). The JS reader turned a surrogate into a
/// lone surrogate and crashed above U+10FFFF; this reader refuses both.
#[cfg_attr(creusot, ensures(result == (cp@ <= 0x10FFFF && (cp@ < 0xD800 || cp@ > 0xDFFF))))]
// Spelled out, not `(0xD800..=0xDFFF).contains(&cp)`: Creusot has no contract for
// `RangeInclusive::contains`, which would leave an unprovable precondition.
#[allow(clippy::manual_range_contains)]
pub fn is_scalar(cp: u32) -> bool {
    cp <= MAX_SCALAR && !(cp >= 0xD800 && cp <= 0xDFFF)
}

/// The value Pearlite gives an ASCII digit: 0-9, a-f and A-F as 0 to 15,
/// anything else as -1.
#[cfg(creusot)]
#[logic(open)]
pub fn digit_model(c: u8) -> Int {
    pearlite! {
        if 48 <= c@ && c@ <= 57 { c@ - 48 }
        else if 97 <= c@ && c@ <= 102 { c@ - 87 }
        else if 65 <= c@ && c@ <= 70 { c@ - 55 }
        else { -1 }
    }
}

/// Whether `c` is a digit of `radix`.
#[cfg(creusot)]
#[logic(open)]
pub fn valid_digit(c: u8, radix: Int) -> bool {
    pearlite! { 0 <= digit_model(c) && digit_model(c) < radix }
}

/// The number the first `n` digits of `s` spell in `radix`.
#[cfg(creusot)]
#[logic(open)]
#[variant(n)]
pub fn digits_value(s: Seq<u8>, radix: Int, n: Int) -> Int {
    pearlite! { if n <= 0 { 0 } else { digits_value(s, radix, n - 1) * radix + digit_model(s[n - 1]) } }
}

/// The value of an ASCII digit in `radix` (10 or 16), if it is one.
#[cfg_attr(creusot, requires(radix@ == 10 || radix@ == 16))]
#[cfg_attr(creusot, ensures(match result {
    Some(v) => v@ == digit_model(c) && v@ < radix@,
    None => !valid_digit(c, radix@),
}))]
pub fn digit_value(c: u8, radix: u32) -> Option<u32> {
    let v = match c {
        b'0'..=b'9' => (c - b'0') as u32,
        b'a'..=b'f' => (c - b'a') as u32 + 10,
        b'A'..=b'F' => (c - b'A') as u32 + 10,
        _ => return None,
    };
    if v < radix {
        Some(v)
    } else {
        None
    }
}

/// The value of the digits of a numeric entity, or `None` when a byte is no
/// digit or the value exceeds U+10FFFF. Exceeding stops the scan early, so
/// no arithmetic can overflow: the accumulator stays at most U+10FFFF, and
/// `acc * 16 + 15` then fits in a `u32`.
#[cfg_attr(creusot, requires(radix@ == 10 || radix@ == 16))]
#[cfg_attr(creusot, ensures(match result {
    Some(v) => v@ <= 0x10FFFF
        && v@ == digits_value(digits@, radix@, digits@.len())
        && (forall<k> 0 <= k && k < digits@.len() ==> valid_digit(digits@[k], radix@)),
    None => exists<n> 0 < n && n <= digits@.len()
        && (forall<k> 0 <= k && k < n - 1 ==> valid_digit(digits@[k], radix@))
        && (!valid_digit(digits@[n - 1], radix@) || digits_value(digits@, radix@, n) > 0x10FFFF),
}))]
pub fn code_point(digits: &[u8], radix: u32) -> Option<u32> {
    let mut acc: u32 = 0;
    let mut i = 0;
    #[cfg_attr(creusot, invariant(i@ <= digits@.len()))]
    #[cfg_attr(creusot, invariant(acc@ <= 0x10FFFF))]
    #[cfg_attr(creusot, invariant(acc@ == digits_value(digits@, radix@, i@)))]
    #[cfg_attr(creusot, invariant(forall<k> 0 <= k && k < i@ ==> valid_digit(digits@[k], radix@)))]
    while i < digits.len() {
        let d = digit_value(digits[i], radix)?;
        acc = acc * radix + d;
        if acc > MAX_SCALAR {
            return None;
        }
        i += 1;
    }
    Some(acc)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scalars_and_code_points() {
        assert!(is_scalar(0x41) && is_scalar(0) && is_scalar(0x10FFFF));
        assert!(!is_scalar(0xD800) && !is_scalar(0xDFFF) && !is_scalar(0x110000));
        assert_eq!(code_point(b"2192", 16), Some(0x2192));
        assert_eq!(code_point(b"0000000000041", 16), Some(0x41));
        assert_eq!(code_point(b"8594", 10), Some(8594));
        assert_eq!(code_point(b"110000", 16), None);
        assert_eq!(code_point(b"99999999999999999999", 10), None);
        assert_eq!(code_point(b"1g", 16), None);
    }

    #[test]
    fn selects_exactly_the_definitions() {
        assert_eq!(selected(&[false, true, true, false, true]), vec![1, 2, 4]);
        assert!(selected(&[]).is_empty());
    }

    #[test]
    fn finds_the_first_repeat() {
        assert_eq!(first_repeat(&[1, 2, 3]), None);
        assert_eq!(first_repeat(&[1, 2, 1, 2]), Some(2));
        assert_eq!(first_repeat(&[5, 5]), Some(1));
    }

    #[test]
    fn pairs_pragmas_like_the_js_reader() {
        let o = [true, false, true, false, false, true, false];
        let c = [false, false, false, true, false, false, false];
        // The opener at 2 is inside the first pragma; 5 is never closed.
        assert_eq!(pragma_spans(&o, &c), (vec![(0, 3)], Some(5)));
        assert_eq!(
            pragma_spans(&[false, true], &[true, false]),
            (vec![], Some(1))
        );
    }
}
