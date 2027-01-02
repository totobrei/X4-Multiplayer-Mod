/* UI build, part: the open batch out as parts; a received part's check. */

/* ---- Batches out ---- */

static uint64_t uibuild_check_hash(const unsigned char *b, unsigned n) {
    return pstk_fnv(b, n, 0x55494255494c4c47ULL);
}   /* "UIBUILLG" */
static unsigned uibuild_push_parts(const unsigned char *stream, unsigned head, unsigned size,
                                   unsigned parts) {
    const unsigned data = UIREP_EVENT_FIT - head;
    unsigned pushed = 0;
    for (unsigned p = 0; p < parts; p++) {
        unsigned char part[UIREP_EVENT_MAX];
        unsigned at = p * data, n = size - at < data ? size - at : data;
        part[0] = uibuild_seq;
        if (uibuild_stream.enabled) {
            part[1] = (unsigned char)p;
            part[2] = (unsigned char)(p >> 8);
            part[3] = (unsigned char)parts;
            part[4] = (unsigned char)(parts >> 8);
        } else {
            part[1] = (unsigned char)p;
            part[2] = (unsigned char)parts;
        }
        memcpy(part + head, stream + at, n);
        if (!uirep_push(UIBUILD_OP_PART, part, head + n)) {
            break;
        }
        ++pushed;
    }
    return pushed;
}
/* A long batch (its check and bytes: stream, n) into the bulk lane, its reference queued in its parts' place:
 * 1 done (the open batch closed), 0 the lane is off or refused it (the caller cuts parts as before). The
 * reference is taken into an input only once every present client holds the record (ui_replay section.h
 * uirep_take_as). */
static int uibuild_lane_out(const unsigned char *stream, unsigned n) {
    unsigned char ref[UIBUILD_LANE_REF], id[BLANE_ID];
    if (!blane_armed() || UIREP_QUEUE == uirep_queue_count || !blane_put(stream, n, id)) {
        return 0;
    }
    ref[0] = uibuild_seq;
    ref[1] = ref[2] = ref[3] = ref[4] = 0; /* index 0, count 0: a reference */
    memcpy(ref + UIBUILD_LONG_HEAD, id, BLANE_ID);
    for (unsigned i = 0; i < 4; i++) {
        ref[UIBUILD_LONG_HEAD + BLANE_ID + i] = (unsigned char)(n >> (8 * i));
    }
    uibuild_flushing = 1;
    const int pushed = uirep_push(UIBUILD_OP_PART, ref, (unsigned)sizeof(ref));
    uibuild_flushing = 0;
    if (!pushed) {
        uibuild_note("batch", "refused");
        InterlockedIncrement64(&uibuild_dropped);
    } else {
        InterlockedIncrement64(&uibuild_batches_out);
        InterlockedIncrement64(&uibuild_parts_out);
        ++blane.refs_out;
        uibuild_stream.sent_parts = 1;
        uibuild_stream.sent_bytes = n;
        uibuild_stream.sent_seq = uibuild_seq;
        uibuild_stream.sent_new = 1;
    }
    uibuild_reset_open();
    ++uibuild_seq;
    return 1;
}
/* Called only on locally written or fully validated records. A shared
 * workbench confirmation starts a fresh batch. The first string must
 * therefore be a literal. Do not intern it twice when inspecting the order. */
typedef struct {
    uint64_t component;
    int weapon, shield;
    const unsigned char *ware, *payment;
    unsigned ware_length, payment_length, last;
} uibuild_workbench;
static unsigned uibuild_record_length(const unsigned char *h) {
    unsigned n = 0;
    for (unsigned i = 0; i + 3 < uibuild_record_head(); ++i) {
        n |= (unsigned)h[3 + i] << (8 * i);
    }
    return n;
}
static int uibuild_workbench_order(const unsigned char *first, unsigned records, uibuild_workbench *order) {
    const unsigned head = uibuild_record_head(), ref = 1 + UIREP_REF;
    /* The codec's first byte is the argument count. Existing installations
     * use six or eight. Never treat a partial installation as a removal. */
    const unsigned length = uibuild_record_length(first);
    const int removal = length && first[head] == 9;
    if (removal ? records != 2 : records < 3) {
        return 0;
    }
    const unsigned char *remove = first + head + length;
    if (remove[0] != 'N' || remove[2]) {
        return 0;
    }
    const char *name = uibuild_claims[remove[1]].name;
    const int weapon = !strcmp(name, "DismantleWeaponMod");
    const int shield = !strcmp(name, "DismantleShieldMod");
    const unsigned targets = shield ? 2 * ref : ref;
    const unsigned nremove = uibuild_record_length(remove);
    if (nremove != targets + (shield ? 2 : 0) || remove[head] != UIBUILD_REF_ID) {
        return 0;
    }
    /* The main shield is addressed by the hull twice and the empty group.
     * The removal writes the first literal. An install reuses string #0. */
    if (shield && (memcmp(remove + head, remove + head + ref, ref) ||
                   remove[head + targets] != UIBUILD_STR_NEW || remove[head + targets + 1])) {
        return 0;
    }
    *order = (uibuild_workbench){.weapon = weapon, .shield = shield, .ware = (const unsigned char *)""};
    if (removal) {
        order->last = 1;
        return weapon || shield;
    }
    if (!weapon && !shield && strcmp(name, "DismantleShipMod")) {
        return 0;
    }
    const unsigned char *install = remove + head + nremove;
    order->last = 2;
    if (install[0] == 'L' && install[1] == 1) {
        const unsigned n = uibuild_record_length(install);
        if (records < 4 || !n || n > UIBUILD_BATCH_MAX) {
            return 0;
        }
        order->payment = install + head;
        order->payment_length = n;
        order->last = 3;
        install += head + n;
    }
    const char *call = shield ? "InstallShieldMod" : weapon ? "InstallWeaponMod" : "InstallShipMod";
    const unsigned prefix = targets + (shield ? 1 : 0);
    if (install[0] != 'N' || install[2] || strcmp(uibuild_claims[install[1]].name, call) ||
        uibuild_record_length(install) <= prefix + 2 || memcmp(remove + head, install + head, targets) ||
        (shield && install[head + targets] != 0)) {
        return 0;
    }
    const unsigned char *literal = install + head + prefix;
    order->ware = literal + 2;
    order->ware_length = literal[1];
    return literal[0] == UIBUILD_STR_NEW && uibuild_record_length(install) == prefix + 2 + literal[1] &&
           !memchr(order->ware, 0, order->ware_length);
}

static int uibuild_drop_open(const char *what, const char *why) {
    uibuild_note(what, why);
    InterlockedIncrement64(&uibuild_dropped);
    uibuild_reset_open();
    ++uibuild_seq;
    return 0;
}
/* Queue the complete batch, or drop it on every client. */
static int uibuild_flush(const char *reason) {
    (void)reason;
    if (!uibuild_open_records || uibuild_flushing) {
        return 0;
    }
    uibuild_workbench order;
    if (uibuild_open[0] == 'L' && uibuild_open[1] == 5 &&
        !uibuild_workbench_order(uibuild_open, uibuild_open_records, &order)) {
        return uibuild_drop_open("InstallShipMod", "incomplete_mod");
    }
    if (uibuild_stream.sale_records &&
        (!uibuild_stream.sale_ids[0] || uibuild_open_records != uibuild_stream.sale_records)) {
        return uibuild_drop_open("SellPlayerShip", "incomplete_sale");
    }
    const unsigned head = uibuild_stream.enabled ? UIBUILD_LONG_HEAD : UIBUILD_PART_HEAD,
                   data = UIREP_EVENT_FIT - head, check = uibuild_stream.enabled ? UIBUILD_LONG_CHECK : 0u;
    const unsigned total = UIBUILD_HEAD + uibuild_open_length, parts = (check + total + data - 1) / data;
    static unsigned char stream[UIBUILD_LONG_CHECK + UIBUILD_BATCH_CAP];
    unsigned char *batch = stream + check;
    batch[0] = UIBUILD_VERSION;
    batch[1] = (unsigned char)uibuild_open_records;
    memcpy(batch + UIBUILD_HEAD, uibuild_open, uibuild_open_length);
    if (check) {
        const uint64_t hash = uibuild_check_hash(batch, total);
        for (unsigned i = 0; i < 4; i++) {
            stream[i] = (unsigned char)(total >> (8 * i));
        }
        for (unsigned i = 0; i < 8; i++) {
            stream[4 + i] = (unsigned char)(hash >> (8 * i));
        }
    }
    const char *why = NULL;
    if (parts > (uibuild_stream.enabled ? UIBUILD_LONG_PARTS_MAX : UIBUILD_PARTS_MAX) ||
        total > uibuild_batch_limit()) {
        why = "too_long";
    } else if (uibuild_stream.enabled && parts >= UIBUILD_LANE_PARTS &&
               uibuild_lane_out(stream, check + total)) {
        return 1; /* the bulk lane carries it; its reference is queued */
    } else if (UIREP_QUEUE - uirep_queue_count < parts) {
        why = "queue_full";
    }
    if (why) {
        return uibuild_drop_open("batch", why);
    }
    uibuild_flushing = 1;
    unsigned pushed = uibuild_push_parts(stream, head, check + total, parts);
    uibuild_flushing = 0;
    if (pushed != parts) {
        uibuild_note("batch", pushed ? "torn" : "refused");
        InterlockedIncrement64(&uibuild_dropped);
    } else {
        InterlockedIncrement64(&uibuild_batches_out);
        InterlockedExchangeAdd64(&uibuild_parts_out, (LONG64)parts);
        uibuild_stream.sent_parts = parts;
        uibuild_stream.sent_bytes = check + total; /* the parts' data: what every client joins */
        uibuild_stream.sent_seq = uibuild_seq;
        uibuild_stream.sent_new = 1;
    }
    uibuild_reset_open();
    ++uibuild_seq;
    return pushed == parts;
}
/* The head of this module's parts: seq, index and count (3 bytes; 5 when transfers are long). The replay's
 * take grows a part into a section's room by it (ui/replay/ui_replay/section.h uirep_part_grow). */
static unsigned uibuild_part_head(void) {
    return uibuild_stream.enabled ? UIBUILD_LONG_HEAD : UIBUILD_PART_HEAD;
}
/* uirep_push: an event of another family closes the open batch first (call order across families). */
static void uibuild_before_push(unsigned op) {
    if (op != UIBUILD_OP_PART && uibuild_open_records && !uibuild_flushing) {
        uibuild_flush("event");
    }
}

/* ---- The wire (every client) ---- */

/* A received part: its slot may send this family's parts. */
static int uibuild_event_ok(unsigned slot, unsigned op, const unsigned char *data, unsigned n,
                            const char **why) {
    (void)slot;
    if (op != UIBUILD_OP_PART || !(uirep_families & UIBUILD_FAMILIES)) {
        *why = "ui_build";
        return 0;
    }
    if (uibuild_stream.enabled) {
        if (n <= UIBUILD_LONG_HEAD) {
            *why = "ui_build";
            return 0;
        }
        const unsigned index = data[1] | data[2] << 8, count = data[3] | data[4] << 8;
        if (!index && !count) { /* a reference to a record of the bulk lane */
            if (n != UIBUILD_LANE_REF) {
                *why = "ui_build";
                return 0;
            }
            return 1;
        }
        if (!count || count > UIBUILD_LONG_PARTS_MAX || index >= count ||
            (!index && n <= UIBUILD_LONG_HEAD + UIBUILD_LONG_CHECK)) {
            *why = "ui_build";
            return 0;
        }
        return 1;
    }
    if (n <= UIBUILD_PART_HEAD || !data[2] || data[2] > UIBUILD_PARTS_MAX || data[1] >= data[2]) {
        *why = "ui_build";
        return 0;
    }
    return 1;
}
