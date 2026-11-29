/* voice_level.c regression: the mirror's mic level must equal the firmware's
 * slashvibe_mic_control_audio_level() for the same 32 kHz PCM.
 * Built standalone (bridge.m symbols stubbed) by run_voice_level_test.sh. */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int nm_screen_voice_pcm_at(const int16_t *samples, uint32_t count, uint32_t sample_rate, uint64_t now_ms);
float nm_screen_voice_level_at(uint64_t now_ms);
int nm_screen_voice_level_tick_at(uint64_t now_ms);
void nm_screen_voice_pcm_reset(void);

/* bridge.m stubs */
static float fed_level = -1.0f;
static int stub_pool_mode = 1;
static int stub_phase = 2;
void nm_screen_voice_level(float level01) { fed_level = level01; }
int nm_screen_pool_mode(void) { return stub_pool_mode; }
int nm_screen_voice_phase(void) { return stub_phase; }

static int failures;
#define CHECK(cond, ...) do { if(!(cond)) { ++failures; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while(0)

/* Firmware reference, transcribed from slashvibe_mic_control_runtime.c
 * (I2S task window update + slashvibe_mic_control_audio_level). */
enum { FW_WINDOW = 1024u, FW_FRAME = 160u };
static int16_t fw_window[FW_WINDOW];
static uint64_t fw_sum, fw_snapshot;
static size_t fw_next;
static void fw_frame(const int16_t *samples, int discontinuity)
{
    if(discontinuity) { memset(fw_window, 0, sizeof(fw_window)); fw_sum = 0u; fw_next = 0u; }
    for(size_t i = 0u; i < FW_FRAME; ++i) {
        const int32_t old = fw_window[fw_next];
        const int32_t sample = samples[i];
        fw_sum -= (uint64_t)(old * old);
        fw_sum += (uint64_t)(sample * sample);
        fw_window[fw_next] = (int16_t)sample;
        fw_next = (fw_next + 1u) % FW_WINDOW;
    }
    fw_snapshot = fw_sum;
}
static float fw_level(void)
{
    if(fw_snapshot == 0u) return 0.0f;
    const float mean_square = (float)fw_snapshot / (FW_WINDOW * 32768.0f * 32768.0f);
    const float level = (10.0f * log10f(mean_square) + 60.0f) / 42.0f;
    return level < 0.0f ? 0.0f : level > 1.0f ? 1.0f : level;
}

static void sine_frame(int16_t *out, uint32_t frame_index, double amplitude, double hz)
{
    for(uint32_t i = 0; i < FW_FRAME; ++i) {
        const double t = (double)(frame_index * FW_FRAME + i) / 32000.0;
        out[i] = (int16_t)lrint(amplitude * 32767.0 * sin(2.0 * M_PI * hz * t));
    }
}

/* Feeds `frames` 5 ms frames to both implementations; returns last mirror level. */
static float feed_sine(uint64_t *now, double amplitude, double hz, uint32_t frames, int first_discontinuity)
{
    int16_t frame[FW_FRAME];
    float level = 0.0f;
    for(uint32_t f = 0; f < frames; ++f) {
        sine_frame(frame, f, amplitude, hz);
        fw_frame(frame, first_discontinuity && f == 0);
        CHECK(nm_screen_voice_pcm_at(frame, FW_FRAME, 32000u, *now) == 1, "pcm rejected");
        level = nm_screen_voice_level_at(*now);
        CHECK(level == fw_level(), "frame %u amp %.4f: mirror %.7f != firmware %.7f", f, amplitude, level, fw_level());
        *now += 5u;
    }
    return level;
}

static void expect_near(const char *name, float got, double expected)
{
    CHECK(fabs(got - expected) < 2e-3, "%s: level %.5f, analytic %.5f", name, got, expected);
    printf("  %-28s level=%.5f analytic=%.5f\n", name, got, expected);
}

static double analytic_sine_level(double amplitude)
{
    /* RMS of a full-cycle sine = A/sqrt(2); level = (20log10(rms)+60)/42. */
    const double db = 20.0 * log10(amplitude / sqrt(2.0));
    const double level = (db + 60.0) / 42.0;
    return level < 0 ? 0 : level > 1 ? 1 : level;
}

int main(void)
{
    uint64_t now = 1000u;
    int16_t silence[FW_FRAME] = {0};

    printf("voice_level: firmware 0.3.186 mic level vs mirror\n");
    /* Silence */
    nm_screen_voice_pcm_reset();
    for(int f = 0; f < 10; ++f) { CHECK(nm_screen_voice_pcm_at(silence, FW_FRAME, 32000u, now) == 1, "silence rejected"); now += 5u; }
    expect_near("silence", nm_screen_voice_level_at(now - 5u), 0.0);

    /* 1 kHz sine: 32 samples/cycle -> the 1024 window holds 32 whole cycles. */
    const double amplitudes[] = {1.0, 0.5, 0.1, 0.03, 0.01, 0.003, 0.001};
    for(size_t i = 0; i < sizeof(amplitudes) / sizeof(amplitudes[0]); ++i) {
        nm_screen_voice_pcm_reset();
        now += 1000u;
        char name[64];
        snprintf(name, sizeof(name), "sine 1kHz amp %.3f", amplitudes[i]);
        const float level = feed_sine(&now, amplitudes[i], 1000.0, 20u, 1);
        expect_near(name, level, analytic_sine_level(amplitudes[i]));
    }

    /* Window warm-up after a discontinuity: device zeroes the window, so the
     * first 6 frames (< 1024 samples) read lower; frame-exact vs firmware. */
    nm_screen_voice_pcm_reset();
    now += 1000u;
    (void)feed_sine(&now, 0.1, 440.0, 3u, 1);

    /* Staleness: firmware returns 0 once the snapshot is >= 100 ms old. */
    nm_screen_voice_pcm_reset();
    now += 1000u;
    (void)feed_sine(&now, 0.1, 1000.0, 20u, 1);
    const uint64_t last = now - 5u;
    CHECK(nm_screen_voice_level_at(last + 99u) > 0.8f, "level must still be fresh at 99 ms");
    CHECK(nm_screen_voice_level_at(last + 100u) == 0.0f, "level must be stale at 100 ms");
    printf("  stale after 100 ms           ok\n");

    /* After a >= 100 ms gap the window restarts (treated as a new capture). */
    now = last + 500u;
    int16_t frame[FW_FRAME];
    sine_frame(frame, 0, 0.1, 1000.0);
    fw_frame(frame, 1);
    CHECK(nm_screen_voice_pcm_at(frame, FW_FRAME, 32000u, now) == 1, "pcm rejected");
    CHECK(nm_screen_voice_level_at(now) == fw_level(), "restart after gap: %.6f vs %.6f", nm_screen_voice_level_at(now), fw_level());
    printf("  window restart after gap     ok (%.5f)\n", nm_screen_voice_level_at(now));

    /* Only the device's 32 kHz mono S16 stream is accepted. */
    CHECK(nm_screen_voice_pcm_at(frame, FW_FRAME, 16000u, now) == 0, "16 kHz must be rejected");
    CHECK(nm_screen_voice_pcm_at(NULL, FW_FRAME, 32000u, now) == 0, "NULL must be rejected");
    CHECK(nm_screen_voice_pcm_at(frame, 0u, 32000u, now) == 0, "empty must be rejected");

    /* UI tick gating: pool mode + LISTENING/RECORDING feed the level; else 0. */
    const float expected = nm_screen_voice_level_at(now);
    stub_pool_mode = 1; stub_phase = 2;
    CHECK(nm_screen_voice_level_tick_at(now) == 1 && fed_level == expected, "RECORDING tick feeds level");
    stub_phase = 1;
    CHECK(nm_screen_voice_level_tick_at(now) == 1 && fed_level == expected, "LISTENING tick feeds level");
    stub_phase = 3;
    CHECK(nm_screen_voice_level_tick_at(now) == 1 && fed_level == 0.0f, "TRANSCRIBING tick feeds 0");
    stub_phase = -1;
    CHECK(nm_screen_voice_level_tick_at(now) == 1 && fed_level == 0.0f, "no overlay feeds 0");
    stub_phase = 2; stub_pool_mode = 0;
    CHECK(nm_screen_voice_level_tick_at(now) == 1 && fed_level == 0.0f, "JSON simulator mode feeds 0");
    stub_pool_mode = 1;
    CHECK(nm_screen_voice_level_tick_at(now + 100u) == 0 && fed_level == 0.0f, "stale tick feeds 0 and stops");
    printf("  tick gating                  ok\n");

    if(failures) { printf("voice_level_test: %d FAILED\n", failures); return 1; }
    printf("voice_level_test: PASS\n");
    return 0;
}
