/* UI build, part: where a claimed function is, a record's
 * answer into the batch's hash, a batch through, the next record run or skipped. */

/* Where a claimed function is in X4. */
static void *uibuild_entry_of(unsigned claim) {
    if (uibuild_fn.entry) {
        return uibuild_fn.entry(claim);
    }
    return X4B(pnat_base, uiguard_tab[uibuild_guard_of[claim]].rva);
}
/* A record's answer into the batch's hash. */
static void uibuild_fold(uibuild_rx *x, uint64_t result, unsigned ran) {
    unsigned char b[9];
    for (unsigned i = 0; i < 8; i++) {
        b[i] = (unsigned char)(result >> (8 * i));
    }
    b[8] = (unsigned char)ran;
    x->hash = pstk_fnv(b, 9, x->hash);
}
/* The map pays once, then calls SellPlayerShip for each selected hull. Check the
 * actual native records before returning the payment to Lua. Never identify a
 * sale by price: two identical ships at the same wharf may both be sold. */
typedef struct {
    uint64_t tick;
    unsigned count, end[PILOT_SLOTS];
    uint64_t ships[PILOT_SLOTS * UIBUILD_RECORDS_CAP];
} uibuild_sale_set;
static uibuild_sale_set *uibuild_sales(void) {
    static uibuild_sale_set frame;
    return &frame;
}

/* A docked mixed order has a repair signal between its debit and AddBuildTask6.
 * The following payment annotation identifies the one paid task. A separate
 * free task can be next in the very same batch, without such an annotation. */
static unsigned uibuild_repair_task[PILOT_SLOTS];
/* The first row binds exactly one chassis order. Its local IDs and byte
 * views are used by Lua immediately, never serialized into the batch. */
static uibuild_workbench uibuild_workbenches[PILOT_SLOTS];
static const unsigned char *uibuild_task_payment(const unsigned char *h, unsigned record) {
    const unsigned head = uibuild_record_head();
    if (h[0] == 'N' && !strcmp(uibuild_claims[h[1]].name, "SetBuildTaskTransferredMoney") &&
        h[head] == UIBUILD_REF_RESULT && h[head + 1] == record) {
        return h + head + 2;
    }
    return NULL;
}
static int uibuild_unpaid_repair(uibuild_rx *x, unsigned slot, unsigned record) {
    if (record < 2 || uibuild_repair_task[slot - 1] != record || record + 1 >= x->records ||
        (x->ran[record - 2] == 1 && x->ran[record - 1] == 1)) {
        return 0;
    }
    return uibuild_task_payment(x->buf + x->at, record) != NULL;
}
/* The already checked record after the repair signal. Resolve only the yard
 * and hull, and read the amount bound to this task. Leave the cursor and the
 * loadout's strings alone. Zero IDs cannot authorize a mixed payment. */
static int uibuild_repair_quote(uibuild_rx *x, const unsigned char *h, uint64_t quote[3], const char **why) {
    const unsigned task = x->record + 2;
    if (task + 1 >= x->records || h[0] != 'N' || strcmp(uibuild_claims[h[1]].name, "AddBuildTask6")) {
        return 0;
    }
    const unsigned head = uibuild_record_head();
    unsigned n = 0;
    for (unsigned i = 0; i + 3 < head; ++i) {
        n |= (unsigned)h[3 + i] << (8 * i);
    }
    const unsigned char *amount = uibuild_task_payment(h + head + n, task);
    if (!amount) {
        return 0;
    }
    uibuild_reader r = {h + head, n, 0, NULL, x, 1};
    int gone = 0;
    if (uibuild_gcomponent(&r, task, &quote[0], &gone) < 0 ||
        uibuild_gcomponent(&r, task, &quote[1], &gone) < 0 || r.why) {
        *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
        return -1;
    }
    if (gone) {
        quote[0] = quote[1] = 0;
    }
    memcpy(&quote[2], amount, 8);
    return 1;
}

/* An owned wharf, a no-cost upgrade and an Equip following a repair signal
 * need not carry an adjacent debit. Check the existing hull at the call too.
 * The sale list contains only calls actually issued on this tick. */
static const char *uibuild_refit_refusal(uint64_t tick, uint64_t ship) {
    if (uibuild_sales()->tick == tick) {
        for (unsigned i = 0; i < uibuild_sales()->count; ++i) {
            if (uibuild_sales()->ships[i] == ship) {
                return "already_sold";
            }
        }
    }
    void *object = uirep_component(ship), *own = *uitrade_player_faction();
    return object && own && uitrade_owner(object) == own ? NULL : "owner";
}

/* Append to the scratch part of the list. Only a paid selection may advance the committed count. */
static const char *uibuild_sale_ship(unsigned slot, const uibuild_claim *c, uint64_t *args, int gone,
                                     unsigned *count) {
    uibuild_sale_set *sales = uibuild_sales();
    for (unsigned i = 0; i < *count; ++i) {
        if (sales->ships[i] == args[0]) {
            return "already_sold";
        }
    }
    if (*count >= PILOT_SLOTS * UIBUILD_RECORDS_CAP) {
        return "sale_limit";
    }
    unsigned char *object = !gone && args[0] ? uirep_component(args[0]) : NULL;
    if (!object || !args[1] || !uirep_component(args[1])) {
        return "gone";
    }
    const int scoped = uibuild_factions && slot >= 2;
    if (scoped && !uitrade_wanted()) {
        return "needs_trade";
    }
    if (uibuild_other_ship(c, args, slot)) {
        return "other_slot_ship";
    }
    unsigned char *own = scoped ? uitrade_slot_faction(slot) : *uitrade_player_faction();
    if (!own || uitrade_owner(object) != own) {
        return "owner";
    }
    sales->ships[(*count)++] = args[0];
    return NULL;
}

/* The whole batch has already passed the batch check. Only the two component arguments of
 * a contiguous sale are read here. No other claim is decoded ahead of time. Leave the status row to
 * uibuild_step_reviewed: the standalone status dump has no selection or slot. */
static int uibuild_sale_check(uibuild_rx *x, unsigned slot, uint64_t tick, const char **declined,
                              const char **why) {
    const unsigned head = uibuild_record_head();
    unsigned at = x->at, next = x->record + 1;
    const char *reason = NULL;
    uibuild_sale_set *sales = uibuild_sales();
    if (sales->tick != tick) {
        sales->tick = tick;
        sales->count = 0;
    }
    unsigned count = sales->count;
    while (next < x->records && x->buf[at] == 'N') {
        const unsigned char *h = x->buf + at;
        const uibuild_claim *c = &uibuild_claims[h[1]];
        if (strcmp(c->name, "SellPlayerShip")) {
            break;
        }
        unsigned n = 0;
        for (unsigned i = 0; i + 3 < head; i++) {
            n |= (unsigned)h[3 + i] << (8 * i);
        }
        uibuild_reader r = {h + head, n, 0, NULL, x, 1};
        uint64_t args[UIBUILD_ARGS] = {0};
        uint32_t bits = 0;
        int gone = 0;
        if (uibuild_decode(c, &r, next, args, &bits, &gone, NULL) < 0) {
            x->state = UIBUILD_RX_IDLE;
            *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
            return -1;
        }
        const char *rejected = uibuild_sale_ship(slot, c, args, gone, &count);
        if (rejected) {
            reason = rejected;
        }
        at += head + n;
        ++next;
    }
    if (next == x->record + 1) {
        return 0;
    }
    if (!reason) {
        sales->end[slot - 1] = next;
        return 0;
    }
    /* Reject the price AND every ship in this selection. Preserve the next
     * unrelated record and all receipt positions in the batch. */
    x->at = at;
    while (x->record < next) {
        x->ran[x->record] = 2;
        x->results[x->record++] = 0;
        uibuild_fold(x, 0, 2);
        InterlockedIncrement64(&uibuild_records_skipped);
    }
    *declined = reason;
    return 1;
}

static int uibuild_sale_targets(const uibuild_rx *x, unsigned slot, uint64_t *ships, unsigned *count) {
    const unsigned end = uibuild_sales()->end[slot - 1];
    if (end <= x->record + 1 || end > x->records) {
        return 0;
    }
    const unsigned n = end - x->record - 1;
    if (n > UIBUILD_RECORDS_CAP || uibuild_sales()->count > PILOT_SLOTS * UIBUILD_RECORDS_CAP - n) {
        return 0;
    }
    memcpy(ships, uibuild_sales()->ships + uibuild_sales()->count, n * sizeof(*ships));
    *count = n;
    return 1;
}

/* The validated records immediately after a wharf payment. Read only the
 * station and optional existing ship, without consuming any records, strings
 * or loadout arrays. A null ship is a new hull. A lost target must never be
 * mistaken for a new hull and charged, so report it as an invalid ID (0). */
static int uibuild_refit_targets(uibuild_rx *x, uint64_t *ships, unsigned *count, const char **why) {
    const unsigned head = uibuild_record_head();
    unsigned at = x->at;
    *count = 0;
    for (unsigned next = x->record + 1; next < x->records; ++next) {
        const unsigned char *h = x->buf + at;
        if (h[0] != 'N') {
            break;
        }
        const char *name = uibuild_claims[h[1]].name;
        unsigned n = 0;
        for (unsigned i = 0; i + 3 < head; ++i) {
            n |= (unsigned)h[3 + i] << (8 * i);
        }
        if (!strcmp(name, "AddBuildTask6")) {
            uibuild_reader r = {h + head, n, 0, NULL, x, 1};
            uint64_t station = 0, ship = 0;
            int gone = 0;
            if (uibuild_gcomponent(&r, next, &station, &gone) < 0 ||
                uibuild_gcomponent(&r, next, &ship, &gone) < 0 || r.why) {
                *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
                return 0;
            }
            if (gone || !station || ship) {
                ships[(*count)++] = gone || !station ? 0 : ship;
            }
        } else if (strcmp(name, "SetBuildTaskTransferredMoney")) {
            break;
        }
        at += head + n;
    }
    return 1;
}

/* A plot purchase is TransferPlayerMoneyTo followed immediately by the BCC
 * PayBuildPlotSize. Resolve the local station before spending any money.
 * The six floats travel inside this client only, in size and offset order. */
static int uibuild_licence_target(uibuild_rx *x, unsigned char target[32], const char **why) {
    const unsigned char *h = x->buf + x->at;
    const unsigned head = uibuild_record_head();
    unsigned n = 0;
    for (unsigned i = 0; i + 3 < head; ++i) {
        n |= (unsigned)h[3 + i] << (8 * i);
    }
    uibuild_reader r = {h + head, n, 0, NULL, x, 1};
    uint64_t station = 0;
    int gone = 0;
    if (uibuild_gcomponent(&r, x->record + 1, &station, &gone) < 0 || r.why) {
        *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
        return 0;
    }
    if (gone) {
        station = 0;
    }
    memcpy(target, &station, 8);
    uibuild_gbytes(&r, target + 8, 24);
    if (r.why || r.at != n) {
        *why = "ui_build_record";
        return 0;
    }
    return 1;
}

/* A batch through: its hash into the frame's receipt. */
static void uibuild_done(uint64_t tick, uibuild_rx *x) {
    if (uibuild_frame_tick != tick) {
        uibuild_frame_tick = tick;
        uibuild_frame_batches = 0;
        uibuild_frame_hash = 0;
    }
    ++uibuild_frame_batches;
    uibuild_frame_hash =
            pstk_fnv((const unsigned char *)&x->hash, 8, uibuild_frame_hash ^ 0x5549425549444231ULL);
    x->state = UIBUILD_RX_IDLE;
}
/* The next record of slot `slot`'s ready batch. 1: a claimed call ran or was skipped (what). 2: a Lua record
 * for the Lua core (*lua, *payload, *length, *scope: run it in the slot's faction scope, then
 * uibuild_lua_done). 0: the batch is done. -1: stop (why). */
static void mpp_cmd_note(unsigned slot, uint64_t runtime);
static int uibuild_step_reviewed(unsigned slot, uint64_t tick, char *what, size_t capacity, unsigned *lua,
                                 const unsigned char **payload, unsigned *length, const char **why,
                                 int *scope, int review, uint64_t *crew) {
    uibuild_rx *x = slot >= 1 && slot <= PILOT_SLOTS ? &uibuild_rx_slot[slot - 1] : NULL;
    if (scope) {
        *scope = 0;
    }
    if (!x || x->state != UIBUILD_RX_READY) {
        *why = "ui_build_step";
        return -1;
    }
    if (x->record >= x->records) {
        status_row row = status_begin(what, capacity);
        status_word(&row, "batch");
        status_uint(&row, "seq", x->seq);
        status_uint(&row, "records", x->records);
        uibuild_done(tick, x);
        return 0;
    }
    unsigned char *h = x->buf + x->at;
    const unsigned head = uibuild_record_head();
    unsigned kind = h[0], id = h[1], flags = h[2], n = uibuild_record_length(h), record = x->record;
    const unsigned char *data = h + head;
    x->at += head + n;
    /* Build storage takes an accepted task on its next simulation turn. Until then two
     * confirmations of the same station can both match the old planned sequence.
     * The frame thread finishes each batch before opening the next one. */
    static uint64_t accepted_plans[PILOT_SLOTS * UIBUILD_RECORDS_CAP];
    static unsigned accepted_count;
    if (!record && uibuild_frame_tick != tick) {
        accepted_count = 0;
    }
    if (!record || kind == 'L') {
        uibuild_sales()->end[slot - 1] = 0;
    }
    /* A wharf debits one shopping-list entry before its AddBuildTask6 calls.
     * Several hulls may share the debit. An owned wharf can build without it.
     * Keep the link only for contiguous tasks and their payment annotations. */
    uibuild_workbench *order = &uibuild_workbenches[slot - 1];
    if (!record) {
        uibuild_repair_task[slot - 1] = 0;
        order->last = 0;
    }
    const int blocked = record && record <= order->last && x->ran[record - 1] != 1;
    /* A licence link ends at the plot call, even if its station is gone.
     * Do not carry its declined debit into an independent ship order. */
    const int unpaid_plot = !uibuild_factions && record && x->purchase == record && kind == 'N' &&
                            !strcmp(uibuild_claims[id].name, "PayBuildPlotSize") && x->ran[record - 1] != 1;
    if (!record || kind != 'N' ||
        (strcmp(uibuild_claims[id].name, "AddBuildTask6") &&
         strcmp(uibuild_claims[id].name, "SetBuildTaskTransferredMoney"))) {
        x->purchase = 0;
    }
    if (kind == 'L') {
        if (id == 5) {
            if (!uibuild_workbench_order(h, x->records, order)) {
                x->state = UIBUILD_RX_IDLE;
                *why = "ui_build_record";
                return -1;
            }
            uibuild_reader r = {x->buf + x->at + head, 1 + UIREP_REF, 0, NULL, x, 1};
            int gone = 0;
            if (uibuild_gcomponent(&r, 1, &order->component, &gone) < 0 || r.why) {
                x->state = UIBUILD_RX_IDLE;
                *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
                return -1;
            }
        }
        if (blocked) {
            x->ran[x->record++] = 2;
            uibuild_fold(x, 0, 2);
            InterlockedIncrement64(&uibuild_records_skipped);
            status_row row = status_begin(what, capacity);
            status_word(&row, "TransferPlayerMoneyTo");
            status_text(&row, "skipped", "depends");
            return 1;
        }
        if (id == 1 && record + 3 < x->records && x->buf[x->at] == 'L' && x->buf[x->at + 1] == 4) {
            uibuild_repair_task[slot - 1] = record + 2;
        }
        if (id == 1 && record + 1 < x->records && x->buf[x->at] == 'N') {
            const char *next = uibuild_claims[x->buf[x->at + 1]].name;
            const int licence = !uibuild_factions && !strcmp(next, "PayBuildPlotSize");
            if (licence || !strcmp(next, "AddBuildTask6")) {
                x->purchase = record + 1;
                status_row row = status_begin(what, capacity);
                status_word(&row, licence ? "licence" : "purchase");
            }
        }
        if (id == 2) { /* TransferMoneyToPlayer */
            const char *declined = NULL;
            int sale = uibuild_sale_check(x, slot, tick, &declined, why);
            if (sale > 0) {
                status_row row = status_begin(what, capacity);
                status_word(&row, "SellPlayerShip");
                status_text(&row, "skipped", declined);
            }
            if (sale) {
                return sale;
            }
            if (uibuild_sales()->end[slot - 1]) {
                status_row row = status_begin(what, capacity);
                status_word(&row, "sale");
            }
        }
        *lua = id;
        *payload = data;
        *length = n;
        x->state = UIBUILD_RX_LUA;
        if (uibuild_factions && slot >= 2) {
            if (id == 3) {
                return 2;
            } /* SetComponentName enforces ownership via K.other_ship and needs no faction swap */
            if ((flags & UIBUILD_FLAG_SCOPED) && (id <= 2 || id == 4) && uitrade_wanted()) {
                if (scope) {
                    *scope = 1;
                }
                return 2;
            } /* the slot's faction pays, or signals shipyard hull repairs in its faction scope */
            /* refused at capture; a client that sent one anyway: skipped everywhere */
            x->state = UIBUILD_RX_READY;
            x->ran[record] = 2;
            uibuild_fold(x, 0, 2);
            ++x->record;
            InterlockedIncrement64(&uibuild_records_skipped);
            status_row row = status_begin(what, capacity);
            status_separate(&row);
            status_append_text(&row, "lua");
            status_append_uint(&row, id);
            status_text(&row, "skipped", "factions");
            return 1;
        }
        return 2;
    }
    if (kind == UIBUILD_KIND_PLOT) {
        uint64_t station_id = 0, sector_id = 0;
        unsigned char plot_box[UIBUILD_PLOT_BOX_BYTES], transform[UIBUILD_PLOT_XFORM_BYTES];
        int gone = 0;
        uibuild_arena_used = 0;
        uibuild_reader r = {data, n, 0, NULL, x, 1};
        if (uibuild_gcomponent(&r, record, &station_id, &gone) < 0 ||
            uibuild_gcomponent(&r, record, &sector_id, &gone) < 0) {
            x->state = UIBUILD_RX_IDLE;
            *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
            return -1;
        }
        uibuild_gbytes(&r, plot_box, UIBUILD_PLOT_BOX_BYTES);
        uibuild_gbytes(&r, transform, UIBUILD_PLOT_XFORM_BYTES);
        if (r.why || r.at != n) {
            x->state = UIBUILD_RX_IDLE;
            *why = "ui_build_record";
            return -1;
        }
        const char *skip = NULL;
        int scoped = uibuild_factions && slot >= 2;
        if (scoped && !uitrade_wanted()) {
            skip = "needs_trade";
        } else if (gone == 1 || !station_id || !sector_id) {
            skip = "gone";
        } else if (gone == 2) {
            skip = "depends";
        } else {
            unsigned char *const object = uirep_component(station_id);
            void *const own = scoped ? uitrade_slot_faction(slot) : *uitrade_player_faction();
            if (!object || !uirep_component(sector_id)) {
                skip = "gone";
            } else if (!own || uitrade_owner(object) != own) {
                skip = "owner";
            }
        }
        if (!skip && scoped) {
            const int s = uitrade_scope_enter(slot);
            if (s < 0) {
                skip = "scope";
            } else if (!s) {
                scoped = 0;
            }
        }
        ++x->record;
        if (skip) {
            x->ran[record] = 2;
            uibuild_fold(x, 0, 2);
            InterlockedIncrement64(&uibuild_records_skipped);
            status_row row = status_begin(what, capacity);
            status_separate(&row);
            status_append_text(&row, "MoveBuildPlot");
            status_text(&row, "skipped", skip);
            return 1;
        }
        int fault = 0;
        __try {
            uibuild_plot_run(station_id, sector_id, plot_box, transform);
        } __except (GetExceptionCode() == EXCEPTION_ACCESS_VIOLATION ? EXCEPTION_EXECUTE_HANDLER
                                                                     : EXCEPTION_CONTINUE_SEARCH) {
            fault = 1;
        }
        if (scoped && !uitrade_scope_leave() && !fault) {
            *why = "ui_trade_scope";
            return -1;
        }
        if (fault) {
            *why = "ui_fault";
            return -1;
        }
        x->results[record] = 1;
        x->ran[record] = 1;
        uibuild_fold(x, 1, 1);
        InterlockedIncrement64(&uibuild_records_ran);
        mpp_cmd_note(slot, station_id);
        status_row row = status_begin(what, capacity);
        status_separate(&row);
        status_append_text(&row, "MoveBuildPlot");
        return 1;
    }
    const uibuild_claim *c = &uibuild_claims[id];
    uint64_t a[UIBUILD_ARGS] = {0};
    uint32_t bits = 0;
    int gone = 0;
    uibuild_arena_used = 0;
    uibuild_reader r = {data, n, 0, NULL, x, 1};
    unsigned cancel_list = UIBUILD_TASK_LISTS;
    int decoded = uibuild_decode(c, &r, record, a, &bits, &gone, &cancel_list);
    if (decoded < 0) {
        x->state = UIBUILD_RX_IDLE;
        *why = r.why ? "ui_build_record" : "ui_ref_mismatch";
        return -1;
    }
    if ((flags & UIBUILD_FLAG_REACH) && slot == pstk_capture_slot) {
        x4plot_landed(a[0], stats.issued);
    }
    const char *skip = NULL;
    int plan = !strcmp(c->name, UIBUILD_PLAN_CLAIM), scoped = uibuild_factions && slot >= 2;
    const uint64_t inv_arg =
            (c->slots == UIBUILD_SLOTS_INVENTORY_ARG || c->slots == UIBUILD_SLOTS_TASK6_PAINT) ? a[c->arg]
                                                                                               : 0;
    if (blocked) {
        skip = record == 1 ? "mod_changed" : "depends";
    } else if (uibuild_slot_refusal(c, slot, inv_arg, &skip)) {
    } else if (gone == 1) {
        skip = "gone";
    } else if (gone == 2) {
        skip = "depends";
    } else if (uibuild_other_ship(c, a, slot)) {
        skip = "other_slot_ship";
    } else if ((skip = uibuild_unit_refused(c, a[0], slot)) != NULL) {
    } else if (!uibuild_factions && !strcmp(c->name, "ClaimShip") && review != 1) {
        /* Starting a claim launches a marine, but the ship stays claimable
         * until the pod arrives. Ask the shared company's local ledger with
         * the resolved source and target before consuming the record. */
        if (!review && crew) {
            memcpy(crew, a, 2 * sizeof(*crew));
            x->at -= head + n;
            return 4;
        }
        skip = review == -1 ? "claim_pending" : review == -2 ? "claim_changed" : "claim_unknown";
    } else if (!uibuild_factions && !strcmp(c->name, "AssignHiredActor") && a[2] &&
               !strcmp((const char *)(uintptr_t)a[2], "aipilot") && review != 1) {
        /* Two ships can offer the same person a post before the first transfer appears in X4.
         * Return only the decoded IDs. The caller reviews this same record before consuming it. */
        if (!review && crew) {
            memcpy(crew, (const void *)(uintptr_t)a[0], sizeof(uibuild_actor));
            crew[3] = a[1];
            x->at -= head + n;
            return 5;
        }
        skip = review == -1 ? "person_changed" : review == -2 ? "post_changed" : "post_unknown";
    } else if (!strcmp(c->name, "PerformCrewExchange2") && (a[4] || a[6]) && !a[7] && !a[8] && !a[9] &&
               review != 1) {
        /* The two crew lists can change while a click is in flight. X4 can
         * return an empty reason even if it silently ignores a stale order.
         * Hand the local Lua caller the resolved IDs and both seed lists. No
         * record consumed, no other ship's bytes and no pointers sent to Lua.
         * Captain changes use different capacity rules and stay with X4. */
        if (!review && crew) {
            memcpy(crew, a + 1, 6 * sizeof(*crew));
            x->at -= head + n;
            return 3;
        }
        skip = review == -1 ? "crew_changed" : review == -2 ? "crew_full" : "crew_unknown";
    } else if (unpaid_plot ||
               (x->purchase && x->ran[x->purchase - 1] != 1 && !strcmp(c->name, "AddBuildTask6"))) {
        skip = "unpaid";
    } else if (!strcmp(c->name, "SellPlayerShip") &&
               (!record || record >= uibuild_sales()->end[slot - 1] || x->ran[record - 1] != 1)) {
        skip = "unpaid";
    } else if ((flags & UIBUILD_FLAG_AFTER) &&
               (!record || x->ran[record - 1] != 1 || !x->results[record - 1])) {
        skip = "condition";
    } else if (
            !strcmp(c->name,
                    "ReserveBuildPlot")) { /* the plot's faction: "player", in factions mode slot k's own */
        const char *want = scoped ? uibuild_faction_id[slot - 1] : "player",
                   *given = (const char *)(uintptr_t)a[1];
        if (!want[0] || !given || strcmp(given, want)) {
            skip = "faction";
        }
    }
    if (!skip && !uibuild_factions && a[1] && !strcmp(c->name, "AddBuildTask6")) {
        skip = uibuild_refit_refusal(tick, a[1]);
        if (!skip && uibuild_unpaid_repair(x, slot, record)) {
            skip = "unpaid";
        }
    }
    if (plan && !skip && !uibuild_factions) {
        for (unsigned i = 0; i < accepted_count; i++) {
            if (accepted_plans[i] == a[0]) {
                skip = "plan_pending";
                break;
            }
        }
        if (!skip && accepted_count == PILOT_SLOTS * UIBUILD_RECORDS_CAP) {
            skip = "plan_limit";
        }
    }
    /* Factions mode, slots 2+: the call runs with X4's player faction = the slot's (the trade family's
     * scope). */
    if (!skip && scoped) {
        int s = uitrade_scope_enter(slot);
        if (s < 0) {
            skip = "scope";
        } else if (!s) {
            scoped = 0;
        }
    }
    ++x->record;
    if (skip) {
        x->ran[record] = 2;
        uibuild_fold(x, 0, 2);
        InterlockedIncrement64(&uibuild_records_skipped);
        if (plan) {
            InterlockedIncrement64(&uicons_skipped);
        }
        status_row row = status_begin(what, capacity);
        status_separate(&row);
        status_append_text(&row, c->name);
        status_text(&row, "skipped", skip);
        return 1;
    }
    if (!strcmp(c->name, "SellPlayerShip")) {
        uibuild_sale_set *sales = uibuild_sales();
        sales->ships[sales->count++] = a[0];
    }
    /* The plot's size and centre as they are now: the menu read them before its ExtendBuildPlot ran. */
    if (!strcmp(c->name, "PayBuildPlotSize") && (flags & UIBUILD_FLAG_AFTER) && uibuild_fn.plot_size &&
        uibuild_fn.plot_center) {
        uibuild_fn.plot_size((void *)(uintptr_t)a[1], a[0]);
        uibuild_fn.plot_center((void *)(uintptr_t)a[2], a[0]);
    }
    /* A plot that has the asked size already: X4 has nothing to add. */
    const int reached = (flags & UIBUILD_FLAG_REACH) &&
                        !uibuild_plot_reach(a[0], (void *)(uintptr_t)a[1], (void *)(uintptr_t)a[2]);
    void *entry = plan ? NULL : uibuild_entry_of(id);
    uint64_t result = 0;
    int fault = 0, plan_ran = 0;
    const char *plan_skip = NULL;
    /* An inventory mod (or build task with a paintmod) of slots 2+: X4's "the player" is the slot's own for
     * the call. A scope that cannot be entered stops the replay: the record never runs on slot 1's inventory on
     * some clients. For AddBuildTask6 with paint, also mirror slot k's active default paint theme into
     * slot k's player entity (+0x6bb8) so X4's free-default-paint check matches slot k's theme. */
    const int own = slot >= 2 && uibuild_inventory_claim(c, inv_arg);
    unsigned char *const p1 = own && c->slots == UIBUILD_SLOTS_TASK6_PAINT ? pnat_player() : NULL;
    void *paint_theme = NULL;
    if (own && c->slots == UIBUILD_SLOTS_TASK6_PAINT) {
        if (!pss_slot_paint_theme(slot, &paint_theme) && p1) {
            read_local(p1 + UIBUILD_PLAYER_PAINT, &paint_theme, 8);
        }
    }
    if (own) {
        if (!(uibuild_own_enter ? uibuild_own_enter : mpp_call_enter)(slot)) {
            if (scoped) {
                uitrade_scope_leave();
            }
            *why = "ui_build_inventory_scope";
            return -1;
        }
        InterlockedIncrement64(&uibuild_own_scopes);
    }
    unsigned char *pk = NULL;
    void *saved_paint_theme = NULL;
    int paint_swapped = 0;
    if (own && c->slots == UIBUILD_SLOTS_TASK6_PAINT) {
        pk = pnat_player();
        if (pk && pk != p1 && read_local(pk + UIBUILD_PLAYER_PAINT, &saved_paint_theme, 8)) {
            memcpy(pk + UIBUILD_PLAYER_PAINT, &paint_theme, 8);
            paint_swapped = 1;
        }
    }
    static uibuild_task_before before; /* frame thread only, keep large queues off the stack */
    const int remember = cancel_list < UIBUILD_TASK_LISTS &&
                         uibuild_task_snapshot(&before, a[0], uirep_component(a[0]), cancel_list, tick);
    const uint64_t expected = plan || reached ? 0 : mpp_expect_push(slot, c->name);
    __try {
        if (reached) {
            result = 1;
        } else if (plan) {
            result = uicons_apply(slot, a[0], &plan_skip,
                                  &plan_ran); /* X4's commit path with the carried plan */
        } else if (strchr(c->spec, 'f')) {
            float v;
            memcpy(&v, &bits, 4);
            ((uibuild_float1_fn)entry)(a[0], v);
        } else {
            result = ((uibuild_call_fn)entry)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9],
                                              a[10], a[11]);
        }
    } __except (GetExceptionCode() == EXCEPTION_ACCESS_VIOLATION ? EXCEPTION_EXECUTE_HANDLER
                                                                 : EXCEPTION_CONTINUE_SEARCH) {
        fault = 1;
    }
    if (paint_swapped) {
        memcpy(pk + UIBUILD_PLAYER_PAINT, &saved_paint_theme, 8);
    }
    if (expected && (fault || !(result & UINT8_MAX))) {
        mpp_expect_cancel(expected);
    }
    if (own && !(uibuild_own_leave ? uibuild_own_leave : mpp_call_leave)(slot) && !fault) {
        if (scoped) {
            uitrade_scope_leave();
        }
        *why = "ui_build_inventory_scope";
        return -1;
    }
    if (scoped && !uitrade_scope_leave() && !fault) {
        *why = "ui_trade_scope";
        return -1;
    }
    if (fault) {
        *why = "ui_fault";
        return -1;
    }
    if (plan && !plan_ran) {
        x->ran[record] = 2;
        uibuild_fold(x, 0, 2);
        InterlockedIncrement64(&uibuild_records_skipped);
        InterlockedIncrement64(&uicons_skipped);
        status_row row = status_begin(what, capacity);
        status_separate(&row);
        status_append_text(&row, c->name);
        status_text(&row, "skipped", plan_skip ? plan_skip : "plan");
        return 1;
    }
    if (plan) {
        if (result && !uibuild_factions) {
            accepted_plans[accepted_count++] = a[0];
        }
        x->results[record] = result;
        x->ran[record] = 1;
        uibuild_fold(x, result, 1);
        InterlockedIncrement64(&uibuild_records_ran);
        /* the station and the base the plan was made against: the open station menu reloads the plan once the
         * planned sequence is no longer that base (native_gate_ui_build_core.lua K.plan_settle; X4's build
         * storage script takes the new build task over at its next turn, not at this commit) */
        status_row row = status_begin(what, capacity);
        status_separate(&row);
        status_append_text(&row, c->name);
        status_uint(&row, "task", result ? 1u : 0u);
        status_hex64(&row, "plan", result);
        status_hex64(&row, "base", uicons_rx_base());
        status_u64(&row, "station", a[0]);
        return 1;
    }
    const char *reason = NULL;
    uint64_t value = 1;
    switch (c->ret) {
        case UIBUILD_RET_BOOL:
            value = result & 0xffu;
            break;
        case UIBUILD_RET_U64:
            value = result;
            break;
        case UIBUILD_RET_REASON:
            reason = (const char *)(uintptr_t)result;
            value = reason && !reason[0];
            break;
        case UIBUILD_RET_STRUCT_REASON:
            memcpy(&reason, (const void *)(uintptr_t)a[0], 8);
            value = reason && !reason[0];
            break;
        default:
            value = 1;
            break;
    }
    if (cancel_list < UIBUILD_TASK_LISTS && value) {
        uibuild_task_cancelled(remember ? &before : NULL, a[0], a[1]);
    } else if (!uibuild_factions && value && !strcmp(c->name, "AddBuildTask6")) {
        uibuild_task_added(a[0], tick, value);
    }
    x->results[record] = value;
    x->ran[record] = 1;
    /* The money call needs this client's task ID. The receipt records only whether it was created. */
    uibuild_fold(x, c->pred == UIBUILD_PRED_TOKEN ? (uint64_t)(value != 0) : value, 1);
    InterlockedIncrement64(&uibuild_records_ran);
    for (unsigned i = 0; i < UIBUILD_ARGS && c->spec[i]; i++) {
        if (c->spec[i] == 'I' || c->spec[i] == 'i') {
            mpp_cmd_note(slot, a[i]);
        }
    }
    char text[48] = "";
    if (reason) {
        size_t k = 0;
        for (; reason[k] && k < sizeof(text) - 1; k++) {
            text[k] = (char)(reason[k] == ' ' || reason[k] == ',' ? '_' : reason[k]);
        }
        text[k] = 0;
    }
    if (c->ret == UIBUILD_RET_REASON || c->ret == UIBUILD_RET_STRUCT_REASON) {
        status_row row = status_begin(what, capacity);
        status_key(&row, c->name);
        status_append_text(&row, text[0] ? text : "ok");
    } else if (c->ret == UIBUILD_RET_VOID) {
        status_row row = status_begin(what, capacity);
        status_separate(&row);
        status_append_text(&row, c->name);
    } else {
        status_row row = status_begin(what, capacity);
        status_key(&row, c->name);
        status_append_u64(&row, value);
    }
    return 1;
}

/* Original entry for the native harness. The Lua entry always requests the
 * review before it commits a regular crew exchange. */
static inline int uibuild_step(unsigned slot, uint64_t tick, char *what, size_t capacity, unsigned *lua,
                               const unsigned char **payload, unsigned *length, const char **why,
                               int *scope) {
    return uibuild_step_reviewed(slot, tick, what, capacity, lua, payload, length, why, scope, 1, NULL);
}
