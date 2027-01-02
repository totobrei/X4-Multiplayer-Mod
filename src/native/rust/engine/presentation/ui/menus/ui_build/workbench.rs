//! One guarded chassis confirmation at the front of a fresh batch. Inspect the same
//! reference and literal the native calls will consume without advancing the pool.
use core::ops::Range;
use x4::{Address, CText};

use super::c_api::{self, RecordReader};
use super::types::{HEAD, KIND_CALL, KIND_LUA, RECORD_HEAD, REF_BYTES, REF_ID, STR_NEW};

/// Byte ranges into the local batch after its header. Never sent to another client.
#[derive(Debug, PartialEq)]
pub(super) struct Order {
    pub ware: Range<usize>,
    pub payment: Range<usize>,
}

impl Order {
    pub fn last(&self) -> usize {
        if self.payment.is_empty() { 2 } else { 3 }
    }
}

/// The caller checks claim indices and the ordinary record encodings first.
pub(super) fn order(data: &[u8], name: impl Fn(u32) -> CText) -> Option<Order> {
    let mut at = 0;
    let mut next = || {
        let head = data.get(at..at + RECORD_HEAD)?;
        at += RECORD_HEAD;
        let start = at;
        at += usize::from(u16::from_le_bytes([head[3], head[4]]));
        (at <= data.len()).then_some((head, start..at))
    };
    let (marker, _) = next()?;
    let (remove, ship) = next()?;
    if marker[..2] != [KIND_LUA, 5]
        || remove[0] != KIND_CALL
        || remove[2] != 0
        || !name(u32::from(remove[1])).is(c"DismantleShipMod")
        || ship.len() != 1 + REF_BYTES
        || u32::from(data[ship.start]) != REF_ID
    {
        return None;
    }
    let (mut install, mut body) = next()?;
    let mut payment = 0..0;
    if install[..2] == [KIND_LUA, 1] {
        if body.is_empty() {
            return None;
        }
        payment = body;
        (install, body) = next()?;
    }
    if install[0] != KIND_CALL
        || install[2] != 0
        || !name(u32::from(install[1])).is(c"InstallShipMod")
        || body.len() <= ship.len() + 2
        || !data[body.clone()].starts_with(&data[ship.clone()])
    {
        return None;
    }
    let literal = body.start + ship.len();
    let ware = literal + 2..body.end;
    if u32::from(data[literal]) != STR_NEW
        || usize::from(data[literal + 1]) != ware.len()
        || data[ware.clone()].contains(&0)
    {
        return None;
    }
    Some(Order { ware, payment })
}

/// Resolve only the first target. The two checked native references are byte-identical.
pub(super) fn review(rx: Address) -> Result<(u64, Order), &'static core::ffi::CStr> {
    let x = c_api::rx_mut(rx);
    let Some(order) = order(&x.buf[HEAD..x.length as usize], |id| c_api::claim(id).name) else {
        return Err(c"ui_build_record");
    };
    let mut reader = RecordReader::over(rx, x.at as usize + RECORD_HEAD, (1 + REF_BYTES) as u32, true);
    let (ok, ship) = super::record_read::component(&mut reader, 1, &mut 0);
    if !reader.why.is_null() {
        return Err(c"ui_build_record");
    }
    if ok < 0 {
        return Err(c"ui_ref_mismatch");
    }
    Ok((ship, order))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn name(id: u32) -> CText {
        CText::of(match id {
            1 => c"DismantleShipMod",
            2 => c"InstallShipMod",
            _ => c"InstallEngineMod",
        })
    }

    fn fixture(paid: bool) -> ([u8; 96], usize) {
        let mut bytes = [0; 96];
        let mut pos = 0;
        let mut row = |kind, id, flags, body: &[u8]| {
            bytes[pos..pos + RECORD_HEAD].copy_from_slice(&[kind, id, flags, body.len() as u8, 0]);
            pos += RECORD_HEAD;
            bytes[pos..pos + body.len()].copy_from_slice(body);
            pos += body.len();
        };
        row(KIND_LUA, 5, 0, &[7]);
        row(KIND_CALL, 1, 0, b"\x01abcdefghijkl");
        if paid {
            row(KIND_LUA, 1, 2, &[1, 0, 3]);
        }
        row(KIND_CALL, 2, 0, b"\x01abcdefghijkl\xff\x04modx");
        (bytes, pos)
    }

    #[test]
    fn matches_only_the_paid_or_free_prefix() {
        for paid in [true, false] {
            let (mut data, len) = fixture(paid);
            data[len..len + 6].copy_from_slice(&[KIND_LUA, 1, 2, 1, 0, 4]);
            let view = order(&data[..len + 6], name).unwrap();
            assert_eq!(view.last(), if paid { 3 } else { 2 });
            assert_eq!(&data[view.ware], b"modx");
            let expected: &[u8] = if paid { &[1, 0, 3] } else { &[] };
            assert_eq!(&data[view.payment], expected);
        }
    }

    #[test]
    fn malformed_or_unrelated_rows_never_authorize_dismantling() {
        let (original, len) = fixture(true);
        for end in 0..len {
            assert!(order(&original[..end], name).is_none());
        }
        let install = len - RECORD_HEAD - 19;
        for (at, value) in [
            (7, 3),
            (install - 7, 2),
            (install + 1, 3),
            (install + 2, 1),
            (install + RECORD_HEAD + 6, 8),
            (len - 6, 0),
            (len - 5, 7),
            (len - 1, 0),
        ] {
            let mut changed = original;
            changed[at] = value;
            assert!(order(&changed[..len], name).is_none(), "offset {at}");
        }
    }
}
