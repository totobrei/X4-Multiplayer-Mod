//! Capture a construction task by list and index. Resolve it with the local container at replay.
use x4::Address;
use x4::c::Reader;

use super::x4_needs::{TASK_LISTS, TASK_MAX, TASK_STRIDE, TASKS};

/// Reject reversed, partial and unreasonably large vectors.
fn count(begin: u64, end: u64) -> Option<u32> {
    let bytes = end.checked_sub(begin)?;
    (bytes.is_multiple_of(8) && bytes / 8 <= u64::from(TASK_MAX)).then_some((bytes / 8) as u32)
}

/// The vector on this container. A missing task block denotes two empty lists.
fn vector(container: Address, list: u32) -> Option<(Address, u32)> {
    if container.is_null() || list >= TASK_LISTS {
        return None;
    }
    let tasks = Reader::GATE.read::<u64>(container.offset(TASKS))?;
    if tasks == 0 {
        return Some((Address::new(0), 0));
    }
    let base = Address::new(tasks as usize).offset(list as usize * TASK_STRIDE);
    let [begin, end] = Reader::GATE.read::<[u64; 2]>(base)?;
    Some((Address::new(begin as usize), count(begin, end)?))
}

/// Look for the local ID in the queued list first, then the running list.
pub fn find(container: Address, id: u64) -> Option<(u32, u32)> {
    if id == 0 {
        return None;
    }
    for list in 0..TASK_LISTS {
        let (begin, len) = vector(container, list)?;
        for index in 0..len {
            if Reader::GATE.read::<u64>(begin.offset(index as usize * 8)) == Some(id) {
                return Some((list, index));
            }
        }
    }
    None
}

/// Zero means the task is gone and the batch skips this record.
pub fn at(container: Address, list: u32, index: u32) -> u64 {
    let Some((begin, len)) = vector(container, list) else {
        return 0;
    };
    if index >= len {
        return 0;
    }
    Reader::GATE.read::<u64>(begin.offset(index as usize * 8)).unwrap_or(0)
}

/// The nearest task with the mark in a list (`len` IDs, `id_at`), the lower place on a tie; `index` None: the
/// list a queued task moved to when it started (its first). Zero: no task with the mark.
fn nearest(
    len: u32,
    id_at: impl Fn(u32) -> u64,
    index: Option<u32>,
    mark: u32,
    mark_of: impl Fn(u64) -> u32,
) -> u64 {
    let mut best: Option<(u32, u64)> = None;
    for i in 0..len {
        let d = match index {
            Some(at) => i.abs_diff(at),
            None => i,
        };
        if best.is_none_or(|(b, _)| d < b) {
            let id = id_at(i);
            if id != 0 && mark_of(id) == mark {
                best = Some((d, id));
            }
        }
    }
    best.map_or(0, |(_, id)| id)
}

/// The task a marked record names (C's uibuild_task_pick), from what every PC in sync has alike; zero: gone.
pub fn pick(container: Address, list: u32, index: u32, mark: u32, mark_of: impl Fn(u64) -> u32) -> u64 {
    if mark == 0 {
        return 0;
    }
    for l in list..TASK_LISTS {
        let Some((begin, len)) = vector(container, l) else {
            return 0;
        };
        let id_at = |i: u32| Reader::GATE.read::<u64>(begin.offset(i as usize * 8)).unwrap_or(0);
        let id = nearest(len, id_at, (l == list).then_some(index), mark, &mark_of);
        if id != 0 {
            return id;
        }
    }
    0
}

/// Ranked K: flags/list, u16 rank, u16 matching orders here, u32 mark, u64 step, u16
/// matching orders on the other list. Two adjacent u16s occupy the old little-endian word.
pub fn rank_valid(packed: u32) -> bool {
    let count = packed >> 16;
    count <= TASK_MAX && (packed & 0xffff) < count
}

/// Count only orders of the clicked model and faction. An unreadable row makes the count unknown.
pub fn rank(
    container: Address,
    list: u32,
    id: u64,
    mark: u32,
    mark_of: impl Fn(u64) -> u32,
) -> Option<(u32, u32)> {
    if mark == 0 {
        return None;
    }
    let mut at = None;
    let mut population = [0u32; 2];
    for (side, count) in population.iter_mut().enumerate() {
        let (begin, len) = vector(container, list ^ side as u32)?;
        for i in 0..len {
            let value = Reader::GATE.read::<u64>(begin.offset(i as usize * 8))?;
            let key = mark_of(value);
            if key == 0 {
                return None;
            }
            if key == mark {
                if value == id && (side != 0 || at.replace(*count).is_some()) {
                    return None;
                }
                *count += 1;
            }
        }
    }
    Some(((population[0] << 16) | at?, population[1]))
}

const HISTORY: usize = 64;

/// One side of a wharf. Save the original IDs and their marks even if X4 drops them immediately.
struct Orders {
    gone: x4::Cell<[[bool; TASK_MAX as usize]; HISTORY]>,
    ids: x4::Cell<[[u64; TASK_MAX as usize]; HISTORY]>,
    marks: x4::Cell<[[u32; TASK_MAX as usize]; HISTORY]>,
    pending: x4::Cell<[u64; TASK_MAX as usize]>,
    pending_marks: x4::Cell<[u32; TASK_MAX as usize]>,
}

impl Orders {
    const fn new() -> Self {
        Self {
            gone: x4::Cell::new([[false; TASK_MAX as usize]; HISTORY]),
            ids: x4::Cell::new([[0; TASK_MAX as usize]; HISTORY]),
            marks: x4::Cell::new([[0; TASK_MAX as usize]; HISTORY]),
            pending: x4::Cell::new([0; TASK_MAX as usize]),
            pending_marks: x4::Cell::new([0; TASK_MAX as usize]),
        }
    }

    fn snapshot(&self, yard: Address, list: u32, mark_of: impl Fn(u64) -> u32) -> Option<usize> {
        let (begin, len) = vector(yard, list)?;
        let n = len as usize;
        if n != 0 && !self.pending.with_mut(|ids| begin.read_slice(&mut ids[..n])) {
            return None;
        }
        for i in 0..n {
            self.pending_marks.set_at(i, mark_of(self.pending.at(i)));
        }
        Some(n)
    }

    fn publish(&self, at: usize, n: usize) {
        self.gone.with_mut(|gone| gone[at][..n].fill(false));
        self.pending.with_mut(|src| self.ids.with_mut(|ids| ids[at][..n].copy_from_slice(&src[..n])));
        self.pending_marks
            .with_mut(|src| self.marks.with_mut(|marks| marks[at][..n].copy_from_slice(&src[..n])));
    }
}

/// The local task numbers before a successful cancellation. The same row can have a different
/// number on a joining PC. A number from another PC must never select a task here.
#[derive(Clone, Copy)]
pub struct Before {
    station: u64,
    tick: u64,
    list: u32,
    counts: [Option<usize>; TASK_LISTS as usize],
}

impl Before {
    const EMPTY: Self = Self { station: 0, tick: 0, list: 0, counts: [None; TASK_LISTS as usize] };
}

/// One image per changed list and step. The UI thread takes it just before calling X4 and
/// publishes it only after X4 reports success. A stale record beyond either bound is refused.
pub struct Changes {
    rows: x4::Cell<[Before; HISTORY]>,
    orders: [Orders; 2],
    end: x4::Cell<usize>,
    retired: x4::Cell<u64>,
    additions: x4::Cell<[(u64, u64, u64); HISTORY]>,
    added_end: x4::Cell<usize>,
    added_retired: x4::Cell<u64>,
}

impl Changes {
    pub const fn new() -> Self {
        Self {
            rows: x4::Cell::new([Before::EMPTY; HISTORY]),
            orders: [Orders::new(), Orders::new()],
            end: x4::Cell::new(0),
            retired: x4::Cell::new(0),
            additions: x4::Cell::new([(0, 0, 0); HISTORY]),
            added_end: x4::Cell::new(0),
            added_retired: x4::Cell::new(0),
        }
    }

    pub fn clear(&self) {
        self.end.set(0);
        self.retired.set(0);
        self.added_end.set(0);
        self.added_retired.set(0);
    }

    /// X4 returns a different local task number on each PC. Keep it here, never on the wire.
    pub fn added(&self, station: u64, tick: u64, id: u64) {
        let n = self.added_end.get();
        self.additions.with_mut(|rows| {
            let at = n % rows.len();
            if n >= rows.len() {
                self.added_retired.set(rows[at].1);
            }
            rows[at] = (station, tick, id);
        });
        self.added_end.bump();
    }

    /// A purchase after the click can mask an automatic promotion by restoring the same count.
    fn newer(&self, station: u64, id: u64, source: u64) -> bool {
        let end = self.added_end.get();
        self.additions.with_mut(|rows| {
            (end.saturating_sub(rows.len())..end)
                .rev()
                .map(|n| rows[n % rows.len()])
                .take_while(|&(_, tick, _)| tick > source)
                .any(|(yard, _, task)| yard == station && task == id)
        })
    }

    /// Legacy records use the first change in the selected list. Ranked clicks use the
    /// first change at the station (TASK_LISTS), before a change to either population.
    fn first(&self, station: u64, list: u32, source: u64) -> Option<usize> {
        self.rows.with_mut(|rows| {
            let end = self.end.get();
            (end.saturating_sub(rows.len())..end).map(|i| i % rows.len()).find(|&i| {
                rows[i].tick > source
                    && rows[i].station == station
                    && (list == TASK_LISTS || rows[i].list == list)
            })
        })
    }

    pub fn before(
        &self,
        station: u64,
        container: Address,
        tick: u64,
        list: u32,
        mark_of: impl Fn(u64) -> u32,
    ) -> Option<Before> {
        if tick != 0 && self.first(station, list, tick - 1).is_some() {
            return None;
        }
        let counts = core::array::from_fn(|i| self.orders[i].snapshot(container, i as u32, &mark_of));
        Some(Before { station, tick, list, counts })
    }

    pub fn cancelled(&self, before: Option<Before>, station: u64, id: u64) {
        if let Some(before) = before {
            let n = self.end.get();
            let at = n % HISTORY;
            if n >= HISTORY {
                self.retired.set(self.rows.at(at).tick);
            }
            self.rows.set_at(at, before);
            for (orders, count) in self.orders.iter().zip(before.counts) {
                orders.publish(at, count.unwrap_or(0));
            }
            self.end.bump();
        }
        // Keep the rank of a just-cancelled order even if X4 still shows it.
        for (list, orders) in self.orders.iter().enumerate() {
            orders.ids.with_mut(|ids| {
                for (at, tasks) in ids.iter().take(self.end.get()).enumerate() {
                    let row = self.rows.at(at);
                    let n = row.counts[list].unwrap_or(0);
                    if row.station == station
                        && let Some(index) = tasks[..n].iter().position(|&task| task == id)
                    {
                        orders.gone.set_at2(at, index, true);
                    }
                }
            });
        }
    }

    /// Bind an in-flight cancel to its own original row. A moved task can still be found,
    /// but a removed one must never fall back to another order of the same model.
    pub fn resolve(
        &self,
        station: u64,
        container: Address,
        source: u64,
        row: (u32, u32),
        mark: u32,
        mark_of: impl Fn(u64) -> u32,
    ) -> u64 {
        let (list, index) = row;
        if source < self.retired.get() {
            return 0;
        }
        if let Some(at) = self.first(station, list, source) {
            let orders = &self.orders[list as usize];
            if index as usize >= self.rows.at(at).counts[list as usize].unwrap_or(0)
                || orders.gone.at2(at, index as usize)
            {
                return 0;
            }
            let id = orders.ids.at2(at, index as usize);
            return if id != 0 && find(container, id).is_some() && mark_of(id) == mark { id } else { 0 };
        }
        pick(container, list, index, mark, mark_of)
    }

    /// Never chase a promoted order into the running list by model. A pre-edit snapshot can
    /// still prove the exact ID. Keep removed rows in the counts so a group stays addressable.
    pub fn ranked(
        &self,
        station: u64,
        container: Address,
        source: u64,
        row: (u32, u32, u32),
        mark: u32,
        mark_of: impl Fn(u64) -> u32,
    ) -> u64 {
        let (list, packed, other) = row;
        if source < self.retired.get() || source < self.added_retired.get() {
            return 0;
        }
        let before = self.first(station, TASK_LISTS, source);
        let mut selected = 0;
        for side in 0..TASK_LISTS {
            let which = list ^ side;
            let orders = &self.orders[which as usize];
            let (begin, len) = match before {
                Some(at) => {
                    let Some(n) = self.rows.at(at).counts[which as usize] else {
                        return 0;
                    };
                    (Address::NULL, n)
                }
                None => match vector(container, which) {
                    Some((begin, n)) => (begin, n as usize),
                    None => return 0,
                },
            };
            let mut matches = 0;
            for i in 0..len {
                let id = match before {
                    Some(at) => orders.ids.at2(at, i),
                    None => match Reader::GATE.read::<u64>(begin.offset(i * 8)) {
                        Some(id) => id,
                        None => return 0,
                    },
                };
                if self.newer(station, id, source) {
                    continue;
                }
                let key = before.map_or_else(|| mark_of(id), |at| orders.marks.at2(at, i));
                if key == 0 {
                    return 0;
                }
                if key == mark {
                    if side == 0
                        && matches == packed & 0xffff
                        && before.is_none_or(|at| !orders.gone.at2(at, i))
                    {
                        selected = id;
                    }
                    matches += 1;
                }
            }
            if matches != (if side == 0 { packed >> 16 } else { other }) {
                return 0;
            }
        }
        if selected == 0 {
            return 0;
        }
        // A task promoted since the earlier edit now requires a fresh menu decision.
        if before.is_some()
            && (find(container, selected).is_none_or(|(now, _)| now != list) || mark_of(selected) != mark)
        {
            return 0;
        }
        selected
    }
}

/// Session history for shared construction cancellations only.
pub static CHANGES: Changes = Changes::new();

/// Task vector boundary cases, independent of the game process.
#[cfg(test)]
mod tests {
    use super::*;

    /// Counts measure IDs. Reject partial or reversed spans before indexing.
    #[test]
    fn vector_bounds() {
        assert_eq!(count(24, 16), None);
        assert_eq!(count(8, 8), Some(0));
        assert_eq!(count(8, 32), Some(3));
        assert_eq!(count(8, 33), None);
        assert_eq!(count(0, u64::from(TASK_MAX) * 8), Some(TASK_MAX));
        assert_eq!(count(0, u64::from(TASK_MAX + 1) * 8), None);
    }

    /// "Cancel all" on two orders of one company: after the first is gone the second's place holds another
    /// company's order; the record takes its own company's nearest order, never the other one.
    #[test]
    fn marked_pick() {
        let mark_of = |id: u64| if id >= 0x500 { 7 } else { 9 };
        let near = |ids: &[u64], index: Option<u32>, mark: u32| {
            nearest(ids.len() as u32, |i| ids[i as usize], index, mark, mark_of)
        };
        assert_eq!(near(&[0x501, 0x502, 0x30], Some(1), 7), 0x502);
        assert_eq!(near(&[0x502, 0x30], Some(1), 7), 0x502);
        assert_eq!(near(&[0x30, 0x31], Some(1), 7), 0);
        assert_eq!(near(&[0x501, 0x30, 0x502], Some(1), 7), 0x501);
        assert_eq!(near(&[0x30, 0x502], None, 7), 0x502);
        assert_eq!(nearest(2, |i| [0, 0x30][i as usize], Some(0), 7, |_| 7), 0x30);
    }

    /// The stock task layout, with real guarded reads of the two test vectors.
    fn at_yard<R>(waiting: &[u64], building: &[u64], run: impl FnOnce(Address) -> R) -> R {
        let v = |ids: &[u64]| [ids.as_ptr() as usize, ids.as_ptr() as usize + size_of_val(ids), 0];
        let vectors = [v(waiting), v(building)];
        let mut yard = [0usize; TASKS / 8 + 1];
        yard[TASKS / 8] = vectors.as_ptr() as usize;
        let result = run(Address::new(yard.as_ptr() as usize));
        core::hint::black_box((&vectors, &yard));
        result
    }

    /// X4 starts one of two scouts before the first approval. It may also replace a finished
    /// scout in the other list. Only a fresh selection can cancel the successor.
    #[test]
    fn shared_ranked_automatic_promotion() {
        static HISTORY: Changes = Changes::new();
        let same = |_| 7;
        let capture = |c, id| {
            let (packed, other) = rank(c, 0, id, 7, same).unwrap();
            (0, packed, other)
        };
        let first = at_yard(&[101, 102], &[], |c| capture(c, 101));
        assert_eq!(first, (0, 0x20000, 0));
        assert!(rank_valid(first.1));
        assert!(!rank_valid(0));
        assert!(!rank_valid(0x20002));
        assert!(rank_valid(TASK_MAX << 16 | (TASK_MAX - 1)));
        assert!(!rank_valid((TASK_MAX + 1) << 16));
        let replay = |c| HISTORY.ranked(91, c, 90, first, 7, same);
        at_yard(&[301, 302], &[], |c| assert_eq!(replay(c), 301));
        at_yard(&[302], &[301], |c| assert_eq!(replay(c), 0));
        at_yard(&[302, 303], &[301], |c| assert_eq!(replay(c), 0));
        // Even both lists can look like the original after 301 finished and 303 was ordered.
        HISTORY.added(91, 91, 303);
        at_yard(&[302, 303], &[], |c| {
            assert_eq!(replay(c), 0);
            assert_eq!(HISTORY.ranked(91, c, 91, capture(c, 302), 7, same), 302);
            assert_eq!(HISTORY.ranked(91, c, 91, capture(c, 303), 7, same), 303);
        });
        // A purchase alone never invalidates the first click.
        at_yard(&[301, 302, 303], &[], |c| assert_eq!(replay(c), 301));
        at_yard(&[301, 302], &[], |c| {
            assert!(rank(c, 0, 301, 7, |id| if id == 301 { 7 } else { 0 }).is_none());
            for tick in 92..=156 {
                HISTORY.added(98, tick, tick);
            }
            assert_eq!(replay(c), 0);
            assert_eq!(HISTORY.ranked(91, c, 156, first, 7, same), 301);
            HISTORY.clear();
            assert_eq!(replay(c), 301);
        });
    }

    /// A different company may leave ahead of a group. Keep both original IDs through
    /// the first successful cancellation, then allow an explicit new order of the same model.
    #[test]
    fn shared_ranked_group_after_unrelated_change() {
        static HISTORY: Changes = Changes::new();
        let mark = |id| if id >= 900 { 9 } else { 7 };
        let pick = |c, id| {
            let (packed, other) = rank(c, 0, id, 7, mark).unwrap();
            (0, packed, other)
        };
        let [first, next] = at_yard(&[901, 101, 102], &[103], |c| [pick(c, 101), pick(c, 102)]);
        assert_eq!(next, (0, 0x20001, 1));
        let replay = |c, row| HISTORY.ranked(91, c, 80, row, 7, mark);
        at_yard(&[301, 302], &[303, 902], |c| {
            assert_eq!(replay(c, first), 301);
            HISTORY.cancelled(HISTORY.before(91, c, 82, 0, mark), 91, 301);
            assert_eq!(replay(c, first), 0);
        });
        at_yard(&[304], &[302], |c| {
            assert_eq!(replay(c, first), 0);
            assert_eq!(replay(c, next), 0);
        });
        at_yard(&[302, 304], &[], |c| {
            assert_eq!(replay(c, next), 302);
            HISTORY.cancelled(None, 91, 302);
            assert_eq!(replay(c, next), 0);
            assert_eq!(HISTORY.ranked(91, c, 82, pick(c, 304), 7, mark), 304);
        });
    }

    /// A purchase and an active order of the same model can be cancelled independently.
    #[test]
    fn shared_ranked_independent_lists() {
        static H: Changes = Changes::new();
        let same = |_| 7;
        let rows = at_yard(&[101, 102], &[103], |c| {
            [(1, 103), (0, 101)].map(|(list, id)| {
                let (rank, other) = rank(c, list, id, 7, same).unwrap();
                (list, rank, other)
            })
        });
        let replay = |c, i: usize| H.ranked(91, c, 90, rows[i], 7, same);
        at_yard(&[301, 302], &[303], |c| {
            assert_eq!(replay(c, 0), 303);
            H.cancelled(H.before(91, c, 92, 1, same), 91, 303);
            assert_eq!(replay(c, 0), 0);
        });
        at_yard(&[302], &[301], |c| assert_eq!(replay(c, 1), 0));
        at_yard(&[301, 302], &[], |c| {
            assert_eq!(replay(c, 1), 301);
            H.cancelled(H.before(91, c, 93, 0, same), 91, 301);
            assert_eq!(replay(c, 1), 0);
        });
    }

    /// Three pilots chose the first of two identical ships. The second and third approvals must
    /// not follow its row into the next order, even after a replacement was ordered.
    #[test]
    fn shared_cancel_binds_the_original_order() {
        static HISTORY: Changes = Changes::new();
        let history = &HISTORY;
        let same = |_| 7;
        let first = at_yard(&[101, 102], &[], |c| find(c, 101).unwrap());
        let next = at_yard(&[101, 102], &[], |c| find(c, 102).unwrap());
        // The other PC has different local task numbers. A rejected call publishes nothing.
        at_yard(&[301, 302], &[], |c| {
            assert_eq!(history.resolve(91, c, 80, first, 7, same), 301);
            let _refused = history.before(91, c, 81, 0, same).unwrap();
            assert!(history.first(91, 0, 80).is_none());
            history.cancelled(history.before(91, c, 82, 0, same), 91, 301);
            assert_eq!(history.resolve(91, c, 80, first, 7, same), 0);
        });
        at_yard(&[302], &[], |c| {
            assert_eq!(history.resolve(91, c, 80, first, 7, same), 0);
            // The other selected ship, including the second record in "Cancel all", is independent.
            assert_eq!(history.resolve(91, c, 80, next, 7, same), 302);
            assert_eq!(history.resolve(91, c, 82, first, 7, same), 302);
            assert_eq!(history.resolve(92, c, 80, first, 7, same), 302);
            assert!(history.before(91, c, 82, 0, same).is_none());
        });
        at_yard(&[303], &[302], |c| {
            assert_eq!(history.resolve(91, c, 81, first, 7, same), 0);
            assert_eq!(history.resolve(91, c, 81, next, 7, same), 302);
            assert_eq!(history.resolve(91, c, 81, next, 7, |_| 8), 0);
            assert_eq!(history.resolve(91, c, 83, first, 7, same), 303);
            history.cancelled(history.before(91, c, 84, 0, same), 91, 303);
        });
        at_yard(&[304], &[], |c| {
            assert_eq!(history.resolve(91, c, 81, first, 7, same), 0);
            assert_eq!(history.resolve(91, c, 83, first, 7, same), 0);
            assert_eq!(history.resolve(91, c, 84, first, 7, same), 304);
        });
    }

    /// "Cancel all" has several records at one step. Neither a cached row nor a freshly
    /// inserted order may be used for a second approval of any one of them.
    #[test]
    fn shared_cancel_all_then_reorder() {
        static HISTORY: Changes = Changes::new();
        let history = &HISTORY;
        let same = |_| 7;
        at_yard(&[11, 12], &[], |c| {
            history.cancelled(history.before(87, c, 65536, 0, same), 87, 11);
            assert_eq!(history.resolve(87, c, 65534, (0, 1), 7, same), 12);
            history.cancelled(history.before(87, c, 65536, 0, same), 87, 12);
            for row in [0, 1] {
                assert_eq!(history.resolve(87, c, 65534, (0, row), 7, same), 0);
            }
        });
        at_yard(&[13], &[], |c| {
            assert_eq!(history.resolve(87, c, 65535, (0, 0), 7, same), 0);
            assert_eq!(history.resolve(87, c, 65536, (0, 0), 7, same), 13);
            history.clear();
            assert_eq!(history.resolve(87, c, 1, (0, 0), 7, same), 13);
        });
    }
}
