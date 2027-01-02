/* CancelConstruction names a task by its place in the container, across clients with different IDs. */
#define UIBUILD_TASKS 0xa68u
#define UIBUILD_TASK_LISTS 2u
#define UIBUILD_TASK_MAX 4096u
#define UIBUILD_TASK_STRIDE 0x18u
/* The list byte of a record that carries the task's mark (old records: the place alone). */
#define UIBUILD_TASK_MARKED 0x80u

/* A task's ID is this PC's own (a joiner's X4 numbered the queue at its load, the host's long before), so
 * a record also carries the task's MARK: its ship macro and its ordering faction, equal on every PC of a
 * game in sync. X4's GetBuildTaskInfo answers them (its FFI result, 0x40 bytes). */
typedef struct {
    uint64_t id, container, component;
    const char *macro, *faction;
    uint64_t builder;
    int64_t price;
    unsigned char missing;
    uint32_t position;
} uibuild_task_info_t;
typedef uibuild_task_info_t (*uibuild_task_info_fn)(uint64_t id);
static uibuild_task_info_fn uibuild_task_info; /* the tests' own; else X4's export */

static void uibuild_task_hash(uint32_t *h, const char *s) {
    for (unsigned n = 0; s && n < 256 && s[n]; n++) {
        *h = (*h ^ (unsigned char)s[n]) * 16777619u;
    }
    *h = (*h ^ 0xffu) * 16777619u;
}

/* The company a menu names, by the ID the step reads. In the menus of a factions slot 2+ (own: its faction's ID) two
 * companies have changed names: its own is "player", and player 1's bears the ID of its own. */
static const char *uibuild_task_company(const char *shown, const char *own) {
    if (!shown || !own) {
        return shown;
    }
    return !strcmp(shown, "player") ? own : !strcmp(shown, own) ? "player" : shown;
}

/* 0: no mark (no such task here, or no GetBuildTaskInfo). player_as: at the capture of a factions slot 2+ its own
 * faction's ID, else NULL (the step reads the names as they are). */
static uint32_t uibuild_task_key(uint64_t id, const char *player_as, int shared) {
    static uibuild_task_info_fn x4;
    uibuild_task_info_fn f = uibuild_task_info;
    if (!f) {
        if (!x4) {
            x4 = (uibuild_task_info_fn)(void *)GetProcAddress(GetModuleHandleW(NULL), "GetBuildTaskInfo");
        }
        f = x4;
    }
    if (!f || !id) {
        return 0;
    }
    const uibuild_task_info_t t = f(id);
    if (t.id != id) {
        return 0;
    }
    uint32_t h = 2166136261u;
    const char *model = t.macro;
    char name[257];
    if (shared) {
        if (!t.faction || !t.faction[0]) {
            return 0;
        }
        /* An upgrade can name an existing ship instead of a new hull (the dock's abort
         * prompt). Use the replay layer's portable identity, never this PC's task ID. */
        if (!model || !model[0]) {
            const uint32_t ship = t.component ? uirep_check_of(t.component) : 0;
            if (!ship || !uirep_macro_name(uirep_component(t.component), name, sizeof(name))) {
                return 0;
            }
            model = name;
            uibuild_task_hash(&h, "component");
            h = (h ^ ship) * 16777619u;
        }
    }
    uibuild_task_hash(&h, model);
    uibuild_task_hash(&h, uibuild_task_company(t.faction, player_as));
    return h ? h : 1u;
}

static uint32_t uibuild_task_mark(uint64_t id, const char *player_as) {
    return uibuild_task_key(id, player_as, 0);
}

static uint32_t uibuild_task_shared_mark(uint64_t id) {
    return uibuild_task_key(id, NULL, 1);
}

#ifndef X4MP_RUST_UI_BUILD
static int uibuild_task_list(unsigned char *container, unsigned list, uintptr_t *begin, uint32_t *count) {
    unsigned char *tasks = NULL;
    uintptr_t range[2];
    *begin = 0;
    *count = 0;
    if (!container || list >= UIBUILD_TASK_LISTS || !read_local(container + UIBUILD_TASKS, &tasks, 8)) {
        return 0;
    }
    if (!tasks) {
        return 1;
    }
    if (!read_local(tasks + list * UIBUILD_TASK_STRIDE, range, sizeof(range)) || range[1] < range[0] ||
        (range[1] - range[0]) % 8 || (range[1] - range[0]) / 8 > UIBUILD_TASK_MAX) {
        return 0;
    }
    *begin = range[0];
    *count = (uint32_t)((range[1] - range[0]) / 8);
    return 1;
}

static int uibuild_task_find(unsigned char *container, uint64_t id, unsigned *list, uint32_t *index) {
    for (unsigned l = 0; id && l < UIBUILD_TASK_LISTS; l++) {
        uintptr_t begin;
        uint32_t count;
        if (!uibuild_task_list(container, l, &begin, &count)) {
            return 0;
        }
        for (uint32_t i = 0; i < count; i++) {
            uint64_t value;
            if (read_local((const void *)(begin + 8u * i), &value, 8) && value == id) {
                *list = l;
                *index = i;
                return 1;
            }
        }
    }
    return 0;
}

static uint64_t uibuild_task_at(unsigned char *container, unsigned list, uint32_t index) {
    uintptr_t begin;
    uint32_t count;
    uint64_t value;
    return uibuild_task_list(container, list, &begin, &count) && index < count &&
                           read_local((const void *)(begin + 8u * index), &value, 8)
                   ? value
                   : 0;
}

/* The task a marked record names, from what every PC in sync has alike: the one at its place if it bears
 * the mark, else the nearest one with the mark in the same list (the lower place on a tie); a queued task
 * may have started: then the running list's first with the mark. 0: gone (never a task with another mark:
 * another company's order). */
static uint64_t uibuild_task_pick(unsigned char *container, unsigned list, uint32_t index, uint32_t mark) {
    for (unsigned l = list; mark && l < UIBUILD_TASK_LISTS; l++) {
        uintptr_t begin;
        uint32_t count;
        if (!uibuild_task_list(container, l, &begin, &count)) {
            return 0;
        }
        uint64_t best = 0;
        uint32_t best_d = UINT32_MAX;
        for (uint32_t i = 0; i < count; i++) {
            uint64_t value;
            const uint32_t d = l != list ? i : i > index ? i - index : index - i;
            if (d < best_d && read_local((const void *)(begin + 8u * i), &value, 8) && value &&
                uibuild_task_mark(value, NULL) == mark) {
                best = value;
                best_d = d;
            }
        }
        if (best) {
            return best;
        }
    }
    return 0;
}

/* A confirmed shared cancellation can move an identical order into the selected row. Save the list
 * before the first success of each step. Each PC binds pending clicks to its OWN original task IDs.
 * No per-frame polling. The probe's UI thread owns both capture and apply. */
#define UIBUILD_TASK_OBSERVED 0x40u
#define UIBUILD_TASK_RANKED 0x20u
#define UIBUILD_TASK_HISTORY 64u
typedef struct {
    uint32_t count;
    uint64_t ids[UIBUILD_TASK_MAX];
    uint32_t marks[UIBUILD_TASK_MAX];
    unsigned char gone[UIBUILD_TASK_MAX];
} uibuild_task_orders;
typedef struct {
    uint64_t station, tick;
    unsigned list;
    uibuild_task_orders orders[UIBUILD_TASK_LISTS];
} uibuild_task_before;
static struct {
    uint64_t retired;
    unsigned first, count;
    uibuild_task_before rows[UIBUILD_TASK_HISTORY];
} uibuild_task_changes;

/* A shared purchase can fill a row vacated by an automatic start, restoring the same count.
 * The task number returned by AddBuildTask6 is local. Never send or compare it across PCs. */
typedef struct {
    uint64_t station, tick, id;
} uibuild_task_addition;
static struct {
    uint64_t retired;
    unsigned next, count;
    uibuild_task_addition rows[UIBUILD_TASK_HISTORY];
} uibuild_task_additions;

static void uibuild_task_added(uint64_t station, uint64_t tick, uint64_t id) {
    uibuild_task_addition *entry = &uibuild_task_additions.rows[uibuild_task_additions.next];
    if (uibuild_task_additions.count == UIBUILD_TASK_HISTORY) {
        uibuild_task_additions.retired = entry->tick;
    } else {
        ++uibuild_task_additions.count;
    }
    *entry = (uibuild_task_addition){station, tick, id};
    uibuild_task_additions.next = (uibuild_task_additions.next + 1) % UIBUILD_TASK_HISTORY;
}

static int uibuild_task_newer(uint64_t station, uint64_t id, uint64_t source) {
    unsigned at = uibuild_task_additions.next;
    for (unsigned i = 0; i < uibuild_task_additions.count; ++i) {
        at = (at + UIBUILD_TASK_HISTORY - 1) % UIBUILD_TASK_HISTORY;
        const uibuild_task_addition *entry = &uibuild_task_additions.rows[at];
        if (entry->tick <= source) {
            break;
        }
        if (entry->station == station && entry->id == id) {
            return 1;
        }
    }
    return 0;
}

/* Ranked K: flags/list, u16 rank, u16 matching orders here, u32 mark, u64 step, u16 matching
 * orders on the other list. Keep the two adjacent u16s in the old position word, little endian. */
static int uibuild_task_rank_valid(uint32_t packed) {
    const uint32_t count = packed >> 16;
    return count <= UIBUILD_TASK_MAX && (packed & 0xffffu) < count;
}

static int uibuild_task_rank(unsigned char *object, unsigned list, uint64_t id, uint32_t mark,
                             uint32_t *packed, unsigned *other) {
    uint32_t rank = UIBUILD_TASK_MAX, population[UIBUILD_TASK_LISTS] = {0};
    for (unsigned side = 0; side < UIBUILD_TASK_LISTS; ++side) {
        uintptr_t begin;
        uint32_t count;
        if (!uibuild_task_list(object, list ^ side, &begin, &count)) {
            return 0;
        }
        for (uint32_t i = 0; i < count; ++i) {
            uint64_t value;
            uint32_t key;
            if (!read_local((const void *)(begin + 8u * i), &value, 8) ||
                !(key = uibuild_task_shared_mark(value))) {
                return 0;
            }
            if (key == mark) {
                if (value == id) {
                    if (side || rank != UIBUILD_TASK_MAX) {
                        return 0;
                    }
                    rank = population[side];
                }
                ++population[side];
            }
        }
    }
    if (rank == UIBUILD_TASK_MAX) {
        return 0;
    }
    *packed = (population[0] << 16) | rank;
    *other = population[1];
    return 1;
}

/* Legacy clicks use the first change in the selected list. Ranked clicks use the first change
 * at the wharf (UIBUILD_TASK_LISTS), before a change to either population. */
static uibuild_task_before *uibuild_task_prior(uint64_t station, unsigned list, uint64_t source) {
    for (unsigned i = 0; i < uibuild_task_changes.count; ++i) {
        const unsigned at = (uibuild_task_changes.first + i) % UIBUILD_TASK_HISTORY;
        uibuild_task_before *row = &uibuild_task_changes.rows[at];
        if (row->tick > source && row->station == station &&
            (list == UIBUILD_TASK_LISTS || row->list == list)) {
            return row;
        }
    }
    return NULL;
}

static int uibuild_task_snapshot(uibuild_task_before *before, uint64_t station, unsigned char *object,
                                 unsigned list, uint64_t tick) {
    if (tick && uibuild_task_prior(station, list, tick - 1)) {
        return 0;
    }
    before->station = station;
    before->tick = tick;
    before->list = list;
    for (unsigned side = 0; side < UIBUILD_TASK_LISTS; ++side) {
        uibuild_task_orders *orders = &before->orders[side];
        orders->count = UIBUILD_TASK_MAX + 1;
        uintptr_t begin;
        uint32_t count;
        if (uibuild_task_list(object, side, &begin, &count) &&
            (!count || read_local((const void *)begin, orders->ids, count * sizeof(orders->ids[0])))) {
            orders->count = count;
            for (unsigned i = 0; i < count; ++i) {
                orders->marks[i] = uibuild_task_shared_mark(orders->ids[i]);
            }
        }
    }
    return 1;
}

static void uibuild_task_cancelled(const uibuild_task_before *before, uint64_t station, uint64_t id) {
    if (before) {
        if (uibuild_task_changes.count == UIBUILD_TASK_HISTORY) {
            uibuild_task_changes.retired = uibuild_task_changes.rows[uibuild_task_changes.first].tick;
            uibuild_task_changes.first = (uibuild_task_changes.first + 1) % UIBUILD_TASK_HISTORY;
            --uibuild_task_changes.count;
        }
        const unsigned at =
                (uibuild_task_changes.first + uibuild_task_changes.count++) % UIBUILD_TASK_HISTORY;
        /* Only touch the rows that actually exist, not the maximum supported queue. */
        uibuild_task_before *saved = &uibuild_task_changes.rows[at];
        saved->station = before->station;
        saved->tick = before->tick;
        saved->list = before->list;
        for (unsigned side = 0; side < UIBUILD_TASK_LISTS; ++side) {
            uibuild_task_orders *dest = &saved->orders[side];
            const uibuild_task_orders *src = &before->orders[side];
            dest->count = src->count;
            if (src->count <= UIBUILD_TASK_MAX) {
                memcpy(dest->ids, src->ids, src->count * sizeof(src->ids[0]));
                memcpy(dest->marks, src->marks, src->count * sizeof(src->marks[0]));
                memset(dest->gone, 0, src->count);
            }
        }
    }
    /* The successful call also wins if the queue still shows the cancelled task. */
    for (unsigned i = 0; i < uibuild_task_changes.count; ++i) {
        uibuild_task_before *row = &uibuild_task_changes.rows[i];
        if (row->station != station) {
            continue;
        }
        for (unsigned side = 0; side < UIBUILD_TASK_LISTS; ++side) {
            uibuild_task_orders *orders = &row->orders[side];
            if (orders->count > UIBUILD_TASK_MAX) {
                continue;
            }
            for (unsigned j = 0; j < orders->count; ++j) {
                if (orders->ids[j] == id) {
                    orders->gone[j] = 1;
                    break;
                }
            }
        }
    }
}

/* If the original row cannot be proved, skip the stale click. No fallback to a similar order. */
static uint64_t uibuild_task_observed(unsigned char *object, uint64_t station, unsigned list, uint32_t index,
                                      uint32_t mark, uint64_t source) {
    if (source < uibuild_task_changes.retired) {
        return 0;
    }
    const uibuild_task_before *row = uibuild_task_prior(station, list, source);
    if (!row) {
        return uibuild_task_pick(object, list, index, mark);
    }
    const uibuild_task_orders *orders = &row->orders[list];
    const uint64_t id = orders->count <= UIBUILD_TASK_MAX && index < orders->count && !orders->gone[index]
                                ? orders->ids[index]
                                : 0;
    return id && uibuild_task_find(object, id, &list, &index) && uibuild_task_mark(id, NULL) == mark ? id : 0;
}

/* No earlier confirmed edit: never chase a promoted order into the running list by model.
 * With an edit: count even its tombstones, then check the selected local ID and list. */
static uint64_t uibuild_task_ranked(unsigned char *object, uint64_t station, unsigned list, uint32_t packed,
                                    uint32_t mark, uint64_t source, unsigned other) {
    if (source < uibuild_task_changes.retired || source < uibuild_task_additions.retired) {
        return 0;
    }
    const uibuild_task_before *row = uibuild_task_prior(station, UIBUILD_TASK_LISTS, source);
    uint64_t selected = 0;
    for (unsigned side = 0; side < UIBUILD_TASK_LISTS; ++side) {
        const unsigned which = list ^ side;
        const uibuild_task_orders *orders = row ? &row->orders[which] : NULL;
        uintptr_t begin = 0;
        uint32_t count = 0, matches = 0;
        if (orders) {
            count = orders->count;
            if (count > UIBUILD_TASK_MAX) {
                return 0;
            }
        } else if (!uibuild_task_list(object, which, &begin, &count)) {
            return 0;
        }
        for (uint32_t i = 0; i < count; ++i) {
            uint64_t value;
            if (orders) {
                value = orders->ids[i];
            } else if (!read_local((const void *)(begin + 8u * i), &value, 8)) {
                return 0;
            }
            if (uibuild_task_newer(station, value, source)) {
                continue;
            }
            const uint32_t key = orders ? orders->marks[i] : uibuild_task_shared_mark(value);
            if (!key) {
                return 0;
            }
            if (key == mark) {
                if (!side && matches == (packed & 0xffffu) && (!orders || !orders->gone[i])) {
                    selected = value;
                }
                ++matches;
            }
        }
        if (matches != (side ? other : packed >> 16)) {
            return 0;
        }
    }
    /* A task promoted since the earlier edit now requires a fresh menu decision. */
    unsigned current;
    uint32_t index;
    if (row && (!selected || !uibuild_task_find(object, selected, &current, &index) || current != list ||
                uibuild_task_shared_mark(selected) != mark)) {
        return 0;
    }
    return selected;
}
#endif
