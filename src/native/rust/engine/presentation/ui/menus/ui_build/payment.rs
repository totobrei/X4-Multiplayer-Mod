//! The extra receipt Lua needs before paying for one shopping-list entry or a plot licence.
//! Look ahead in an already checked batch. Never move the cursor, intern strings or build the loadout.
use core::ffi::CStr;

use x4::{Address, CText};

use super::c_api::{self, RecordReader};
use super::record_read::{bytes, component};
use super::types::{KIND_CALL, KIND_LUA, RECORD_HEAD, RECORDS_MAX, REF_RESULT, Rx};

/// Bind only an adjacent native call to TransferPlayerMoneyTo. The marker is local to this batch.
pub(super) fn debit(x: &mut Rx, id: u32, shared: bool, name: impl Fn(u32) -> CText) -> Option<&'static str> {
    let at = x.at as usize;
    if id != 1 || x.record + 1 >= x.records || x.buf[at] != KIND_CALL {
        return None;
    }
    let call = name(u32::from(x.buf[at + 1]));
    let marker = if call.is(c"AddBuildTask6") {
        "purchase"
    } else if shared && call.is(c"PayBuildPlotSize") {
        "licence"
    } else {
        return None;
    };
    x.purchase = x.record + 1;
    Some(marker)
}

/// A yard payment spans its hulls and annotations. A licence consumes its marker even on refusal.
pub(super) fn unpaid(x: &mut Rx, call: CText, shared: bool) -> bool {
    let debit = x.purchase;
    if debit == 0 || call.is(c"SetBuildTaskTransferredMoney") {
        return false;
    }
    if !call.is(c"AddBuildTask6") {
        x.purchase = 0;
        if !shared || debit != x.record || !call.is(c"PayBuildPlotSize") {
            return false;
        }
    }
    x.ran[debit as usize - 1] != 1
}

/// A separate free order after a repair has no annotation bound to its predicted task token.
pub(super) fn unpaid_repair(x: &Rx, record: usize, name: impl Fn(u32) -> CText) -> bool {
    if record < 2 || record + 1 >= x.records as usize || (x.ran[record - 2] == 1 && x.ran[record - 1] == 1) {
        return false;
    }
    payment_for(&x.buf[x.at as usize..], record, name)
}

fn payment_for(h: &[u8], record: usize, name: impl Fn(u32) -> CText) -> bool {
    h[0] == KIND_CALL
        && name(u32::from(h[1])).is(c"SetBuildTaskTransferredMoney")
        && u32::from(h[RECORD_HEAD]) == REF_RESULT
        && usize::from(h[RECORD_HEAD + 1]) == record
}

/// The extra results of ui_build_step, local to this replay.
#[derive(Debug, PartialEq)]
pub(super) enum Detail<'a> {
    /// Ordinary payment, separate faction sale or new hulls only.
    Plain,
    /// Local hulls for a shared sale or a refit. Only a refit can carry a missing target (zero).
    Hulls(&'a [u8]),
    /// The immediately following Lua SignalObject payload, for the current repair quote.
    Repair { payload: Address, length: u32, task: Option<[u8; 24]> },
    /// Local station ID followed by the two original Coord3D values in PayBuildPlotSize.
    Licence([u8; 32]),
}

/// check_sale staged the current selection just after the committed hulls.
/// A refused longer selection can have left stale IDs beyond this credit.
pub(super) fn sale<'a>(
    x: &Rx,
    end: usize,
    sold: usize,
    ships: &[u64],
    ids: &'a mut [u8; RECORDS_MAX * 8],
) -> Result<Detail<'a>, &'static CStr> {
    let first = x.record as usize + 1;
    if end <= first || end > x.records as usize || end - first > RECORDS_MAX {
        return Err(c"ui_build_record");
    }
    let count = end - first;
    let Some(list) = ships.get(sold..).and_then(|tail| tail.get(..count)) else {
        return Err(c"ui_build_record");
    };
    for (out, id) in ids.chunks_exact_mut(8).zip(list) {
        out.copy_from_slice(&id.to_le_bytes());
    }
    Ok(Detail::Hulls(&ids[..count * 8]))
}

/// A licence is quoted against the next BCC body. Resolve B as that record would.
fn licence(rx: Address, at: usize, length: u32, next: u32) -> Result<[u8; 32], &'static CStr> {
    let mut reader = RecordReader::over(rx, at, length, true);
    let mut gone = 0;
    let (ok, station) = component(&mut reader, next, &mut gone);
    if ok < 0 {
        return Err(c"ui_ref_mismatch");
    }
    let mut quote = [0; 32];
    if gone == 0 {
        quote[..8].copy_from_slice(&station.to_le_bytes());
    }
    bytes(&mut reader, Some(&mut quote[8..]), 24);
    if !reader.why.is_null() || reader.at != length {
        return Err(c"ui_build_record");
    }
    Ok(quote)
}

/// Resolve the two local IDs and copy the payment amount only if the annotation
/// names this exact task. The read-only lookahead leaves the loadout untouched.
fn repair_task(
    rx: Address,
    at: usize,
    record: u32,
    name: impl Fn(u32) -> CText,
) -> Result<Option<[u8; 24]>, &'static CStr> {
    let x = c_api::rx_mut(rx);
    if record + 1 >= x.records {
        return Ok(None);
    }
    let h = &x.buf[at..];
    if h[0] != KIND_CALL || !name(u32::from(h[1])).is(c"AddBuildTask6") {
        return Ok(None);
    }
    let length = u32::from(u16::from_le_bytes([h[3], h[4]]));
    let pay = &h[RECORD_HEAD + length as usize..];
    if !payment_for(pay, record as usize, name) {
        return Ok(None);
    }
    let mut quote = [0; 24];
    quote[16..].copy_from_slice(&pay[RECORD_HEAD + 2..RECORD_HEAD + 10]);
    let mut reader = RecordReader::over(rx, at + RECORD_HEAD, length, true);
    let mut gone = 0;
    for field in quote[..16].chunks_exact_mut(8) {
        let (ok, id) = component(&mut reader, record, &mut gone);
        if !reader.why.is_null() {
            return Err(c"ui_build_record");
        }
        if ok < 0 {
            return Err(c"ui_ref_mismatch");
        }
        field.copy_from_slice(&id.to_le_bytes());
    }
    if gone != 0 {
        quote[..16].fill(0);
    }
    Ok(Some(quote))
}

/// The immediately following signal takes precedence over any equipment later in the same order.
pub(super) fn detail<'a>(
    rx: Address,
    marker: &[u8],
    ids: &'a mut [u8; RECORDS_MAX * 8],
) -> Result<Detail<'a>, &'static CStr> {
    inspect(rx, marker, ids, |id| c_api::claim(id).name)
}

fn inspect<'a>(
    rx: Address,
    marker: &[u8],
    ids: &'a mut [u8; RECORDS_MAX * 8],
    name: impl Fn(u32) -> CText,
) -> Result<Detail<'a>, &'static CStr> {
    let x = c_api::rx_mut(rx);
    let mut at = x.at as usize;
    let mut used = 0;
    for next in x.record + 1..x.records {
        let head = &c_api::rx_mut(rx).buf[at..at + RECORD_HEAD];
        let (kind, id) = (head[0], u32::from(head[1]));
        let length = u32::from(u16::from_le_bytes([head[3], head[4]]));
        at += RECORD_HEAD;
        if marker == b"licence" {
            return licence(rx, at, length, next).map(Detail::Licence);
        }
        if marker != b"purchase" {
            if kind == KIND_LUA && id == 4 {
                let task = if super::state::STATE.factions.get() == 0 {
                    repair_task(rx, at + length as usize, next + 1, &name)?
                } else {
                    None
                };
                return Ok(Detail::Repair { payload: c_api::buf_address(rx, at), length, task });
            }
            break;
        }
        if kind != KIND_CALL {
            break;
        }
        let call = name(id);
        if call.is(c"AddBuildTask6") {
            let mut reader = RecordReader::over(rx, at, length, true);
            let mut gone = 0;
            let (station_ok, station) = component(&mut reader, next, &mut gone);
            if station_ok < 0 {
                return Err(c"ui_ref_mismatch");
            }
            let (ship_ok, ship) = component(&mut reader, next, &mut gone);
            if !reader.why.is_null() {
                return Err(c"ui_build_record");
            }
            if ship_ok < 0 {
                return Err(c"ui_ref_mismatch");
            }
            // Only an intentional null ship at a valid station represents a new hull.
            if gone != 0 || station == 0 || ship != 0 {
                let target = if gone != 0 || station == 0 { 0 } else { ship };
                ids[used..used + 8].copy_from_slice(&target.to_le_bytes());
                used += 8;
            }
        } else if !call.is(c"SetBuildTaskTransferredMoney") {
            break;
        }
        at += length as usize;
    }
    Ok(if used == 0 { Detail::Plain } else { Detail::Hulls(&ids[..used]) })
}

#[cfg(test)]
mod tests {
    use super::super::types::REF_ZERO;
    use super::*;

    const REF: u8 = REF_RESULT as u8;
    const NULL: u8 = REF_ZERO as u8;
    const SHIP: u64 = (1 << 53) + 1;

    // Earlier local results stand in for the station, one owned ship and an unavailable target.
    // Only the two leading component fields of a validated task are consulted.
    fn batch(following: &[(u8, u8, &[u8])]) -> Rx {
        let mut x = Rx::EMPTY;
        x.results[..2].copy_from_slice(&[317, SHIP]);
        x.ran[..2].fill(1);
        x.record = 3;
        x.records = 4 + following.len() as u32;
        x.at = 42;
        let mut at = x.at as usize;
        for &(kind, id, body) in following {
            let [lo, hi] = (body.len() as u16).to_le_bytes();
            x.buf[at..at + RECORD_HEAD].copy_from_slice(&[kind, id, 0, lo, hi]);
            at += RECORD_HEAD;
            x.buf[at..at + body.len()].copy_from_slice(body);
            at += body.len();
        }
        x.length = at as u32;
        x
    }

    /// Names at the same indices as the C-owned table.
    fn claim(id: u32) -> CText {
        CText::of(match id {
            0 => c"AddBuildTask6",
            1 => c"SetBuildTaskTransferredMoney",
            3 => c"PayBuildPlotSize",
            4 => c"ExtendBuildPlot",
            _ => c"ReserveBuildPlot",
        })
    }

    fn read<'a>(x: &mut Rx, purchase: bool, ids: &'a mut [u8; RECORDS_MAX * 8]) -> Detail<'a> {
        let marker: &[u8] = if purchase { b"purchase" } else { b"" };
        inspect(Address::new(core::ptr::from_mut(x) as usize), marker, ids, claim).unwrap()
    }

    /// Resolve the local station exactly and leave both coordinates and the replay cursor untouched.
    #[test]
    fn licence_receipt_uses_the_next_record_and_local_station() {
        let mut body = [0; 26];
        body[0] = REF;
        for (i, byte) in body[2..].iter_mut().enumerate() {
            *byte = (11 * i) as u8;
        }
        for (index, station) in [(1, SHIP), (2, 0), (3, 0)] {
            body[1] = index; // index 3 is earlier than the plot record but not the debit
            let mut x = batch(&[(KIND_CALL, 3, &body)]);
            assert_eq!(debit(&mut x, 1, true, claim), Some("licence"));
            let mut quote = [0; 32];
            quote[..8].copy_from_slice(&station.to_le_bytes());
            quote[8..].copy_from_slice(&body[2..]);
            let rx = Address::new(core::ptr::from_mut(&mut x) as usize);
            assert_eq!(detail(rx, b"licence", &mut [0; RECORDS_MAX * 8]), Ok(Detail::Licence(quote)));
            assert_eq!((x.record, x.at, x.strings, x.pool_length, x.ran[4]), (3, 42, 0, 0, 0));
        }
    }

    /// The BCC reader starts at the supplied body, even behind a long header. Only C frames long batches.
    #[test]
    fn licence_body_is_independent_of_framing() {
        let mut x = batch(&[]);
        let start = x.at as usize;
        x.buf[start..start + 7].copy_from_slice(&[KIND_CALL, 3, 0, 26, 0, 0, 0]);
        let at = start + 7;
        x.buf[at..at + 2].copy_from_slice(&[REF, 0]);
        x.buf[at + 2..at + 14].fill(42);
        x.buf[at + 14..at + 26].fill(23);
        let mut quote = [0; 32];
        quote[..8].copy_from_slice(&317_u64.to_le_bytes());
        quote[8..20].fill(42);
        quote[20..].fill(23);
        let rx = Address::new(core::ptr::from_mut(&mut x) as usize);
        assert_eq!(licence(rx, at, 26, 4), Ok(quote));
    }

    /// A bad B or a spare or missing coordinate byte must stop the payment before Lua.
    #[test]
    fn licence_body_must_be_exact() {
        let mut body = [0; 282];
        body[..2].copy_from_slice(&[REF, 1]);
        let mut ids = [0; RECORDS_MAX * 8];
        let mut forward = [0; 26];
        forward[..2].copy_from_slice(&[REF, 4]);
        for invalid in [&body[..25], &body[..27], &body[..], &forward, &[99; 25], &[]] {
            let mut x = batch(&[(KIND_CALL, 3, invalid)]);
            let rx = Address::new(core::ptr::from_mut(&mut x) as usize);
            assert_eq!(detail(rx, b"licence", &mut ids), Err(c"ui_build_record"));
        }
        let mut x = batch(&[(KIND_CALL, 3, &[NULL; 25])]);
        let rx = Address::new(core::ptr::from_mut(&mut x) as usize);
        assert_eq!(detail(rx, b"licence", &mut ids), Ok(Detail::Licence([0; 32])));
    }

    /// Every outcome consumes the licence marker before another order can see it.
    #[test]
    fn licence_only_depends_on_the_immediately_preceding_shared_debit() {
        let pay = (KIND_CALL, 3, &[][..]);
        for (ran, blocked) in [(1, false), (2, true), (3, true)] {
            let mut x = batch(&[pay, pay]);
            assert_eq!(debit(&mut x, 1, true, claim), Some("licence"));
            x.ran[3] = ran;
            x.record = 4;
            assert_eq!(unpaid(&mut x, claim(3), true), blocked);
            assert_eq!(x.purchase, 0);
            x.record = 5;
            assert!(!unpaid(&mut x, claim(3), true));
            assert!(!unpaid(&mut x, claim(0), true));
        }
        let mut x = batch(&[pay]);
        assert_eq!(debit(&mut x, 1, false, claim), None);
        assert_eq!(debit(&mut x, 2, true, claim), None);
        assert!(!unpaid(&mut x, claim(3), true));
        for intervening in [(KIND_LUA, 1), (KIND_CALL, 2), (KIND_CALL, 4)] {
            let mut x = batch(&[(intervening.0, intervening.1, &[]), pay]);
            assert_eq!(debit(&mut x, 1, true, claim), None);
            assert_eq!(x.purchase, 0);
        }
    }

    /// A shopping list may span several ships but cannot pay a subsequent licence.
    #[test]
    fn yard_payment_still_covers_its_whole_entry() {
        for shared in [true, false] {
            let mut x =
                batch(&[(KIND_CALL, 0, &[]), (KIND_CALL, 1, &[]), (KIND_CALL, 0, &[]), (KIND_CALL, 3, &[])]);
            assert_eq!(debit(&mut x, 1, shared, claim), Some("purchase"));
            x.ran[3] = 3;
            for (record, call, blocked) in [(4, 0, true), (5, 1, false), (6, 0, true), (7, 3, false)] {
                x.record = record;
                assert_eq!(unpaid(&mut x, claim(call), shared), blocked);
            }
            assert_eq!(x.purchase, 0);
        }
    }

    #[test]
    fn a_mixed_order_needs_its_debit_and_its_repair() {
        let money = |id| CText::of(if id == 1 { c"SetBuildTaskTransferredMoney" } else { c"AddBuildTask6" });
        let mut x = batch(&[(KIND_CALL, 1, &[REF, 3])]);
        for (debit, signal, blocked) in [(3, 3, true), (3, 1, true), (1, 3, true), (1, 1, false)] {
            x.ran[1..3].copy_from_slice(&[debit, signal]);
            assert_eq!(unpaid_repair(&x, 3, money), blocked);
        }
        x.ran[1..3].fill(3);
        x.buf[42 + RECORD_HEAD + 1] = 0; // the annotation belongs to an earlier task
        assert!(!unpaid_repair(&x, 3, money));
        x.buf[42 + RECORD_HEAD + 1] = 3;
        x.buf[43] = 0; // another task, no marker on this one
        assert!(!unpaid_repair(&x, 3, money));
        x.records = 4;
        assert!(!unpaid_repair(&x, 3, money));
    }

    #[test]
    fn sale_returns_only_the_current_local_hulls() {
        let x = batch(&[(KIND_CALL, 0, &[]), (KIND_CALL, 0, &[]), (KIND_LUA, 1, &[])]);
        let ships = [100, SHIP, SHIP + 1, 200];
        let mut ids = [0; RECORDS_MAX * 8];
        let mut expected = [0; 16];
        expected[..8].copy_from_slice(&SHIP.to_le_bytes());
        expected[8..].copy_from_slice(&(SHIP + 1).to_le_bytes());
        assert_eq!(sale(&x, 6, 1, &ships, &mut ids), Ok(Detail::Hulls(&expected)));
        assert_eq!(sale(&x, 5, 1, &ships, &mut ids), Ok(Detail::Hulls(&expected[..8])));
        for (end, sold) in [(4, 1), (8, 1), (6, 3)] {
            assert_eq!(sale(&x, end, sold, &ships, &mut ids), Err(c"ui_build_record"));
        }
    }

    #[test]
    fn only_this_payment_and_keep_duplicate_ids_for_lua() {
        let ship = (KIND_CALL, 0, &[REF, 0, REF, 1][..]);
        let mut x = batch(&[
            ship,
            (KIND_CALL, 1, &[]),
            (KIND_CALL, 0, &[REF, 0, NULL]),
            ship,
            (KIND_LUA, 1, &[]),
            ship,
        ]);
        let mut ids = [0; RECORDS_MAX * 8];
        let mut twice = [0; 16];
        twice[..8].copy_from_slice(&SHIP.to_le_bytes());
        twice[8..].copy_from_slice(&SHIP.to_le_bytes());
        assert_eq!(read(&mut x, true, &mut ids), Detail::Hulls(&twice));
        assert_eq!((x.record, x.at, x.strings, x.pool_length), (3, 42, 0, 0));
    }

    #[test]
    fn new_build_does_not_hide_a_missing_station_or_ship() {
        let mut ids = [0; RECORDS_MAX * 8];
        let mut x = batch(&[(KIND_CALL, 0, &[REF, 0, NULL])]);
        assert_eq!(read(&mut x, true, &mut ids), Detail::Plain);
        for missing in [[REF, 0, REF, 2], [REF, 2, REF, 1]] {
            let mut x = batch(&[(KIND_CALL, 0, &missing)]);
            assert_eq!(read(&mut x, true, &mut ids), Detail::Hulls(&[0; 8]));
        }
    }

    #[test]
    fn repair_signal_must_follow_the_debit_directly() {
        let signal = (KIND_LUA, 4, &[4, 5, 6][..]);
        let mut ids = [0; RECORDS_MAX * 8];
        let mut x = batch(&[signal]);
        let payload =
            c_api::buf_address(Address::new(core::ptr::from_mut(&mut x) as usize), 42 + RECORD_HEAD);
        assert_eq!(read(&mut x, false, &mut ids), Detail::Repair { payload, length: 3, task: None });
        let mut x = batch(&[(KIND_LUA, 3, &[]), signal]);
        assert_eq!(read(&mut x, false, &mut ids), Detail::Plain);
    }

    #[test]
    fn repair_signal_binds_the_following_local_task_and_exact_amount() {
        let signal = (KIND_LUA, 4, &[4, 5, 6][..]);
        let mut amount = [0; 10];
        amount[..2].copy_from_slice(&[REF, 5]);
        amount[2..].copy_from_slice(&232877_u64.to_le_bytes());
        let mut quote = [0; 24];
        quote[..8].copy_from_slice(&317_u64.to_le_bytes());
        quote[8..16].copy_from_slice(&SHIP.to_le_bytes());
        quote[16..].copy_from_slice(&amount[2..]);
        for (ship, index, expect) in [
            (1, 5, Some(quote)),
            (1, 3, None),
            (
                2,
                5,
                Some({
                    let mut missing = quote;
                    missing[..16].fill(0);
                    missing
                }),
            ),
        ] {
            amount[1] = index;
            let mut x = batch(&[signal, (KIND_CALL, 0, &[REF, 0, REF, ship]), (KIND_CALL, 1, &amount)]);
            let mut ids = [0; RECORDS_MAX * 8];
            assert!(matches!(read(&mut x,false,&mut ids), Detail::Repair {task,..} if task==expect));
            assert_eq!((x.record, x.at, x.strings, x.pool_length), (3, 42, 0, 0));
        }
    }
}
