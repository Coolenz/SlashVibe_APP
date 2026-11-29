/* Device-mirror pipeline regression for libSlashVibeFirmwareScreen.dylib.
 *
 * Feeds V6 snapshot transactions, encoded like the Host codec
 * (Sources/SlashVibeDeviceProtocols/USBHDLC/USBSnapshotTransaction.swift), to the
 * mirror and to an independent firmware task pool, then checks that the mirror's
 * Dashboard workspace equals the firmware projection (card order + focus window)
 * and that nm_screen_follow and replayed joystick input move focus through the
 * same pool path. Also covers the JSON simulator fallback.
 *
 * The result digest is computed here from the Host's view of the committed state,
 * so every accepted transaction also pins that the Host's digest equals the
 * device's prepared_digest() (components/sv_hostlink_tasks/src/task_pool.c). */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "slashvibe_hostlink_protocol.h"
#include "slashvibe_hostlink_task_state.h"
#include "slashvibe_task_pool.h"
#include "slashvibe_dashboard_scroll_policy.h"
#include "sv_sound_feedback_types.h"

int nm_screen_init(void);
const void *nm_screen_frame(uint32_t time);
uint64_t nm_screen_focus(void);
int nm_screen_detail(void);
int nm_screen_snapshot(const char *json);
int nm_screen_task_state(const uint8_t *payload, uint32_t length, uint64_t frame_sequence);
void nm_screen_task_state_begin_connection(void);
void nm_screen_task_state_reset(void);
void nm_screen_follow(uint32_t page, uint32_t focus_index, uint64_t task_id);
uint32_t nm_screen_workspace(uint64_t *ids, uint32_t capacity);
int nm_screen_page(void);
int nm_screen_pool_mode(void);
int nm_screen_joystick(uint32_t arrival_ms, uint32_t event_ms, uint32_t epoch,
                       uint32_t fields, uint32_t direction, uint32_t button);
int32_t nm_screen_detail_scroll_y(void);
int nm_screen_unread_attention(uint64_t task_id);
int nm_screen_poll_sound_cue(void);
const int16_t *nm_screen_builtin_sound_samples(int cue, uint32_t *sample_count);

#define CHECK(condition, ...) do { if(!(condition)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n  ", __FILE__, __LINE__, #condition); \
    fprintf(stderr, __VA_ARGS__); fprintf(stderr, "\n"); exit(1); } } while(0)

enum { TASK_COUNT = 12, MAX_TASKS = TASK_COUNT + 1, EPOCH = 77 };
enum {
    SNAPSHOT_TRANSACTION_VERSION = 6U,
    OP_ADD_TASK = 1U, OP_UPDATE_TASK = 2U, OP_REMOVE_TASK = 3U,
    OP_ORDER = 4U, OP_SELECTION = 5U,
    FIELD_PROVIDER = 1U, FIELD_STATE = 2U, FIELD_ELAPSED = 3U,
    FIELD_TITLE = 4U, FIELD_PROGRESS = 5U, FIELD_PROMPT = 6U, FIELD_REPLY = 7U,
};
static uint32_t clock_ms = 1000;
#define LONG_REPLY "Need approval.\n\nLine 1 of a long reply\nLine 2 of a long reply\nLine 3 of a long reply\n" \
    "Line 4 of a long reply\nLine 5 of a long reply\nLine 6 of a long reply\nLine 7 of a long reply\n" \
    "Line 8 of a long reply\nLine 9 of a long reply\nLine 10 of a long reply\nLine 11 of a long reply\n" \
    "Line 12 of a long reply\nLine 13 of a long reply\nLine 14 of a long reply\nLine 15 of a long reply"

static sv_task_pool_t firmware_pool;           /* independent reference pool */
static slashvibe_card_state_t reference_selected;
static slashvibe_cards_state_t reference_cards;

static void advance(unsigned frames) {
    for(unsigned i = 0; i < frames; ++i) { clock_ms += 16; (void)nm_screen_frame(clock_ms); }
}

/* Sound cues queued by the firmware feedback service since the last drain. */
static int last_sound_cue = -1;
static int drain_sound_cues(void) {
    int count = 0, cue;
    while((cue = nm_screen_poll_sound_cue()) >= 0) { last_sound_cue = cue; ++count; }
    return count;
}

/* ===================== Host view of the committed device state ===================== */

/* What USBSnapshotState keeps after each acknowledged transaction. Task i has id
 * 1000 + i, so index order is id order. */
typedef struct {
    sv_host_task_t tasks[MAX_TASKS];
    uint32_t versions[MAX_TASKS];
    uint64_t order[MAX_TASKS];
    uint32_t count;
    uint64_t selected;
    uint32_t version;
} host_state_t;
static host_state_t host;

static sv_host_task_t make_task(uint8_t index) {
    sv_host_task_t task = {0};
    task.has_task = true;
    task.task_id = 1000U + index;
    task.provider = index % 2 ? SV_HOST_PROVIDER_CODEX : SV_HOST_PROVIDER_CLAUDE;
    task.state = SV_HOST_TASK_RUN;
    task.elapsed_seconds = 10U * index;
    snprintf(task.title, sizeof(task.title), "Task %u", (unsigned)index);
    snprintf(task.progress_text, sizeof(task.progress_text), "step %u", (unsigned)index);
    return task;
}

/* ===================== V6 transaction encoding ===================== */

static uint8_t *put_le16(uint8_t *p, uint16_t value) { slashvibe_hostlink_write_le16(p, value); return p + 2U; }
static uint8_t *put_le32(uint8_t *p, uint32_t value) { slashvibe_hostlink_write_le32(p, value); return p + 4U; }
static uint8_t *put_le64(uint8_t *p, uint64_t value) { slashvibe_hostlink_write_le64(p, value); return p + 8U; }
static uint8_t *put_field(uint8_t *p, unsigned id, const void *data, size_t length) {
    *p++ = (uint8_t)id;
    p = put_le16(p, (uint16_t)length);
    memcpy(p, data, length);
    return p + length;
}
static uint8_t *put_text_field(uint8_t *p, unsigned id, const char *text) {
    return put_field(p, id, text, strlen(text));
}
/* Operation 1 / 2 body: task id, task version, then the fields by id. */
static uint8_t *put_task_head(uint8_t *p, const host_state_t *state, unsigned index) {
    p = put_le64(p, state->tasks[index].task_id);
    return put_le32(p, state->versions[index]);
}
static uint8_t *put_elapsed(uint8_t *p, const sv_host_task_t *task) {
    uint8_t elapsed[4];
    slashvibe_hostlink_write_le32(elapsed, task->elapsed_seconds);
    return put_field(p, FIELD_ELAPSED, elapsed, sizeof(elapsed));
}
static uint8_t *put_record(uint8_t *p, const host_state_t *state, unsigned index) {
    const sv_host_task_t *task = &state->tasks[index];
    p = put_task_head(p, state, index);
    p = put_field(p, FIELD_PROVIDER, &(uint8_t){(uint8_t)task->provider}, 1U);
    p = put_field(p, FIELD_STATE, &(uint8_t){(uint8_t)task->state}, 1U);
    p = put_elapsed(p, task);
    p = put_text_field(p, FIELD_TITLE, task->title);
    p = put_text_field(p, FIELD_PROGRESS, task->progress_text);
    p = put_text_field(p, FIELD_PROMPT, task->prompt_text);
    return put_text_field(p, FIELD_REPLY, task->reply_text);
}
/* An operation is [type][body length LE32][body]; the length is patched once the
 * body is written. */
static uint8_t *begin_op(uint8_t *p, unsigned type) { *p++ = (uint8_t)type; return p + 4U; }
static uint8_t *end_op(uint8_t *p, uint8_t *body) {
    slashvibe_hostlink_write_le32(body - 4U, (uint32_t)(p - body));
    return p;
}
static uint8_t *put_single_op(uint8_t *p, unsigned type, uint64_t task_id) {
    uint8_t *body = begin_op(p, type);
    p = put_le64(body, task_id);
    return end_op(p, body);
}

/* Result digest over the committed state: every task as an operation-1 record in
 * id order, then order, then selection (USBSnapshotCodec.digest). */
static uint32_t result_digest(const host_state_t *state) {
    static uint8_t canonical[16384];
    uint8_t *p = canonical;
    for(unsigned i = 0; i < state->count; ++i) {
        uint8_t *body = begin_op(p, OP_ADD_TASK);
        p = put_record(body, state, i);
        p = end_op(p, body);
    }
    uint8_t *body = begin_op(p, OP_ORDER);
    p = body;
    for(unsigned i = 0; i < state->count; ++i) p = put_le64(p, state->order[i]);
    p = end_op(p, body);
    body = begin_op(p, OP_SELECTION);
    p = put_le64(body, state->selected);
    p = end_op(p, body);
    return slashvibe_hostlink_crc32_reflected(canonical, (size_t)(p - canonical));
}

/* Header, digest and trailing CRC32 around the operations written so far. */
static size_t finish_transaction(uint8_t *payload, uint8_t *ops_end, uint64_t sequence,
                                 uint8_t mode, uint32_t base_version, const host_state_t *state) {
    payload[0] = SNAPSHOT_TRANSACTION_VERSION;
    payload[1] = mode;
    slashvibe_hostlink_write_le64(payload + 2U, sequence);
    slashvibe_hostlink_write_le32(payload + 10U, base_version);
    slashvibe_hostlink_write_le32(payload + 14U, base_version + 1U);
    slashvibe_hostlink_write_le32(payload + 18U, result_digest(state));
    uint32_t crc = slashvibe_hostlink_crc32_reflected(payload, (size_t)(ops_end - payload));
    return (size_t)(put_le32(ops_end, crc) - payload);
}

/* Host board order deliberately differs from task id order. */
static const uint8_t host_order[TASK_COUNT] = {7, 2, 11, 0, 5, 9, 1, 10, 3, 8, 6, 4};

static size_t build_full(uint8_t *payload, uint64_t sequence) {
    memset(&host, 0, sizeof(host));
    host.count = TASK_COUNT;
    for(uint8_t i = 0; i < TASK_COUNT; ++i) {
        host.tasks[i] = make_task(i);
        host.versions[i] = 1U;
        host.order[i] = 1000U + host_order[i];
    }
    host.selected = host.order[0];
    host.version = 1U;
    uint8_t *p = payload + 22U;
    for(unsigned i = 0; i < host.count; ++i) {
        uint8_t *body = begin_op(p, OP_ADD_TASK);
        p = put_record(body, &host, i);
        p = end_op(p, body);
    }
    uint8_t *body = begin_op(p, OP_ORDER);
    p = body;
    for(unsigned i = 0; i < host.count; ++i) p = put_le64(p, host.order[i]);
    p = end_op(p, body);
    body = begin_op(p, OP_SELECTION);
    p = put_le64(body, host.selected);
    p = end_op(p, body);
    return finish_transaction(payload, p, sequence, 0U, 0U, &host);
}

/* Delta that changes one task's state and reply: operation 2 carries the fields
 * that differ from the committed record. */
static size_t build_delta_update(host_state_t *state, uint8_t *payload, uint64_t sequence,
                                 uint8_t index, sv_host_task_state_t task_state, const char *reply) {
    sv_host_task_t *task = &state->tasks[index];
    task->state = task_state;
    snprintf(task->reply_text, sizeof(task->reply_text), "%s", reply);
    ++state->versions[index];
    uint32_t base = state->version++;
    uint8_t *body = begin_op(payload + 22U, OP_UPDATE_TASK);
    uint8_t *p = put_task_head(body, state, index);
    p = put_field(p, FIELD_STATE, &(uint8_t){(uint8_t)task->state}, 1U);
    p = put_text_field(p, FIELD_REPLY, task->reply_text);
    p = end_op(p, body);
    return finish_transaction(payload, p, sequence, 1U, base, state);
}

/* Delta that adds a task the Host appended to the board: operation 1 for the new
 * record, operation 4 for the changed order. */
static size_t build_delta_add(host_state_t *state, uint8_t *payload, uint64_t sequence, uint8_t index) {
    state->tasks[index] = make_task(index);
    snprintf(state->tasks[index].title, sizeof(state->tasks[index].title), "New task");
    state->versions[index] = 1U;
    state->order[state->count] = state->tasks[index].task_id;
    ++state->count;
    uint32_t base = state->version++;
    uint8_t *body = begin_op(payload + 22U, OP_ADD_TASK);
    uint8_t *p = put_record(body, state, index);
    p = end_op(p, body);
    body = begin_op(p, OP_ORDER);
    p = body;
    for(unsigned i = 0; i < state->count; ++i) p = put_le64(p, state->order[i]);
    p = end_op(p, body);
    return finish_transaction(payload, p, sequence, 1U, base, state);
}

static void reference_apply(const uint8_t *payload, size_t length, uint64_t sequence) {
    slashvibe_task_state_result_t result;
    CHECK(sv_task_state_apply_v6(payload, length, sequence, clock_ms, &firmware_pool, &result),
          "reference apply status=%d nack=%u", result.apply_status, result.nack_code);
    slashvibe_hostlink_task_state_project(&firmware_pool, sequence, clock_ms, &reference_selected, &reference_cards);
}

static void print_ids(const char *label, const uint64_t *ids, uint32_t count) {
    printf("  %-22s", label);
    for(uint32_t i = 0; i < count; ++i) printf(" %llu", (unsigned long long)ids[i]);
    printf("\n");
}

static void assert_mirror_matches_firmware(const char *step) {
    uint64_t mirror[16] = {0}, firmware[16] = {0};
    uint32_t count = nm_screen_workspace(mirror, 16);
    for(uint8_t i = 0; i < reference_cards.count; ++i) firmware[i] = reference_cards.cards[i].task_id;
    printf("[%s]\n", step);
    print_ids("firmware projection:", firmware, reference_cards.count);
    print_ids("mirror workspace:", mirror, count);
    printf("  focus mirror=%llu firmware_selected=%llu\n", (unsigned long long)nm_screen_focus(),
           (unsigned long long)reference_selected.task_id);
    CHECK(count == reference_cards.count, "%s count %u != %u", step, count, reference_cards.count);
    for(uint32_t i = 0; i < count; ++i) CHECK(mirror[i] == firmware[i], "%s index %u", step, i);
}

/* Reproduce the device's stepwise focus walk on the reference pool: each local
 * move resolves through slashvibe_hostlink_task_state_reproject_target(). */
static void reference_walk(uint64_t from, uint64_t to, uint64_t sequence) {
    uint64_t order[SLASHVIBE_TASK_POOL_MAX_CAPACITY];
    uint8_t count = sv_task_pool_projection_order(&firmware_pool, order);
    int a = -1, b = -1;
    for(uint8_t i = 0; i < count; ++i) { if(order[i] == from) a = i; if(order[i] == to) b = i; }
    assert(a >= 0 && b >= 0);
    int step = b > a ? 1 : -1;
    for(int i = a + step; a != b; i += step) {
        uint64_t target = 0;
        CHECK(slashvibe_hostlink_task_state_reproject_target(&firmware_pool, order[i], sequence, clock_ms,
              &reference_selected, &reference_cards, &target) == SLASHVIBE_TASK_STATE_FOCUS_SHIFTED,
              "reference reproject %llu", (unsigned long long)order[i]);
        if(i == b) break;
    }
}

/* Joystick reports as the device uploads them (JOYSTICK_STATE): device event
 * time plus a constant 30 ms delivery delay to the Host. */
enum { JOY_CENTER = 0, JOY_LEFT = 1, JOY_RIGHT = 2, JOY_UP = 3, JOY_DOWN = 4, JOY_LATENCY = 30 };
static void joystick(uint32_t direction) {
    CHECK(nm_screen_joystick(clock_ms, clock_ms - JOY_LATENCY, EPOCH, 1U, direction, 0U) == 1, "joystick %u", direction);
}
static void tap(uint32_t direction) { joystick(direction); advance(5); joystick(JOY_CENTER); advance(8); }

static int global_index(uint64_t task_id) {
    uint64_t order[SLASHVIBE_TASK_POOL_MAX_CAPACITY];
    uint8_t n = sv_task_pool_projection_order(&firmware_pool, order);
    for(uint8_t i = 0; i < n; ++i) if(order[i] == task_id) return i;
    return -1;
}
static uint64_t global_task(int index) {
    uint64_t order[SLASHVIBE_TASK_POOL_MAX_CAPACITY];
    uint8_t n = sv_task_pool_projection_order(&firmware_pool, order);
    CHECK(index >= 0 && index < n, "global index %d", index);
    return order[index];
}
/* Device list hold (slashvibe_dashboard_joystick_hold.c) on 15 ms UI ticks
 * anchored at the press: moves = edge + repeats due before the release. */
static int expected_hold_moves(uint32_t held_ms) {
    int moves = 1; uint32_t next = SV_DASHBOARD_NAV_HOLD_DELAY_MS; unsigned repeats = 0;
    for(uint32_t t = 15U; t <= held_ms; t += 15U) {
        if(t < next) continue;
        ++repeats; ++moves;
        next = t + (repeats >= SV_DASHBOARD_NAV_HOLD_FAST_AFTER ? SV_DASHBOARD_NAV_HOLD_FAST_REPEAT_MS :
                    repeats >= SV_DASHBOARD_NAV_HOLD_ACCELERATE_AFTER ? SV_DASHBOARD_NAV_HOLD_ACCELERATED_REPEAT_MS :
                    SV_DASHBOARD_NAV_HOLD_REPEAT_MS);
    }
    return moves;
}

int main(void) {
    static uint8_t payload[16384];
    CHECK(nm_screen_init(), "init");
    advance(2);
    assert(sv_task_pool_init(&firmware_pool, SLASHVIBE_TASK_POOL_MAX_CAPACITY));

    /* 1. New HostLink session + FULL baseline in Host board order. */
    nm_screen_task_state_begin_connection();
    sv_task_pool_begin_connection(&firmware_pool);
    memset(payload, 0, sizeof(payload));
    size_t length = build_full(payload, 1U);
    reference_apply(payload, length, 1U);
    CHECK(nm_screen_task_state(payload, (uint32_t)length, 1U) == 1, "full rejected");
    CHECK(nm_screen_pool_mode() == 1, "pool mode");
    advance(20);
    uint64_t host_ids[TASK_COUNT];
    for(int i = 0; i < TASK_COUNT; ++i) host_ids[i] = 1000U + host_order[i];
    print_ids("host board order:", host_ids, TASK_COUNT);
    assert_mirror_matches_firmware("full baseline");
    CHECK(drain_sound_cues() == 0, "full baseline queued sound cues");

    /* Duplicate delivery is idempotent; a corrupted payload leaves the pool unchanged. */
    CHECK(nm_screen_task_state(payload, (uint32_t)length, 1U) == 1, "duplicate");
    {
        /* Built from a scratch copy: a rejected transaction does not advance the Host state. */
        host_state_t scratch = host;
        memset(payload, 0, sizeof(payload));
        length = build_delta_update(&scratch, payload, 2U, 9, SV_HOST_TASK_INPUT, "Need approval");
    }
    payload[50] ^= 0x5AU;
    CHECK(nm_screen_task_state(payload, (uint32_t)length, 2U) == 0, "corrupted payload accepted");
    advance(2);
    assert_mirror_matches_firmware("after rejected payload");
    CHECK(drain_sound_cues() == 0, "rejected payload queued sound cues");

    /* 2. DELTA that changes attention (input state) and a reply. */
    memset(payload, 0, sizeof(payload));
    length = build_delta_update(&host, payload, 3U, 9, SV_HOST_TASK_INPUT, LONG_REPLY);
    reference_apply(payload, length, 3U);
    CHECK(nm_screen_task_state(payload, (uint32_t)length, 3U) == 1, "delta rejected");
    advance(20);
    assert_mirror_matches_firmware("delta: task 1009 waiting");
    {
        int cues = drain_sound_cues();
        CHECK(cues == 1 && last_sound_cue == SV_FEEDBACK_TASK_STATE_CHANGE,
              "run->input delta must cue once: cues=%d last=%d", cues, last_sound_cue);
    }

    /* 3. Follow device LIST focus inside the window (workspace index 3). */
    uint64_t ids[16];
    nm_screen_workspace(ids, 16);
    uint64_t before = nm_screen_focus();
    nm_screen_follow(0, 3, 0);
    advance(20);
    CHECK(nm_screen_focus() == ids[3], "follow index 3 focus=%llu", (unsigned long long)nm_screen_focus());
    reference_walk(before, ids[3], 3U);
    assert_mirror_matches_firmware("follow LIST index 3");
    CHECK(drain_sound_cues() == 0, "follow queued sound cues");

    /* 4. Follow to a task beyond the eight-card window (device reports task_id). */
    uint64_t order[SLASHVIBE_TASK_POOL_MAX_CAPACITY];
    uint8_t total = sv_task_pool_projection_order(&firmware_pool, order);
    CHECK(total == TASK_COUNT, "order count %u", total);
    before = nm_screen_focus();
    nm_screen_follow(0, 6, order[10]);
    advance(20);
    CHECK(nm_screen_focus() == order[10], "follow hidden focus=%llu", (unsigned long long)nm_screen_focus());
    reference_walk(before, order[10], 3U);
    assert_mirror_matches_firmware("follow LIST hidden task");

    /* 5. Walk back up; the window must keep a predecessor row like the device. */
    before = nm_screen_focus();
    nm_screen_follow(0, 1, order[2]);
    advance(20);
    CHECK(nm_screen_focus() == order[2], "follow up");
    reference_walk(before, order[2], 3U);
    assert_mirror_matches_firmware("follow LIST back up");

    /* 6. A delta after local browsing keeps the device's anchor. */
    memset(payload, 0, sizeof(payload));
    length = build_delta_update(&host, payload, 4U, 4, SV_HOST_TASK_CHECK, "Done");
    reference_apply(payload, length, 4U);
    CHECK(nm_screen_task_state(payload, (uint32_t)length, 4U) == 1, "delta 2 rejected");
    advance(20);
    assert_mirror_matches_firmware("delta after browsing");
    {
        int cues = drain_sound_cues();
        CHECK(cues == 1 && last_sound_cue == SV_FEEDBACK_TASK_STATE_CHANGE,
              "run->check delta must cue once: cues=%d last=%d", cues, last_sound_cue);
    }

    /* 6b. A new task arrives in a DELTA with the Host's new board order. */
    memset(payload, 0, sizeof(payload));
    length = build_delta_add(&host, payload, 5U, 12);
    reference_apply(payload, length, 5U);
    CHECK(nm_screen_task_state(payload, (uint32_t)length, 5U) == 1, "new task delta rejected");
    advance(20);
    uint64_t full_order[SLASHVIBE_TASK_POOL_MAX_CAPACITY];
    uint8_t n = sv_task_pool_projection_order(&firmware_pool, full_order);
    print_ids("firmware global order:", full_order, n);
    assert_mirror_matches_firmware("delta adds task 1012");
    CHECK(drain_sound_cues() == 0, "new-task delta queued sound cues");

    /* 6c. Device joystick replay. The device only reports its in-window index
     * on LIST, so moves past the eighth row must come from the replayed input. */
    {
        uint64_t start = nm_screen_focus();
        int start_index = global_index(start);
        for(int i = 0; i < start_index; ++i) tap(JOY_UP);
        reference_walk(start, global_task(0), 5U);
        CHECK(nm_screen_focus() == global_task(0), "joystick up to top focus=%llu", (unsigned long long)nm_screen_focus());
        assert_mirror_matches_firmware("joystick taps to top");
        for(int i = 0; i < 11; ++i) tap(JOY_DOWN);
        reference_walk(global_task(0), global_task(11), 5U);
        CHECK(nm_screen_focus() == global_task(11), "joystick 11 taps focus=%llu want %llu",
              (unsigned long long)nm_screen_focus(), (unsigned long long)global_task(11));
        assert_mirror_matches_firmware("joystick taps past row 8 (global row 12)");

        /* A status poll that predates the input must not drag the mirror back. */
        nm_screen_follow(0, 0, 0);
        advance(2);
        CHECK(nm_screen_focus() == global_task(11), "stale status applied during input");
        /* After input settles the status is authoritative again (in-window index). */
        advance(50);
        uint64_t window[16];
        nm_screen_workspace(window, 16);
        int in_window = -1;
        for(int i = 0; i < 8; ++i) if(window[i] == global_task(11)) in_window = i;
        CHECK(in_window >= 0, "focused task outside window");
        nm_screen_follow(0, (uint32_t)in_window, 0);
        advance(2);
        CHECK(nm_screen_focus() == global_task(11), "settled status moved focus");

        /* Long hold: the device repeats on its own schedule. */
        joystick(JOY_UP);
        uint32_t pressed = clock_ms;
        advance(62);
        uint32_t held = clock_ms - pressed;
        joystick(JOY_CENTER);
        advance(20);
        int moves = expected_hold_moves(held);
        printf("[joystick hold] held=%ums expected moves=%d\n", held, moves);
        reference_walk(global_task(11), global_task(11 - moves), 5U);
        CHECK(nm_screen_focus() == global_task(11 - moves), "hold focus=%llu want %llu",
              (unsigned long long)nm_screen_focus(), (unsigned long long)global_task(11 - moves));
        assert_mirror_matches_firmware("joystick long hold up");

        /* Waiting task 1009: open with RIGHT, scroll with a held DOWN, back with LEFT.
         * Leaving the detail marks the attention read, as on the device. */
        int waiting = global_index(1009U), here = global_index(nm_screen_focus());
        uint64_t from = nm_screen_focus();
        while(here < waiting) { tap(JOY_DOWN); ++here; }
        while(here > waiting) { tap(JOY_UP); --here; }
        reference_walk(from, 1009U, 5U);
        CHECK(nm_screen_focus() == 1009U, "walk to 1009 focus=%llu", (unsigned long long)nm_screen_focus());
        assert_mirror_matches_firmware("joystick walk to waiting task");
        CHECK(nm_screen_unread_attention(1009U) == 1, "1009 should be unread");
        tap(JOY_RIGHT);
        advance(40);
        CHECK(nm_screen_detail() == 1, "RIGHT opens detail");
        int32_t top = nm_screen_detail_scroll_y();
        joystick(JOY_DOWN);
        advance(50);
        joystick(JOY_CENTER);
        advance(10);
        int32_t scrolled = nm_screen_detail_scroll_y();
        advance(30);
        printf("[joystick detail] scroll top=%d after hold=%d settled=%d\n", top, scrolled, nm_screen_detail_scroll_y());
        CHECK(scrolled > top, "detail hold did not scroll (%d -> %d)", top, scrolled);
        CHECK(nm_screen_detail_scroll_y() == scrolled, "detail kept scrolling after release");
        tap(JOY_LEFT);
        advance(40);
        CHECK(nm_screen_detail() == 0, "LEFT closes detail");
        CHECK(nm_screen_unread_attention(1009U) == 0, "1009 still unread after viewing");
        advance(50);
    }

    /* 7. DETAIL page follow opens the reported task. */
    nm_screen_workspace(ids, 16);
    before = nm_screen_focus();
    nm_screen_follow(1, 0, ids[2]);
    advance(30);
    reference_walk(before, ids[2], 5U);
    CHECK(nm_screen_detail() == 1 && nm_screen_focus() == ids[2], "detail follow page=%d focus=%llu",
          nm_screen_page(), (unsigned long long)nm_screen_focus());
    printf("[detail follow] page=%d focus=%llu\n", nm_screen_page(), (unsigned long long)nm_screen_focus());
    nm_screen_follow(0, 0, ids[2]);
    advance(30);
    CHECK(nm_screen_detail() == 0, "back to list");

    /* 8. Reset back to the disconnected JSON simulator path. */
    nm_screen_task_state_reset();
    CHECK(nm_screen_pool_mode() == 0, "reset");
    CHECK(nm_screen_snapshot("{\"sequence\":9,\"cards\":[{\"taskID\":42,\"state\":1,\"title\":\"A\"},"
                             "{\"taskID\":41,\"state\":1,\"title\":\"B\"}]}") == 1, "json");
    advance(10);
    uint32_t json_count = nm_screen_workspace(ids, 16);
    CHECK(json_count == 2 && ids[0] == 42 && ids[1] == 41, "json order count=%u", json_count);
    printf("[json fallback] workspace 42 41 ok\n");
    CHECK(drain_sound_cues() == 0, "first json snapshot queued sound cues");

    /* Builtin PCM is the firmware's own asset data; only the cues it ships have it. */
    uint32_t pcm_count = 0;
    const int16_t *pcm = nm_screen_builtin_sound_samples(SV_FEEDBACK_TASK_STATE_CHANGE, &pcm_count);
    CHECK(pcm && pcm_count > 0, "builtin task-state pcm missing (%u)", pcm_count);
    CHECK(nm_screen_builtin_sound_samples(SV_FEEDBACK_ATTENTION, &pcm_count) == NULL,
          "attention must come from uploaded assets, not builtin pcm");

    sv_task_pool_deinit(&firmware_pool);
    printf("mirror_pipeline_test: PASS\n");
    return 0;
}
