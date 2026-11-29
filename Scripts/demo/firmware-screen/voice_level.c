/* Mirror beam amplitude from the device-mic PCM the Host captures (USB audio).
 *
 * Firmware 0.3.186 (SlashVibe_Screen 55e68b59) never uses Host data for the
 * recording beam amplitude: sv_app_voice_overlay_t has no level field
 * (apps/dashboard/components/slashvibe_dashboard_core/include/slashvibe_app_state.h),
 * and an AUDIO_WAVEFORM snapshot keeps the previous projection instead of
 * committing its bars (components/sv_hostlink_tasks/src/snapshot_store.c,
 * sv_snapshot_store_commit_projection). The amplitude comes from the local mic:
 *
 *   components/sv_mic/src/device/slashvibe_mic_control_runtime.c
 *     i2s_task, per 160-sample 32 kHz mono S16 frame (5 ms, the same samples
 *     components/sv_mic/src/audio/uac_pcm_reader.c sv_uac_pcm_read copies
 *     unchanged into the USB audio requests):
 *       sliding window of the last 1024 samples, running sum of squares,
 *       window zeroed on a capture discontinuity, snapshot + timestamp after
 *       every frame.
 *     slashvibe_mic_control_audio_level():
 *       0 if the snapshot is >= 100 ms old (or epoch/generation changed);
 *       mean_square = sum / (1024 * 32768^2);
 *       level = (10*log10(mean_square) + 60) / 42, clamped to [0, 1]
 *       (-60 dBFS -> 0, -18 dBFS -> 1). No extra smoothing here.
 *   apps/dashboard/app.c update_page, run by the 15 ms LVGL timer
 *   components/sv_ui_runtime/src/runtime/slashvibe_ui_runtime.c
 *   ui_tick_timer_cb:
 *       slashvibe_voice_aurora_runtime_set_audio_level(sv_mic_audio_level());
 *   apps/dashboard/widgets/slashvibe_voice_aurora_runtime.c: level ignored
 *       unless the overlay is LISTENING/RECORDING; 33 ms slots ->
 *       voice_beam_tick(level, dt), which owns attack/release (shared beam
 *       model).
 *
 * In the mirror the bridge already calls set_audio_level(voice_level) from
 * nm_screen_frame() and ticks the beam; this file reproduces only the mic-level
 * stage and feeds it through nm_screen_voice_level().
 *
 * Threading: nm_screen_voice_pcm*() may run on any single producer thread;
 * nm_screen_voice_level_tick() must run on the thread that drives
 * nm_screen_frame() (MainActor), like every other nm_screen_* call. */
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

enum {
    VOICE_LEVEL_SAMPLE_RATE = 32000U,   /* SLASHVIBE_MIC_AUDIO_SAMPLE_RATE_HZ */
    VOICE_LEVEL_WINDOW = 1024U,         /* MIC_LEVEL_WINDOW_SAMPLES */
    VOICE_LEVEL_STALE_MS = 100U,
    VOICE_PHASE_LISTENING = 1,          /* SV_APP_VOICE_LISTENING */
    VOICE_PHASE_RECORDING = 2,          /* SV_APP_VOICE_RECORDING */
};

/* Exported by bridge.m (main-thread state). */
void nm_screen_voice_level(float level01);
int nm_screen_pool_mode(void);
int nm_screen_voice_phase(void);

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int16_t window[VOICE_LEVEL_WINDOW];
static uint64_t window_sum;
static uint32_t window_next;
static uint64_t snapshot_sum;
static uint64_t measured_ms;
static int has_measurement;

static uint64_t monotonic_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000U + (uint64_t)ts.tv_nsec / 1000000U;
}

static float level_from_sum(uint64_t sum)
{
    /* Same float expression as slashvibe_mic_control_audio_level(). */
    if(sum == 0U) return 0.0f;
    const float mean_square = (float)sum /
        (VOICE_LEVEL_WINDOW * 32768.0f * 32768.0f);
    const float level = (10.0f * log10f(mean_square) + 60.0f) / 42.0f;
    return level < 0.0f ? 0.0f : level > 1.0f ? 1.0f : level;
}

void nm_screen_voice_pcm_reset(void)
{
    pthread_mutex_lock(&lock);
    memset(window, 0, sizeof(window));
    window_sum = 0U;
    window_next = 0U;
    snapshot_sum = 0U;
    measured_ms = 0U;
    has_measurement = 0;
    pthread_mutex_unlock(&lock);
}

/* Returns 1 accepted, 0 rejected (not the device's 32 kHz mono S16 stream). */
int nm_screen_voice_pcm_at(const int16_t *samples, uint32_t count,
                           uint32_t sample_rate, uint64_t now_ms)
{
    if(!samples || count == 0U || sample_rate != VOICE_LEVEL_SAMPLE_RATE) return 0;
    pthread_mutex_lock(&lock);
    /* The device zeroes the window on a capture discontinuity. The Host cannot
     * see device-side discontinuities; a gap long enough to make the device
     * level stale is treated as one (new capture / new stream). */
    if(has_measurement && now_ms - measured_ms >= VOICE_LEVEL_STALE_MS) {
        memset(window, 0, sizeof(window));
        window_sum = 0U;
        window_next = 0U;
    }
    for(uint32_t i = 0U; i < count; ++i) {
        const int32_t old = window[window_next];
        const int32_t sample = samples[i];
        window_sum -= (uint64_t)(old * old);
        window_sum += (uint64_t)(sample * sample);
        window[window_next] = (int16_t)sample;
        window_next = (window_next + 1U) % VOICE_LEVEL_WINDOW;
    }
    snapshot_sum = window_sum;
    measured_ms = now_ms;
    has_measurement = 1;
    pthread_mutex_unlock(&lock);
    return 1;
}

int nm_screen_voice_pcm(const int16_t *samples, uint32_t count, uint32_t sample_rate)
{
    return nm_screen_voice_pcm_at(samples, count, sample_rate, monotonic_ms());
}

/* slashvibe_mic_control_audio_level() at now_ms. */
float nm_screen_voice_level_at(uint64_t now_ms)
{
    pthread_mutex_lock(&lock);
    const int fresh = has_measurement && now_ms - measured_ms < VOICE_LEVEL_STALE_MS;
    const uint64_t sum = snapshot_sum;
    pthread_mutex_unlock(&lock);
    return fresh ? level_from_sum(sum) : 0.0f;
}

int nm_screen_voice_level_fresh_at(uint64_t now_ms)
{
    pthread_mutex_lock(&lock);
    const int fresh = has_measurement && now_ms - measured_ms < VOICE_LEVEL_STALE_MS;
    pthread_mutex_unlock(&lock);
    return fresh;
}

/* The device's UI-tick step: hand the current mic level to the beam.
 * Only in pool (device-mirror) mode with the overlay LISTENING/RECORDING;
 * otherwise feeds 0 so no stale amplitude survives into the next overlay.
 * Returns 1 while PCM is fresh (caller keeps ticking), 0 once stale. */
int nm_screen_voice_level_tick_at(uint64_t now_ms)
{
    const int phase = nm_screen_voice_phase();
    const int active = nm_screen_pool_mode() == 1 &&
        (phase == VOICE_PHASE_LISTENING || phase == VOICE_PHASE_RECORDING);
    nm_screen_voice_level(active ? nm_screen_voice_level_at(now_ms) : 0.0f);
    return nm_screen_voice_level_fresh_at(now_ms);
}

int nm_screen_voice_level_tick(void)
{
    return nm_screen_voice_level_tick_at(monotonic_ms());
}
