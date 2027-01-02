//! The Lua surface (C's ui_build_lua.h): the gate.ui_build* methods of the build and assets families, on the UI
//! thread. Callers in tools/dev/: the probe (native_gate_probe.lua), the build core
//! (native_gate_ui_build_core.lua), the replay core. A malformed batch or a record that fails at the apply stops
//! the replay (uirep_async_fail).
use x4::float::{to_u32_c, to_u64_c};
use x4::lua::Lua;
use x4::math::floor;
use x4::{Address, CText, Row};

use super::c_api;
use super::payment::{self, Detail};
use super::sale_quote::Quote;
use super::state::STATE;
use super::types::{EVENT_MAX, FACTION_ID, LUA_MAX, RECORDS_MAX, RX_IDLE, SLOTS};
use super::{batch_flush, claims_arm, parts_join, plot_size, record_apply, rows_write};

/// `value` is a whole number in `low..=high` (C's isfinite, floor and range checks).
fn whole_in(value: f64, low: f64, high: f64) -> bool {
    value.is_finite() && floor(value) == value && value >= low && value <= high
}

/// Pushes `why`'s text.
fn push_why(lua: &mut Lua, why: CText) {
    lua.push_text(why.bytes().unwrap_or(&[]));
}

/// gate.ui_build(factions[, faction_ids]): 1, or 0 and why. factions 1 is factions mode; faction_ids
/// "player,x4lan_player2,..." is the identity plan's faction of each slot.
pub fn ui_build(lua: &mut Lua) -> i32 {
    let factions = lua.number(1);
    let ids = lua.text(2);
    claims_arm::refuse(CText::of(c"arguments"));
    let ok = (factions == 0.0 || factions == 1.0)
        && c_api::accept_ui() != 0
        && ids.is_none_or(|ids| ids.len() < SLOTS * (FACTION_ID + 1) && claims_arm::faction_ids(Some(ids)))
        && claims_arm::arm(i32::from(factions == 1.0)) != 0;
    lua.push_flag(ok);
    if ok {
        return 1;
    }
    push_why(lua, STATE.arm_why.get());
    2
}

/// Isolate the payment and its hulls from any unrelated records already captured.
fn add_sale(n: u32, selection: &[u8], why: &mut CText) -> bool {
    let quote = match Quote::read(selection) {
        Ok(quote) => quote,
        Err(reason) => {
            *why = CText::of(reason);
            return false;
        }
    };
    if STATE.open_records.get() != 0 && !batch_flush::flush() {
        *why = CText::of(c"incomplete_sale");
        return false;
    }
    if c_api::add_lua(2, n, true, why) == 0 {
        return false;
    }
    STATE.open_sale.set(quote);
    true
}

/// gate.ui_build_add(id, hex[, scoped[, sale]]): a Lua record, the replay codec's bytes, into this client's batch;
/// scoped 1: made inside a construction scope. A sale passes its local yard and hulls separately. 1, or 0 and why.
pub fn ui_build_add(lua: &mut Lua) -> i32 {
    let id = lua.number(1);
    let scoped = lua.number(3);
    let text = lua.text(2);
    let sale = if id == 2.0 { lua.text(4) } else { None };
    let mut why = CText::of(c"arguments");
    let ok = c_api::accept_ui() != 0
        && STATE.armed.get() != 0
        && whole_in(id, 1.0, f64::from(LUA_MAX))
        && text.is_some_and(|text| match (c_api::unhex_record(text), sale) {
            (Some(n), Some(selection)) => scoped == 1.0 && add_sale(n, selection, &mut why),
            (Some(n), None) => c_api::add_lua(to_u32_c(id), n, scoped == 1.0, &mut why) != 0,
            (None, _) => false,
        });
    if !ok && STATE.armed.get() != 0 {
        let what = if id == 1.0 {
            c"TransferPlayerMoneyTo"
        } else if id == 2.0 {
            c"TransferMoneyToPlayer"
        } else if id == 3.0 {
            c"SetComponentName"
        } else if id == 5.0 {
            c"InstallShipMod"
        } else {
            c"SignalObject"
        };
        super::refusal_note::note(CText::of(what), why);
    }
    lua.push_flag(ok);
    if ok {
        return 1;
    }
    push_why(lua, why);
    2
}

/// gate.ui_build_flush(): the open batch goes out now. 1 sent, 0 nothing or dropped.
pub fn ui_build_flush(lua: &mut Lua) -> i32 {
    let sent = c_api::accept_ui() != 0 && STATE.armed.get() != 0 && batch_flush::flush();
    lua.push_flag(sent);
    1
}

/// gate.ui_build_part(slot, hex): one part at its apply, every client. 1 the batch is whole, 0 more to come, nil
/// and why when dropped as torn; a malformed batch stops the replay.
pub fn ui_build_part(lua: &mut Lua) -> i32 {
    let slot = lua.number(1);
    let text = lua.text(2);
    let mut data = [0u8; EVENT_MAX];
    let mut why = CText::from_c(core::ptr::null());
    let mut answer = parts_join::Part::Stop;
    if c_api::accept_ui() != 0 && STATE.armed.get() != 0 && whole_in(slot, 1.0, SLOTS as f64) {
        let n = text.and_then(|text| c_api::unhex(text, &mut data));
        if let Some(n) = n {
            answer = parts_join::part(to_u32_c(slot), &data[..n as usize], &mut why);
        }
    }
    match answer {
        parts_join::Part::Whole => {
            lua.push_number(1.0);
            return 1;
        }
        parts_join::Part::More => {
            lua.push_number(0.0);
            return 1;
        }
        parts_join::Part::Stop if STATE.armed.get() != 0 => {
            c_api::async_fail(if why.is_null() { CText::of(c"ui_build") } else { why });
        }
        _ => {}
    }
    lua.push_nil();
    push_why(lua, if why.is_null() { CText::of(c"ui_build") } else { why });
    2
}

/// gate.ui_build_step(slot, tick): the next record of the slot's whole batch: 'ran', what | 'lua', id, hex, scope |
/// 'done', what | nil, why (stopped). Transfers also report their link, with the local ship IDs or repair
/// signal as a sixth value for a shared sale, refit or repair.
pub fn ui_build_step(lua: &mut Lua) -> i32 {
    let slot = lua.number(1);
    let tick = lua.number(2);
    let mut what = [0u8; 128];
    let mut step = record_apply::Step::stopped();
    let mut crew = [0u64; 6];
    if c_api::accept_ui() != 0
        && STATE.armed.get() != 0
        && c_api::replaying() != 0
        && whole_in(slot, 1.0, SLOTS as f64)
        && tick.is_finite()
        && tick >= 1.0
    {
        let answer = lua.number(3);
        let review = if whole_in(answer, -3.0, 1.0) { answer as i32 } else { -3 };
        step = record_apply::step_reviewed(
            to_u32_c(slot),
            to_u64_c(tick),
            &c_api::What::of(&mut what),
            review,
            &mut crew,
        );
    }
    let what_text = &what[..what.iter().position(|&b| b == 0).unwrap_or(what.len())];
    let mut ids = [0; RECORDS_MAX * 8];
    let mut detail = Detail::Plain;
    let sale = step.lua == 2 && what_text == b"sale" && STATE.factions.get() == 0;
    if step.answer == 2 && (step.lua == 1 || sale) {
        let index = to_u32_c(slot) as usize - 1;
        let rx = c_api::rx_address(index);
        let checked = if sale {
            let end = STATE.sale_end.at(index);
            let sold = STATE.sale_count.get();
            STATE.sale_ships.with_mut(|ships| payment::sale(c_api::rx_mut(rx), end, sold, ships, &mut ids))
        } else {
            payment::detail(rx, what_text, &mut ids)
        };
        match checked {
            Ok(extra) => detail = extra,
            Err(reason) => {
                c_api::rx_mut(rx).state = RX_IDLE;
                step.answer = -1;
                step.why = CText::of(reason);
            }
        }
    }
    match step.answer {
        5 => {
            lua.push_text(b"captain");
            for value in &crew[..4] {
                lua.push_text(&value.to_le_bytes());
            }
            5
        }
        4 => {
            lua.push_text(b"claim");
            lua.push_text(&crew[0].to_le_bytes());
            lua.push_text(&crew[1].to_le_bytes());
            3
        }
        3 => {
            // Copy 64-bit IDs and NPC seeds as bytes. A Lua number would lose low bits.
            lua.push_text(b"crew");
            lua.push_text(&crew[0].to_le_bytes());
            lua.push_text(&crew[1].to_le_bytes());
            for i in [2, 4] {
                lua.push_text(c_api::bytes_at(Address::new(crew[i] as usize), crew[i + 1] as usize * 8));
            }
            5
        }
        1 => {
            lua.push_text(b"ran");
            lua.push_text(what_text);
            // Return the local ID only for a sale that ran, never for a refused quote.
            if what_text == b"SellPlayerShip" && STATE.sale_tick.get() == to_u64_c(tick) {
                let count = STATE.sale_count.get();
                if count != 0 {
                    lua.push_text(&STATE.sale_ships.at(count - 1).to_le_bytes());
                    return 3;
                }
            }
            2
        }
        2 => {
            lua.push_text(b"lua");
            lua.push_number(f64::from(step.lua));
            lua.push_text(c_api::hex_of(step.payload, step.length));
            lua.push_number(f64::from(step.scope));
            if let Some((ship, order)) = step.workbench {
                let rx = c_api::rx_address(to_u32_c(slot) as usize - 1);
                let head = super::types::HEAD;
                lua.push_text(&ship.to_le_bytes());
                lua.push_text(&c_api::rx_mut(rx).buf[head..][order.ware]);
                let payment = c_api::buf_address(rx, head + order.payment.start);
                lua.push_text(c_api::hex_of(payment, order.payment.len() as u32));
                return 7;
            }
            match detail {
                Detail::Hulls(ships) => {
                    lua.push_flag(true);
                    lua.push_text(ships);
                    return 6;
                }
                Detail::Repair { payload, length, task } => {
                    // Lua has copied the debit. Its hex buffer can now hold the following signal.
                    lua.push_number(2.0);
                    lua.push_text(c_api::hex_of(payload, length));
                    if let Some(quote) = task {
                        lua.push_text(&quote);
                        return 7;
                    }
                    return 6;
                }
                Detail::Licence(quote) => {
                    lua.push_number(3.0);
                    lua.push_text(&quote);
                    return 6;
                }
                Detail::Plain => {}
            }
            if step.lua == 1 || step.lua == 2 {
                lua.push_flag(if step.lua == 1 { what_text == b"purchase" } else { what_text == b"sale" });
                return 5;
            }
            4
        }
        0 => {
            lua.push_text(b"done");
            lua.push_text(what_text);
            2
        }
        _ => {
            if STATE.armed.get() != 0 {
                c_api::async_fail(step.why);
            }
            lua.push_nil();
            push_why(lua, step.why);
            2
        }
    }
}

/// gate.ui_build_lua_done(slot, ok): what the stock Lua function made of the Lua record; it joins the batch's hash.
pub fn ui_build_lua_done(lua: &mut Lua) -> i32 {
    let slot = lua.number(1);
    let ok = lua.number(2);
    let done = c_api::accept_ui() != 0
        && STATE.armed.get() != 0
        && whole_in(slot, 1.0, SLOTS as f64)
        && parts_join::lua_done(to_u32_c(slot), ok == 1.0);
    if !done && STATE.armed.get() != 0 {
        c_api::async_fail(CText::of(c"ui_build_lua"));
    }
    lua.push_flag(done);
    1
}

/// A decimal runtime ID: every digit folded in as C does (wrapping), and whether every character was a digit.
fn runtime_of(text: &[u8]) -> (u64, bool) {
    let runtime = text
        .iter()
        .filter(|ch| ch.is_ascii_digit())
        .fold(0u64, |runtime, &ch| runtime.wrapping_mul(10).wrapping_add(u64::from(ch - b'0')));
    (runtime, text.iter().all(u8::is_ascii_digit))
}

/// gate.ui_build_plan(station, spec): a scripted station plan commit of this client's slot ("macro,connection,pred,
/// predconnection,x,y,z;..."), in a local phase. 1, or 0 and why.
pub fn ui_build_plan(lua: &mut Lua) -> i32 {
    let station = lua.text(1);
    let spec = lua.text(2);
    let mut why = CText::of(c"arguments");
    let mut ok = false;
    if c_api::accept_ui() != 0
        && let (Some(station), Some(spec)) = (station, spec)
        && !station.is_empty()
        && station.len() < 21
        && !spec.is_empty()
        && spec.len() < 2048
    {
        let (runtime, digits) = runtime_of(station);
        ok = digits && runtime != 0 && c_api::script_plan(runtime, spec, &mut why) != 0;
    }
    lua.push_flag(ok);
    if ok {
        return 1;
    }
    push_why(lua, why);
    2
}

/// gate.ui_build_planned(station): the station's planned sequence as the plan family sees it: its fingerprint in 16
/// hex digits and its entry count; nil and why when it cannot be read.
pub fn ui_build_planned(lua: &mut Lua) -> i32 {
    let station = lua.text(1);
    let mut why = CText::of(c"arguments");
    let mut runtime = 0u64;
    let mut ok = c_api::accept_ui() != 0 && station.is_some_and(|s| !s.is_empty() && s.len() < 21);
    if ok && let Some(station) = station {
        let (value, digits) = runtime_of(station);
        runtime = value;
        ok = digits;
    }
    if ok && (STATE.armed.get() == 0 || STATE.construct_ready.get() == 0) {
        ok = false;
        why = CText::of(c"plan_off");
    }
    let object = if ok && runtime != 0 { c_api::component_of(runtime) } else { x4::Address::NULL };
    if ok && (object.is_null() || c_api::is_container(object) == 0) {
        ok = false;
        why = CText::of(if object.is_null() { c"unmapped" } else { c"container" });
    }
    if !ok {
        lua.push_nil();
        push_why(lua, why);
        return 2;
    }
    let planned = c_api::planned(object);
    let count = if planned.is_null() { 0 } else { c_api::entry_count(planned) };
    let mut hex = [0u8; 17];
    Row::begin(&mut hex).append_hex64(c_api::fingerprint(planned));
    lua.push_text(&hex[..16]);
    lua.push_number(count as f64);
    2
}

/// gate.ui_build_plot(station, least...): what the menus show of a station's build plot whose modules need six halves of
/// at least so many metres: 0 as it stands, 1 this player's own size, still on its way, 2 cut to what the sliders can
/// show; then its six halves in metres (+x, +y, +z, -x, -y, -z). nil: not known.
pub fn ui_build_plot(lua: &mut Lua) -> i32 {
    let (station, digits) = lua.text(1).map_or((0, false), runtime_of);
    let least = [2, 3, 4, 5, 6, 7].map(|n| lua.number(n) as f32);
    let on = c_api::accept_ui() != 0
        && STATE.armed.get() != 0
        && digits
        && station != 0
        && least.iter().all(|half| half.is_finite())
        && !c_api::component_of(station).is_null();
    let Some(stands) = on.then(|| super::calls_capture::plot_stands(station)).flatten() else {
        lua.push_nil();
        return 1;
    };
    let (shown, halves) = plot_size::show(station, &stands, &least, c_api::tick());
    lua.push_number(f64::from(shown as u8));
    for half in halves {
        lua.push_number(f64::from(half));
    }
    7
}

/// A row of `capacity` bytes from `write` pushed, nil when it is empty or cut (C's 0 < n < capacity).
fn push_row<const N: usize>(lua: &mut Lua, on: bool, write: impl FnOnce(&mut Row<'_>) -> i32) {
    let mut out = [0u8; N];
    let n = if on {
        let mut row = Row::begin(&mut out);
        write(&mut row)
    } else {
        0
    };
    if n != 0 {
        lua.push_text(&out[..n as usize]);
    } else {
        lua.push_nil();
    }
}

/// gate.ui_build_frame(tick): UI_BUILD_FRAME, nil when off.
pub fn ui_build_frame(lua: &mut Lua) -> i32 {
    let tick = lua.number(1);
    let on = c_api::accept_ui() != 0 && STATE.armed.get() != 0 && tick.is_finite() && tick >= 0.0;
    push_row::<96>(lua, on, |row| rows_write::frame_text(row, to_u64_c(tick)));
    1
}

/// gate.ui_build_status(): UI_BUILD_STATUS, nil when off.
pub fn ui_build_status(lua: &mut Lua) -> i32 {
    let on = c_api::accept_ui() != 0 && STATE.armed.get() != 0;
    push_row::<512>(lua, on, rows_write::status);
    1
}

/// gate.ui_build_refusals(): "tick:what:why,..." since the last call, nil when none.
pub fn ui_build_refusals(lua: &mut Lua) -> i32 {
    let mut out = [0u8; 2048];
    let n = if c_api::accept_ui() != 0 && STATE.armed.get() != 0 {
        rows_write::refusals_text(&mut out)
    } else {
        0
    };
    if n != 0 {
        lua.push_text(&out[..n as usize]);
    } else {
        lua.push_nil();
    }
    1
}
