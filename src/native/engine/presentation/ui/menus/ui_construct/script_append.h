/* Optional append for unattended construction tests. Only the local script reads this text.
 * The wire still carries a normal plan, guarded by its owner, original sequence and plot. */
typedef struct {
    uint64_t map, base;
    uicons_entry entry;
    char macro[UIBUILD_STRING_MAX + 1];
} uicons_addition;

/* Read one origin in metres. Only small integer coordinates inside the original plot are accepted. */
static int uicons_append_axis(const char *text, float size, float center, float *value) {
    const char *digits = text + (text[0] == '-');
    size_t n = strspn(digits, "0123456789");
    if (!n || n > 6 || digits[n] || !(size > 0 && size <= 1000000.0f)) {
        return 0;
    }
    *value = (float)strtol(text, NULL, 10);
    return *value > center - size * 0.5f && *value < center + size * 0.5f;
}

/* After "append:" expect the open construction map, 16 hex base, macro, x, y, z. No second row. */
static const char *uicons_append_read(uicons_addition *a, uint64_t container, const char *tail) {
    char text[UIBUILD_STRING_MAX + 96], *fields[6];
    size_t length = strlen(tail);
    if (!length || length >= sizeof(text)) {
        return "append_spec";
    }
    memcpy(text, tail, length + 1);
    fields[0] = text;
    for (unsigned i = 1; i < 6; i++) {
        char *cut = strchr(fields[i - 1], ',');
        if (!cut || cut == fields[i - 1]) {
            return "append_spec";
        }
        *cut = 0;
        fields[i] = cut + 1;
    }
    size_t maplen = strlen(fields[0]), n = strlen(fields[2]);
    if (maplen > 19 || strspn(fields[0], "0123456789") != maplen || strlen(fields[1]) != 16 ||
        strspn(fields[1], "0123456789abcdefABCDEF") != 16 || n > UIBUILD_STRING_MAX ||
        strspn(fields[2], "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789") != n) {
        return "append_spec";
    }
    a->map = strtoull(fields[0], NULL, 10);
    a->base = strtoull(fields[1], NULL, 16);
    if (!a->map || !uicons_macro(fields[2], (unsigned)n)) {
        return "append_spec";
    }
    uint32_t bits[6];
    float plot[6], matrix[16] = {0};
    uicons_plot(container, bits);
    memcpy(plot, bits, sizeof(plot));
    for (unsigned i = 0; i < 3; i++) {
        if (!uicons_append_axis(fields[3 + i], plot[i], plot[3 + i], &matrix[i])) {
            return "append_position";
        }
    }
    matrix[4] = matrix[9] = matrix[14] = 1.0f;
    memcpy(a->macro, fields[2], n + 1);
    a->entry.macro = a->macro;
    a->entry.pred = UICONS_NONE;
    memcpy(a->entry.transform, matrix, sizeof(matrix));
    return NULL;
}
