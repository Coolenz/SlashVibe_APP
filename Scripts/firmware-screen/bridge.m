#import <Foundation/Foundation.h>
#include "lvgl.h"
#include "slashvibe_dashboard_lvgl.h"
#include "slashvibe_dashboard_lvgl_inspection.h"
#include "slashvibe_dashboard_action.h"
#include "slashvibe_dashboard_core_presenter.h"
#include "slashvibe_dashboard_scroll_policy.h"
#include "slashvibe_task_attention.h"
#include "markdown_fonts.h"
#include "slashvibe_dashboard_lvgl_adapter.h"
#include "slashvibe_voice_aurora_runtime.h"
#include "slashvibe_dashboard_host_provider.h"
#include "slashvibe_feedback_service.h"
#include "slashvibe_feedback_runtime.h"
#include "slashvibe_task_feedback.h"
#include "slashvibe_builtin_sounds.h"
#include "sv_sound_feedback.h"
#include "slashvibe_hostlink_focus_shift.h"
#include "slashvibe_hostlink_protocol.h"
#include "sv_hostlink_receiver.h"
#include "sv_hostlink_task_receiver.h"
#include "slashvibe_joystick_mapping.h"
/* Device joystick hold scheduler and physical->logical key mapping, compiled
 * verbatim from the firmware's apps/dashboard/input/ (not part of the simulator
 * source list). */
#include "slashvibe_dashboard_joystick_hold.c"
#include "slashvibe_dashboard_input.c"

static sv_dashboard_lvgl_adapter_t adapter;
static sv_dashboard_state_t state;
static sv_dashboard_render_state_t presentation;
static sv_dashboard_lvgl_t *renderer;
static uint32_t now;
static uint32_t pixels[800 * 480];
static uint32_t draw_buffer[800 * 480];
static bool dirty;
static NSDictionary *snapshot_root;
static sv_host_task_t *catalog_tasks;
static uint64_t catalog_versions[SLASHVIBE_TASK_CATALOG_CAPACITY];
static NSUInteger catalog_count;
static uint64_t attention_sequence;
static slashvibe_prompt_history_t histories[SLASHVIBE_APP_MAX_TASKS];
static slashvibe_working_items_t working[SLASHVIBE_APP_MAX_TASKS];
static int held_direction;
static uint32_t held_since, held_last, repeat_count;
static bool held_scrolling;
/* Device mirror ("pool mode"): the device's own HostLink receiver owns the
 * task pool, the RX projection buffers and the snapshot transaction. The
 * snapshot transactions the device ACKed run through that receiver's channel
 * and the Dashboard host provider; local focus moves resolve through the
 * receiver's store like apps/dashboard/pages/large_dashboard.c apply_action(). */
static bool pool_mode;
static bool pipeline_ready;
static const sv_hostlink_receiver_t *mirror_receiver;
static const sv_hostlink_task_store_ops_t *mirror_store;
static sv_dashboard_host_provider_t *host_provider;
static uint32_t last_host_sync_ms;
static slashvibe_snapshot_mode_t last_snapshot_mode = SLASHVIBE_SNAPSHOT_MODE_UNKNOWN;
static sv_app_voice_overlay_t json_voice;
static float voice_level;
enum { MIRROR_LOCK_TIMEOUT_MS = 50U, MIRROR_HOST_SYNC_INTERVAL_MS = 250U };
/* Mirror stand-in for the firmware player boundary (components/sv_sound_feedback/
 * src/feedback_player.c sv_sound_feedback_request): the dashboard feedback runtime
 * hands cues here and DeviceWindowSound drains them through nm_screen_poll_sound_cue();
 * playback stays a Mac-side concern. The mirror keeps no OTA / PTT suppression state. */
#define MIRROR_SOUND_CUE_CAPACITY 8U
static sv_feedback_cue_t sound_cues[MIRROR_SOUND_CUE_CAPACITY];
static uint8_t sound_cue_head, sound_cue_count;
sv_sound_feedback_result_t sv_sound_feedback_request(sv_feedback_cue_t cue) {
    if(sound_cue_count>=MIRROR_SOUND_CUE_CAPACITY) return SV_SOUND_FEEDBACK_BUSY;
    sound_cues[(sound_cue_head+sound_cue_count)%MIRROR_SOUND_CUE_CAPACITY]=cue;
    ++sound_cue_count;
    return SV_SOUND_FEEDBACK_QUEUED;
}
sv_feedback_suppression_t sv_sound_feedback_suppression_read(void) {
    sv_feedback_suppression_t suppression={0};
    return suppression;
}
/* The device controller owns the feedback service beside the dashboard state
 * (apps/dashboard/model/slashvibe_dashboard_controller.c sv_dashboard_controller_init);
 * the mirror only needs that service, so the struct is carried whole. */
static sv_dashboard_controller_t mirror_feedback_controller;
/* Device input replay. The mirror's clock in pool mode is the device-equivalent
 * UI tick clock: it trails the Host frame clock by MIRROR_INPUT_LAG_MS so a
 * joystick release that is still in flight never lets a held repeat overshoot.
 * Joystick report times (device clock) are mapped onto it with the smallest
 * observed delivery offset, so hold durations follow the device, not USB jitter. */
enum {
    MIRROR_UI_TICK_MS = 15U,          /* slashvibe_ui_runtime.c ui_tick_timer_cb period */
    MIRROR_INPUT_LAG_MS = 120U,
    MIRROR_FOLLOW_QUIET_MS = 600U,    /* status polled after input may predate it */
    MIRROR_ADVANCE_MAX_STEPS = 400U,
};
static bool device_clock_valid;
static uint32_t device_clock_ms;
static sv_dashboard_joystick_hold_t joystick_hold;
static uint32_t joystick_sample_key;
static sv_joystick_mapping_t joystick_mapping;
static bool joystick_seen;
static uint32_t joystick_last_ms;
static bool joystick_offset_valid;
static int32_t joystick_offset;
static uint32_t joystick_epoch;
static void device_stop_joystick_hold(void);
int nm_screen_snapshot(const char *json);
static void apply_snapshot(void);
static bool pool_apply_action(const sv_dashboard_action_t *action);
static bool mirror_sync_host_cards(bool force);
static uint32_t clock_tick(void) { return now; }
static void present(void) {
    sv_dashboard_core_present(&state, &presentation);
    sv_dashboard_lvgl_render(renderer, &presentation, now);
    slashvibe_voice_aurora_runtime_present(&presentation, now);
}
static void reduce(sv_dashboard_action_t action) {
    if(pool_mode) { (void)pool_apply_action(&action); return; }
    sv_dashboard_reduce(&state, &action);
    if(state.pending_focus_task_id && snapshot_root) apply_snapshot();
    present();
}
static void move_focus(int direction) {
    uint64_t target=sv_dashboard_state_neighbor_task(&state,direction);
    if(!target) return;
    uint8_t index=sv_dashboard_state_task_index(&state,target);
    bool edge=direction<0?index==0:index+1>=state.workspace.count;
    if(index!=UINT8_MAX && !edge) reduce(sv_dashboard_action_focus_set(index));
    else reduce((sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_FOCUS_GLOBAL_TARGET,.value.focus_task_id=target});
}
static void handle_input(sv_dashboard_local_input_t input, void *context) {
    (void)context;
    sv_dashboard_action_t activity = {.kind=SV_DASHBOARD_ACTION_USER_ACTIVITY, .value.now_ms=now};
    sv_dashboard_reduce(&state, &activity);
    if(input == SV_DASHBOARD_LOCAL_INPUT_BACK) {
        reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_BACK)); return;
    }
    if(state.page == SV_DASHBOARD_CORE_PAGE_DETAIL) {
        sv_detail_interaction_bounds_t bounds = {0};
        if(!sv_dashboard_lvgl_detail_bounds(renderer, &bounds)) return;
        sv_detail_input_t detail;
        switch(input) {
            case SV_DASHBOARD_LOCAL_INPUT_SCROLL_UP: detail=SV_DETAIL_INPUT_UP; break;
            case SV_DASHBOARD_LOCAL_INPUT_SCROLL_DOWN: detail=SV_DETAIL_INPUT_DOWN; break;
            case SV_DASHBOARD_LOCAL_INPUT_ACTIVATE: detail=SV_DETAIL_INPUT_ENTER; break;
            case SV_DASHBOARD_LOCAL_INPUT_DETAIL_RIGHT: detail=SV_DETAIL_INPUT_RIGHT; break;
            default: return;
        }
        reduce(sv_dashboard_action_detail_input(detail, bounds)); return;
    }
    switch(input) {
        case SV_DASHBOARD_LOCAL_INPUT_FOCUS_PREV:
            move_focus(-1);
            break;
        case SV_DASHBOARD_LOCAL_INPUT_FOCUS_NEXT:
            if(state.token_expanded) reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_TOKEN_COLLAPSE));
            else move_focus(1);
            break;
        case SV_DASHBOARD_LOCAL_INPUT_OPEN_DETAIL:
            reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_OPEN_DETAIL)); break;
        default: break;
    }
}
static void flush(lv_display_t *display, const lv_area_t *area, uint8_t *buffer) {
    for(int y=area->y1; y<=area->y2; ++y) {
        memcpy(&pixels[y*800+area->x1], buffer, (area->x2-area->x1+1)*4);
        buffer += (area->x2-area->x1+1)*4;
    }
    dirty=true;
    lv_display_flush_ready(display);
}
int nm_screen_init(void) {
    if(renderer) return 1;
    lv_init();
    lv_tick_set_cb(clock_tick);
    lv_display_t *display=lv_display_create(800,480);
    lv_display_set_color_format(display,LV_COLOR_FORMAT_XRGB8888);
    lv_display_set_buffers(display,draw_buffer,NULL,sizeof(draw_buffer),LV_DISPLAY_RENDER_MODE_FULL);
    lv_display_set_flush_cb(display,flush);
    size_t size=sv_dashboard_lvgl_storage_size();
    void *storage=calloc(1,size);
    /* Same order as slashvibe_ui_runtime.c: the recording beam is created on
     * the screen before the dashboard, then prepared after it. */
    if(!slashvibe_voice_aurora_runtime_init(lv_screen_active())) return 0;
    slashvibe_voice_aurora_runtime_set_motion_enabled(true);
    sv_dashboard_lvgl_adapter_config_t config={
        .parent=lv_screen_active(), .renderer_storage=storage,
        .renderer_storage_size=size, .input_cb=handle_input,
    };
    if(!storage || !sv_dashboard_lvgl_adapter_init(&adapter,&config)) return 0;
    renderer=adapter.renderer;
    sv_dashboard_state_init(&state,SV_APP_CONNECTION_NO_AGENT);
    sv_joystick_mapping_init(&joystick_mapping);
    sv_feedback_service_init(&mirror_feedback_controller.feedback);
    present();
    slashvibe_voice_aurora_runtime_prepare(now);
    return 1;
}
static void mirror_advance(uint32_t target);
const void *nm_screen_frame(uint32_t time) {
    if(pool_mode) {
        /* Device UI ticks (Host sync, TICK, joystick hold) run on the lagged
         * device clock; LVGL and the beam sample that same clock afterwards. */
        mirror_advance(time-MIRROR_INPUT_LAG_MS);
        sv_feedback_runtime_process(&mirror_feedback_controller.feedback);
        slashvibe_voice_aurora_runtime_set_audio_level(voice_level);
        slashvibe_voice_aurora_runtime_tick(now);
        sv_dashboard_lvgl_tick(renderer,now);
        lv_timer_handler();
        if(!dirty) return NULL;
        dirty=false;
        return pixels;
    }
    now=time;
    if(held_direction) {
        if(state.page == SV_DASHBOARD_CORE_PAGE_DETAIL) {
            if(now-held_since >= SV_DASHBOARD_DETAIL_SCROLL_HOLD_DELAY_MS) {
                sv_detail_interaction_bounds_t bounds={0};
                if(sv_dashboard_lvgl_detail_bounds(renderer,&bounds)) {
                    uint32_t elapsed=MIN(now-held_last,SV_DASHBOARD_DETAIL_SCROLL_MAX_FRAME_MS);
                    reduce(sv_dashboard_action_detail_scroll(held_direction*(int32_t)(elapsed*SV_DASHBOARD_DETAIL_SCROLL_HOLD_SPEED_PX_PER_SEC/1000),bounds));
                }
                held_scrolling=true;
                held_last=now;
            }
        } else if(now-held_since >= SV_DASHBOARD_NAV_HOLD_DELAY_MS) {
            uint32_t interval=repeat_count>=SV_DASHBOARD_NAV_HOLD_FAST_AFTER?SV_DASHBOARD_NAV_HOLD_FAST_REPEAT_MS:repeat_count>=SV_DASHBOARD_NAV_HOLD_ACCELERATE_AFTER?SV_DASHBOARD_NAV_HOLD_ACCELERATED_REPEAT_MS:SV_DASHBOARD_NAV_HOLD_REPEAT_MS;
            if(now-held_last >= interval) {
                sv_dashboard_lvgl_handle_key(renderer,held_direction>0?LV_KEY_DOWN:LV_KEY_UP);
                held_last=now; ++repeat_count;
            }
        }
    }
    sv_dashboard_action_t tick={.kind=SV_DASHBOARD_ACTION_TICK,.value.now_ms=now};
    slashvibe_voice_aurora_runtime_set_audio_level(voice_level);
    if(sv_dashboard_reduce(&state,&tick)) { if(state.pending_focus_task_id && snapshot_root) apply_snapshot(); present(); }
    sv_feedback_runtime_process(&mirror_feedback_controller.feedback);
    slashvibe_voice_aurora_runtime_tick(now);
    sv_dashboard_lvgl_tick(renderer,now);
    lv_timer_handler();
    if(!dirty) return NULL;
    dirty=false;
    return pixels;
}
void nm_screen_key(uint32_t key) { sv_dashboard_lvgl_handle_key(renderer,key); }
void nm_screen_hold(int direction) {
    if(direction==held_direction) return;
    if(!direction && held_direction && !held_scrolling && state.page==SV_DASHBOARD_CORE_PAGE_DETAIL)
        sv_dashboard_lvgl_handle_key(renderer,held_direction>0?LV_KEY_DOWN:LV_KEY_UP);
    held_direction=direction; held_since=held_last=now; held_scrolling=false; repeat_count=0;
    if(direction && state.page!=SV_DASHBOARD_CORE_PAGE_DETAIL)
        sv_dashboard_lvgl_handle_key(renderer,direction>0?LV_KEY_DOWN:LV_KEY_UP);
}
uint64_t nm_screen_focus(void) { return state.focus_task_id; }
/* `nm_screen_task_state` is the device mirror's V6 snapshot transaction entry
 * point; this is the JSON snapshot path's per-card state query. */
int nm_screen_card_state(uint64_t task_id) {
    for(uint8_t i=0;i<presentation.workspace.count;i++) {
        if(presentation.workspace.tasks[i].task_id==task_id)
            return presentation.workspace.tasks[i].state;
    }
    return -1;
}

const char *nm_screen_inspection(void) {
    static char result[512];
    sv_dashboard_lvgl_inspection_t value={0};
    if(!sv_dashboard_lvgl_inspect(renderer,&value)) return NULL;
    snprintf(result,sizeof(result),"{\"selectionY\":%d,\"windowStart\":%u,\"focusIndex\":%u,\"scrollY\":%d}",
        value.selection_frame.y,value.window_start,value.focus_index,value.list_scroll_y);
    return result;
}

uint64_t nm_screen_window_anchor(void) { return state.workspace.count?state.workspace.tasks[0].task_id:0; }
int nm_screen_detail(void) { return state.page==SV_DASHBOARD_CORE_PAGE_DETAIL; }
void nm_screen_select(uint64_t id, int detail) {
    reduce(sv_dashboard_action_focus_window_target(id));
    if(detail && state.page!=SV_DASHBOARD_CORE_PAGE_DETAIL) reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_OPEN_DETAIL));
    if(!detail && state.page==SV_DASHBOARD_CORE_PAGE_DETAIL) reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_BACK));
}
static void copy_text(char *out, size_t capacity, id value) {
    if(![value isKindOfClass:NSString.class]) { out[0]=0; return; }
    const char *text=[value UTF8String];
    size_t length=MIN(strlen(text),capacity-1);
    while(length && (text[length]&0xc0)==0x80) --length;
    memcpy(out,text,length); out[length]=0;
}
static void copy_task(sv_host_task_t *task, NSDictionary *card, uint64_t sequence) {
            task->has_task=true;
            task->task_id=[card[@"taskID"] unsignedLongLongValue];
            task->sequence=sequence;
            task->provider=[card[@"provider"] intValue];
            task->state=[card[@"state"] intValue];
            task->elapsed_seconds=[card[@"elapsedSeconds"] intValue];
            copy_text(task->title,sizeof(task->title),card[@"title"]);
            copy_text(task->progress_text,sizeof(task->progress_text),card[@"progressText"]);
            copy_text(task->prompt_text,sizeof(task->prompt_text),card[@"promptText"]);
            copy_text(task->reply_text,sizeof(task->reply_text),card[@"replyText"]);
            NSDictionary *interaction=card[@"interaction"];
            if([interaction isKindOfClass:NSDictionary.class]) {
                task->waiting.has_waiting=true;
                task->waiting.waiting_id=[interaction[@"waitingID"] unsignedLongLongValue];
                task->waiting.can_open_host_session=[interaction[@"kind"] isEqual:@"hostHandoff"];
                copy_text(task->waiting.question,sizeof(task->waiting.question),interaction[@"question"]);
                NSArray *options=interaction[@"options"];
                task->waiting.option_count=MIN(options.count,SV_HOST_MAX_WAITING_OPTIONS);
                for(NSUInteger j=0;j<task->waiting.option_count;j++) {
                    task->waiting.options[j].option_id=[options[j][@"id"] unsignedLongLongValue];
                    NSString *kind=options[j][@"kind"];
                    task->waiting.options[j].kind=[kind isEqual:@"other"]?SV_HOST_WAITING_OPTION_OTHER:[kind isEqual:@"navigationBack"]?SV_HOST_WAITING_OPTION_NAVIGATION_BACK:SV_HOST_WAITING_OPTION_NORMAL;
                    copy_text(task->waiting.options[j].label,sizeof(task->waiting.options[j].label),options[j][@"label"]);
                }
            }
}
static void apply_snapshot(void) {
        NSDictionary *root=snapshot_root;
        sv_app_workspace_t *workspace=calloc(1,sizeof(*workspace));
        if(!workspace) abort();
        NSArray *cards=root[@"cards"];
        sv_app_workspace_reset(workspace,cards.count?SV_APP_CONNECTION_READY:SV_APP_CONNECTION_NO_AGENT);
        workspace->sequence=[root[@"sequence"] unsignedLongLongValue];
        workspace->has_tasks=cards.count>0;
        workspace->count=MIN(cards.count,SLASHVIBE_APP_MAX_TASKS);
        NSUInteger start=0;
        uint64_t target=state.pending_focus_task_id?state.pending_focus_task_id:state.focus_task_id;
        NSUInteger targetIndex=NSNotFound, anchorIndex=NSNotFound, focusIndex=NSNotFound;
        uint64_t anchor=state.workspace.count?state.workspace.tasks[0].task_id:0;
        for(NSUInteger i=0;i<cards.count;i++) {
            uint64_t identifier=[cards[i][@"taskID"] unsignedLongLongValue];
            if(identifier==target) targetIndex=i;
            if(identifier==state.focus_task_id) focusIndex=i;
            if(identifier==anchor) anchorIndex=i;
        }
        NSUInteger maxStart=cards.count>SLASHVIBE_APP_MAX_TASKS?cards.count-SLASHVIBE_APP_MAX_TASKS:0;
        if(anchorIndex!=NSNotFound) start=MIN(anchorIndex,maxStart);
        if(targetIndex!=NSNotFound) {
            bool adjacent=focusIndex!=NSNotFound &&
                (targetIndex+1==focusIndex || focusIndex+1==targetIndex);
            if(state.pending_focus_task_id && adjacent && anchorIndex!=NSNotFound) {
                if(targetIndex>focusIndex && targetIndex+1>=start+workspace->count)
                    start=MIN(targetIndex+2-workspace->count,maxStart);
                else if(targetIndex<focusIndex && targetIndex<=start)
                    start=targetIndex>0?targetIndex-1:0;
            } else if(state.pending_focus_task_id || anchorIndex==NSNotFound) {
                start=MIN(targetIndex>2?targetIndex-2:0,maxStart);
            }
            if(targetIndex<start) start=targetIndex;
            else if(targetIndex>=start+workspace->count) start=targetIndex-workspace->count+1;
            workspace->selected_index=(uint8_t)(targetIndex-start);
        }
        workspace->voice_overlay=json_voice;
        workspace->task_catalog.count=MIN(cards.count,SLASHVIBE_TASK_CATALOG_CAPACITY);
        workspace->task_catalog.authority=1;
        workspace->task_catalog.epoch=1;
        for(NSUInteger i=0;i<workspace->task_catalog.count;i++) {
            workspace->task_catalog.entries[i].task_id=[cards[i][@"taskID"] unsignedLongLongValue];
            workspace->task_catalog.entries[i].state=[cards[i][@"state"] intValue];
            workspace->task_catalog.entries[i].attention_version=catalog_versions[i];
        }
        NSArray *metrics=root[@"metrics"];
        workspace->metric_count=MIN(metrics.count,SLASHVIBE_APP_MAX_METRICS);
        for(NSUInteger i=0;i<workspace->metric_count;i++) {
            NSDictionary *value=metrics[i]; sv_app_metric_t *metric=&workspace->metrics[i];
            metric->has_metric=true; metric->token_id=[value[@"tokenID"] unsignedLongLongValue];
            metric->provider=[value[@"provider"] intValue];
            int billing=[value[@"billingKind"] intValue];
            metric->billing_kind=billing==1?SV_APP_TOKEN_BILLING_SUBSCRIPTION:billing==2?SV_APP_TOKEN_BILLING_API_COST:billing==3?SV_APP_TOKEN_BILLING_TOKEN_USAGE:SV_APP_TOKEN_BILLING_UNKNOWN;
            int health=[value[@"health"] intValue];
            metric->health=[value[@"isStale"] boolValue]?SV_APP_TOKEN_HEALTH_STALE:health==1?SV_APP_TOKEN_HEALTH_SAFE:health==2?SV_APP_TOKEN_HEALTH_HOT:health==3?SV_APP_TOKEN_HEALTH_ERROR:SV_APP_TOKEN_HEALTH_UNKNOWN;
            metric->collapsed_milli=[value[@"collapsedValue"] doubleValue]*1000;
            metric->primary_milli=[value[@"expandedPrimaryValue"] doubleValue]*1000;
            metric->secondary_milli=[value[@"expandedSecondaryValue"] doubleValue]*1000;
            if(value[@"windowSeconds"]) {metric->window_seconds=[value[@"windowSeconds"] intValue]; metric->flags|=1U<<4;}
            if(value[@"resetAt"]) {metric->reset_at_ms=([value[@"resetAt"] doubleValue]+978307200)*1000; metric->flags|=1U<<3;}
            copy_text(metric->label,sizeof(metric->label),value[@"name"]);
            copy_text(metric->unit,sizeof(metric->unit),value[@"unit"]);
            copy_text(metric->source,sizeof(metric->source),value[@"dataSource"]);
        }
        memset(histories,0,sizeof(histories)); memset(working,0,sizeof(working));
        for(NSUInteger i=0;i<workspace->count;i++) {
            NSDictionary *card=cards[start+i]; sv_host_task_t *task=&workspace->tasks[i];
            *task=catalog_tasks[start+i];
            task->semantic_detail_lists=true;
            NSArray *prompts=card[@"promptHistory"];
            histories[i].count=MIN(prompts.count,SLASHVIBE_PROMPT_HISTORY_COUNT_MAX);
            for(NSUInteger j=0;j<histories[i].count;j++) copy_text(histories[i].messages[j],sizeof(histories[i].messages[j]),prompts[j]);
            task->prompt_history=&histories[i];
            NSArray *items=card[@"workingItems"];
            working[i].count=MIN(items.count,SLASHVIBE_WORKING_ITEM_COUNT_MAX);
            for(NSUInteger j=0;j<working[i].count;j++) {
                working[i].items[j].kind=[items[j][@"kind"] intValue];
                working[i].items[j].state=[items[j][@"state"] intValue];
                copy_text(working[i].items[j].text,sizeof(working[i].items[j].text),items[j][@"text"]);
            }
            task->working_items=&working[i];
            NSArray *contexts=card[@"detailContextItems"];
            task->detail_context_item_count=MIN(contexts.count,SV_HOST_DETAIL_CONTEXT_MAX);
            for(NSUInteger j=0;j<task->detail_context_item_count;j++) copy_text(task->detail_context_items[j],sizeof(task->detail_context_items[j]),contexts[j]);

        }
        sv_dashboard_action_t action=sv_dashboard_action_snapshot(workspace);
        sv_dashboard_feedback_observe(&mirror_feedback_controller,workspace);
        sv_dashboard_reduce(&state,&action);
        present();
        sv_detail_interaction_bounds_t bounds={0};
        int32_t delta=0;
        if(sv_dashboard_lvgl_detail_bounds(renderer,&bounds)) {
            sv_dashboard_action_t sync=sv_dashboard_lvgl_take_detail_history_rebase(renderer,&delta)
                ?sv_dashboard_action_detail_history_rebase(delta,bounds)
                :sv_dashboard_action_detail_bounds_changed(bounds);
            reduce(sync);
        }
        free(workspace);
}
int nm_screen_snapshot(const char *json) {
    @autoreleasepool {
        NSData *data=[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding];
        id root=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if(![root isKindOfClass:NSDictionary.class]) return 0;
        NSArray *cards=root[@"cards"];
        if(![cards isKindOfClass:NSArray.class] || cards.count>SLASHVIBE_TASK_CATALOG_CAPACITY) return 0;
        sv_host_task_t *incoming=calloc(MAX(cards.count,1),sizeof(*incoming));
        if(!incoming) return 0;
        uint64_t versions[SLASHVIBE_TASK_CATALOG_CAPACITY]={0};
        for(NSUInteger i=0;i<cards.count;i++) {
            copy_task(&incoming[i],cards[i],[root[@"sequence"] unsignedLongLongValue]);
            for(NSUInteger old=0;old<catalog_count;old++) {
                if(catalog_tasks[old].task_id==incoming[i].task_id &&
                   sv_host_task_attention_content_equal(&catalog_tasks[old],&incoming[i])) {
                    versions[i]=catalog_versions[old];
                    break;
                }
            }
            if(!versions[i]) versions[i]=++attention_sequence;
        }
        free(catalog_tasks);
        catalog_tasks=incoming;
        catalog_count=cards.count;
        memcpy(catalog_versions,versions,sizeof(versions));
        snapshot_root=root;
        if(!pool_mode) apply_snapshot();
        return 1;
    }
}

const char *nm_screen_intent(void) {
    static char result[512];
    static uint32_t consumed;
    sv_dashboard_detail_intent_t intent=state.detail_intent;
    if(!intent.sequence || intent.sequence==consumed) return NULL;
    consumed=intent.sequence;
    snprintf(result,sizeof(result),"{\"kind\":%d,\"optionKind\":%d,\"taskID\":%llu,\"snapshotSequence\":%llu,\"waitingID\":%llu,\"optionID\":%llu}",
        intent.kind,intent.option_kind,(unsigned long long)intent.task_id,(unsigned long long)intent.snapshot_sequence,(unsigned long long)intent.waiting_id,(unsigned long long)intent.option_id);
    return result;
}

/* ===================== Device mirror pipeline (pool mode) ===================== */

static bool mirror_pipeline_init(void) {
    if(pipeline_ready) return true;
    /* The device session binds sv_hostlink_task_receiver and runs its init once
     * (components/sv_hostlink/src/session/slashvibe_hostlink.c, slashvibe_hostlink_init):
     * SnapshotStore, task pool and the RX projection buffers belong to it. */
    mirror_receiver=&sv_hostlink_task_receiver;
    mirror_store=mirror_receiver->store;
    if(mirror_receiver->init) mirror_receiver->init();
    if(!mirror_store->pool_ready() || !mirror_store->buffers_ready()) return false;
    if(!host_provider) host_provider=calloc(1,sizeof(*host_provider));
    if(!host_provider) return false;
    const sv_app_workspace_t *initial=NULL;
    if(!sv_dashboard_host_provider_init(host_provider,&initial)) return false;
    last_host_sync_ms=0; last_snapshot_mode=SLASHVIBE_SNAPSHOT_MODE_UNKNOWN;
    pipeline_ready=true;
    return true;
}

/* Snapshot transaction version the device accepts
 * (USBSnapshotTransaction.version; sv_hostlink_snapshot_channel in
 * components/sv_hostlink/src/messages/snapshot/channel.c). */
enum { MIRROR_SNAPSHOT_TRANSACTION_VERSION = 6U };

/* Re-frame the transaction exactly as the Host fragmenter does
 * (USBSnapshotFragmenter.makeFrames: 16-byte fragment header) and run the device's
 * snapshot receive path: the bound receiver's channel reassembles the fragments,
 * verifies the envelope, publishes through the receiver's own publish (transaction
 * stage + commit) and then confirms or aborts, like receive_snapshot() in
 * components/sv_hostlink/src/session/slashvibe_hostlink.c. */
static int mirror_consume_payload(const uint8_t *payload, uint32_t length, uint64_t sequence) {
    if(!payload || payload[0]!=MIRROR_SNAPSHOT_TRANSACTION_VERSION ||
       length<SLASHVIBE_HOSTLINK_SNAPSHOT_PAYLOAD_MIN ||
       length>SLASHVIBE_HOSTLINK_SNAPSHOT_PAYLOAD_MAX || !mirror_pipeline_init()) return 0;
    const uint32_t chunk=SLASHVIBE_HOSTLINK_SNAPSHOT_FRAGMENT_DATA_MAX;
    const uint32_t count=(length+chunk-1)/chunk;
    uint8_t frame[SLASHVIBE_HOSTLINK_SNAPSHOT_FRAGMENT_HEADER_SIZE+SLASHVIBE_HOSTLINK_SNAPSHOT_FRAGMENT_DATA_MAX];
    slashvibe_hostlink_snapshot_result_t result=SLASHVIBE_HOSTLINK_SNAPSHOT_INCOMPLETE;
    bool committed=false;
    for(uint32_t index=0; index<count; ++index) {
        uint32_t offset=index*chunk, size=MIN(chunk,length-offset);
        slashvibe_hostlink_write_le64(frame,sequence);
        slashvibe_hostlink_write_le16(frame+8,(uint16_t)index);
        slashvibe_hostlink_write_le16(frame+10,(uint16_t)count);
        slashvibe_hostlink_write_le32(frame+12,length);
        memcpy(frame+SLASHVIBE_HOSTLINK_SNAPSHOT_FRAGMENT_HEADER_SIZE,payload+offset,size);
        sv_hostlink_receive_result_t received={0};
        result=mirror_receiver->channel->feed_hdlc(frame,
            (uint16_t)(SLASHVIBE_HOSTLINK_SNAPSHOT_FRAGMENT_HEADER_SIZE+size),now,
            MIRROR_LOCK_TIMEOUT_MS,mirror_receiver->publish,&received);
        committed=received.committed;
        if(index+1<count && result!=SLASHVIBE_HOSTLINK_SNAPSHOT_INCOMPLETE) break;
    }
    if(result==SLASHVIBE_HOSTLINK_SNAPSHOT_DUPLICATE_COMPLETE) return 1;
    return result==SLASHVIBE_HOSTLINK_SNAPSHOT_COMPLETE && committed;
}

/* large_dashboard_set_workspace(). */
static void mirror_set_workspace(const sv_app_workspace_t *workspace) {
    sv_dashboard_action_t action=sv_dashboard_action_snapshot(workspace);
    if(!pool_apply_action(&action)) return;
    sv_detail_interaction_bounds_t bounds={0};
    int32_t delta=0;
    if(sv_dashboard_lvgl_detail_bounds(renderer,&bounds)) {
        sv_dashboard_action_t sync=sv_dashboard_lvgl_take_detail_history_rebase(renderer,&delta)
            ?sv_dashboard_action_detail_history_rebase(delta,bounds)
            :sv_dashboard_action_detail_bounds_changed(bounds);
        (void)pool_apply_action(&sync);
    }
}

/* slashvibe_dashboard_app.c dashboard_app_apply_snapshot_mode() + large_dashboard_set_page(). */
static void mirror_set_page(sv_dashboard_core_page_t page, bool token) {
    sv_dashboard_action_t action=token?sv_dashboard_action_simple(SV_DASHBOARD_ACTION_TOKEN_EXPAND):sv_dashboard_action_set_page(page);
    (void)pool_apply_action(&action);
}
static void mirror_apply_snapshot_mode(slashvibe_snapshot_mode_t mode) {
    if(mode==last_snapshot_mode) return;
    slashvibe_snapshot_mode_t previous=last_snapshot_mode;
    last_snapshot_mode=mode;
    switch(mode) {
        case SLASHVIBE_SNAPSHOT_MODE_TOKEN_AUDIT: mirror_set_page(SV_DASHBOARD_CORE_PAGE_LIST,true); break;
        case SLASHVIBE_SNAPSHOT_MODE_AUDIO_WAVEFORM:
        case SLASHVIBE_SNAPSHOT_MODE_BOOTING:
        case SLASHVIBE_SNAPSHOT_MODE_ERROR:
        case SLASHVIBE_SNAPSHOT_MODE_FAULT:
        case SLASHVIBE_SNAPSHOT_MODE_RECOVERY: mirror_set_page(SV_DASHBOARD_CORE_PAGE_DETAIL,false); break;
        case SLASHVIBE_SNAPSHOT_MODE_TASK_BOARD:
            mirror_set_page(previous==SLASHVIBE_SNAPSHOT_MODE_AUDIO_WAVEFORM?SV_DASHBOARD_CORE_PAGE_DETAIL:SV_DASHBOARD_CORE_PAGE_LIST,false);
            break;
        default: break;
    }
}

/* dashboard_app_capture_host_cards() / dashboard_app_sync_host_cards(). */
typedef struct { bool refresh_due; bool captured; } mirror_capture_t;
static void mirror_capture_host_cards(slashvibe_hostlink_status_t status, const slashvibe_cards_state_t *cards, void *context) {
    mirror_capture_t *capture=context;
    const slashvibe_voice_overlay_state_t *previous=&host_provider->cards.voice_overlay;
    const bool present_now=status!=SLASHVIBE_HOSTLINK_DISCONNECTED && cards && cards->voice_overlay.present;
    const bool voice_changed=present_now!=previous->present || (present_now && cards->voice_overlay.phase!=previous->phase);
    if(!capture->refresh_due && !voice_changed) return;
    sv_dashboard_host_provider_capture(status,cards,host_provider);
    capture->captured=true;
}
static bool mirror_sync_host_cards(bool force) {
    if(!pipeline_ready) return false;
    mirror_capture_t capture={.refresh_due=force || last_host_sync_ms==0 || now-last_host_sync_ms>=MIRROR_HOST_SYNC_INTERVAL_MS};
    if(!mirror_store->try_read(mirror_capture_host_cards,&capture) || !capture.captured) return false;
    last_host_sync_ms=now;
    const sv_app_workspace_t *workspace=NULL;
    if(sv_dashboard_host_provider_apply_capture(host_provider,&workspace)) {
        sv_dashboard_feedback_observe(&mirror_feedback_controller,workspace);
        if(pool_mode) {
            if(workspace) mirror_set_workspace(workspace);
            mirror_apply_snapshot_mode(host_provider->cards.mode);
        } else {
            /* Disconnected-simulator (JSON) mode: borrow only the Voice overlay. */
            json_voice=host_provider->sync.workspace.voice_overlay;
            if(snapshot_root) apply_snapshot();
        }
    } else if(pool_mode && host_provider->captured_status==SLASHVIBE_HOSTLINK_HAS_CARD) {
        (void)sv_dashboard_state_rebind_snapshot_sequence(&state,host_provider->cards.snapshot_sequence);
    }
    return true;
}

/* dashboard_app_request_focus_target() -> slashvibe_hostlink_select_projection_focus()
 * -> the receiver store's focus(): absolute target through
 * slashvibe_hostlink_focus_target_locked(). The store reads the committed cards
 * back through the reader when it shifts. */
static bool mirror_request_focus_target(uint64_t task_id, const sv_task_read_state_t *reading, const sv_app_workspace_t **out_workspace) {
    *out_workspace=NULL;
    if(!pool_mode || !pipeline_ready || task_id==0) return false;
    uint64_t target=0;
    mirror_capture_t capture={.refresh_due=true,.captured=false};
    slashvibe_hostlink_focus_shift_result_t result=mirror_store->focus(
        task_id,0,true,reading,&target,mirror_capture_host_cards,&capture,MIRROR_LOCK_TIMEOUT_MS);
    if(result!=SLASHVIBE_HOSTLINK_FOCUS_SHIFT_SHIFTED || target!=task_id) return false;
    (void)sv_dashboard_host_provider_apply_capture(host_provider,out_workspace);
    if(!*out_workspace) *out_workspace=&host_provider->sync.workspace;
    last_host_sync_ms=now;
    return true;
}

/* large_dashboard.c apply_action() with the focus-target request installed. */
static bool pool_apply_action(const sv_dashboard_action_t *action) {
    const uint64_t old_focus=state.focus_task_id;
    const bool old_override=state.focus_override_active;
    const bool was_detail=state.page==SV_DASHBOARD_CORE_PAGE_DETAIL;
    if(!sv_dashboard_reduce(&state,action)) return false;
    if(action->kind!=SV_DASHBOARD_ACTION_SNAPSHOT_CHANGED && state.page==SV_DASHBOARD_CORE_PAGE_LIST &&
       state.workspace.task_catalog.count>0 && state.focus_task_id!=old_focus && state.return_focus_task_id==0) {
        state.return_focus_task_id=state.focus_task_id;
        state.pending_focus_task_id=state.focus_task_id;
    }
    bool resolved=true;
    if(state.return_focus_task_id!=0) {
        const uint64_t target=state.return_focus_task_id;
        const sv_app_workspace_t *workspace=NULL;
        sv_task_read_state_t reading;
        sv_dashboard_state_read_state(&state,&reading);
        resolved=mirror_request_focus_target(target,&reading,&workspace);
        if(resolved && workspace) {
            sv_dashboard_action_t snapshot=sv_dashboard_action_snapshot(workspace);
            (void)sv_dashboard_reduce(&state,&snapshot);
            resolved=state.focus_task_id==target && sv_dashboard_state_focus_index(&state)!=UINT8_MAX;
        } else resolved=false;
        if(!resolved) {
            state.pending_focus_task_id=0;
            state.auto_focus_task_id=0;
            state.last_input_ms=state.clock_ms;
            if(sv_dashboard_state_task_index(&state,old_focus)!=UINT8_MAX) {
                state.focus_task_id=old_focus;
                state.focus_override_active=old_override;
            }
        }
        state.return_focus_task_id=0;
    }
    present();
    if(!was_detail && state.page==SV_DASHBOARD_CORE_PAGE_DETAIL) {
        /* present_and_sync_detail_bounds(). */
        sv_detail_interaction_bounds_t bounds={0};
        if(sv_dashboard_lvgl_detail_bounds(renderer,&bounds)) {
            sv_dashboard_action_t sync=sv_dashboard_action_detail_bounds_changed(bounds);
            if(sv_dashboard_reduce(&state,&sync)) present();
        }
    }
    /* No held joystick survives a page change or a context it cannot drive. */
    const bool input_blocked=sv_dashboard_lvgl_adapter_detail_input_blocked(&adapter);
    if(was_detail!=(state.page==SV_DASHBOARD_CORE_PAGE_DETAIL) || input_blocked ||
       !(sv_dashboard_joystick_hold_is_scroll(&joystick_hold)?
         (state.page==SV_DASHBOARD_CORE_PAGE_DETAIL &&
          sv_app_workspace_task_at(&state.workspace,sv_dashboard_state_detail_index(&state))!=NULL) :
         (state.page==SV_DASHBOARD_CORE_PAGE_LIST && !state.token_expanded &&
          sv_dashboard_state_focus_index(&state)!=UINT8_MAX)))
        sv_dashboard_joystick_hold_stop(&joystick_hold);
    return resolved;
}

/* ===================== Device input replay (large_dashboard.c) ===================== */
/* The device uploads every joystick state it routes locally (JOYSTICK_STATE
 * report, ACKed). Replaying them through the device's own input functions makes
 * the mirror take the same list/detail steps, including window shifts past the
 * eighth row that `SVDBG:UI STATUS` (workspace index only) cannot express.
 * Not reproduced: onboarding, Host-session remote browsing / local navigation
 * policy, KEY1-3 (voice/send), settings calibration. */

static bool device_list_ready_for_hold(void) {
    return state.page==SV_DASHBOARD_CORE_PAGE_LIST && !state.token_expanded &&
           sv_dashboard_state_focus_index(&state)!=UINT8_MAX;
}
static bool device_detail_ready_for_scroll_hold(void) {
    return state.page==SV_DASHBOARD_CORE_PAGE_DETAIL &&
           !sv_dashboard_lvgl_adapter_detail_input_blocked(&adapter) &&
           sv_app_workspace_task_at(&state.workspace,sv_dashboard_state_detail_index(&state))!=NULL;
}
static void device_note_activity(void) {
    sv_dashboard_action_t activity={.kind=SV_DASHBOARD_ACTION_USER_ACTIVITY,.value.now_ms=device_clock_ms};
    (void)sv_dashboard_reduce(&state,&activity);
}
/* move_list_focus(): catalog path (pool mode always installs the focus target request). */
static bool device_move_list_focus(sv_dashboard_action_kind_t kind, int8_t direction) {
    if(device_list_ready_for_hold() && state.workspace.task_catalog.count>0U) {
        uint64_t target=sv_dashboard_state_neighbor_task(&state,direction);
        if(target==0U) return false;
        uint8_t index=sv_dashboard_state_task_index(&state,target);
        uint8_t count=sv_app_workspace_count(&state.workspace);
        bool cache_edge=direction<0?index==0U:index+1U>=count;
        sv_dashboard_action_t action=index!=UINT8_MAX && !cache_edge?sv_dashboard_action_focus_set(index):
            (sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_FOCUS_GLOBAL_TARGET,.value.focus_task_id=target};
        return pool_apply_action(&action);
    }
    sv_dashboard_action_t action=sv_dashboard_action_simple(kind);
    return pool_apply_action(&action);
}
static bool device_detail_input(sv_detail_input_t input) {
    sv_detail_interaction_bounds_t bounds={0};
    (void)sv_dashboard_lvgl_detail_bounds(renderer,&bounds);
    sv_dashboard_action_t action=sv_dashboard_action_detail_input(input,bounds);
    return pool_apply_action(&action);
}
/* large_dashboard_handle_logical_key() without onboarding / remote browsing / settings. */
static bool device_handle_logical_key(uint32_t key) {
    device_note_activity();
    if(sv_dashboard_lvgl_adapter_detail_input_blocked(&adapter)) return false;
    if(key==LV_KEY_ESC) { (void)pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_BACK}); return true; }
    switch(state.page) {
    case SV_DASHBOARD_CORE_PAGE_LIST:
        if(state.token_expanded && key==LV_KEY_RIGHT) {
            (void)pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_TOKEN_COLLAPSE});
        } else if(key==LV_KEY_UP) {
            if(state.workspace.task_catalog.count>0U) return device_move_list_focus(SV_DASHBOARD_ACTION_FOCUS_PREV,-1);
            sv_dashboard_action_t up=sv_dashboard_action_list_up(sv_dashboard_lvgl_adapter_list_scroll_y(&adapter)==0);
            (void)pool_apply_action(&up);
        } else if(key==LV_KEY_DOWN) {
            if(state.token_expanded) (void)pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_TOKEN_COLLAPSE});
            else return device_move_list_focus(SV_DASHBOARD_ACTION_FOCUS_NEXT,1);
        } else if(key==LV_KEY_RIGHT) {
            (void)pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_OPEN_DETAIL});
        } else if(key!=LV_KEY_LEFT) return false;
        return true;
    case SV_DASHBOARD_CORE_PAGE_DETAIL:
        if(key==LV_KEY_LEFT) { (void)pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_BACK}); return true; }
        if(key==LV_KEY_UP) return device_detail_input(SV_DETAIL_INPUT_UP);
        if(key==LV_KEY_DOWN) return device_detail_input(SV_DETAIL_INPUT_DOWN);
        if(key==LV_KEY_ENTER) return device_detail_input(SV_DETAIL_INPUT_ENTER);
        if(key==LV_KEY_RIGHT) return device_detail_input(SV_DETAIL_INPUT_RIGHT);
        return false;
    case SV_DASHBOARD_CORE_PAGE_DIAGNOSTICS:
        if(key!=LV_KEY_RIGHT && key!=LV_KEY_LEFT) return false;
        (void)pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_BACK});
        return true;
    default:
        return false;
    }
}
static bool device_handle_key(uint32_t physical_key) {
    return device_handle_logical_key(sv_dashboard_input_map_key(&joystick_mapping,physical_key));
}
/* large_dashboard_stop_joystick_hold(). */
static void device_stop_joystick_hold(void) {
    joystick_sample_key=0U;
    sv_dashboard_joystick_hold_stop(&joystick_hold);
}
/* large_dashboard_start_joystick_hold_at() with local navigation always allowed. */
static bool device_start_joystick_hold(uint32_t physical_key) {
    device_note_activity();
    const uint32_t logical_key=sv_dashboard_input_map_key(&joystick_mapping,physical_key);
    const bool same_direction=joystick_sample_key==physical_key;
    joystick_sample_key=physical_key;
    if(same_direction && logical_key!=LV_KEY_UP && logical_key!=LV_KEY_DOWN) return true;
    if(device_detail_ready_for_scroll_hold() && (logical_key==LV_KEY_UP || logical_key==LV_KEY_DOWN)) {
        if(sv_dashboard_joystick_hold_matches(&joystick_hold,physical_key,true)) return true;
        if(!device_handle_logical_key(logical_key) || !device_detail_ready_for_scroll_hold()) {
            sv_dashboard_joystick_hold_stop(&joystick_hold);
            return false;
        }
        sv_dashboard_joystick_hold_start_scroll(&joystick_hold,physical_key,device_clock_ms);
        return true;
    }
    if(!device_list_ready_for_hold()) {
        sv_dashboard_joystick_hold_stop(&joystick_hold);
        (void)device_handle_logical_key(logical_key);
        joystick_sample_key=physical_key;
        return false;
    }
    if(sv_dashboard_joystick_hold_matches(&joystick_hold,physical_key,false)) return true;
    if(sv_dashboard_joystick_hold_is_active(&joystick_hold)) sv_dashboard_joystick_hold_stop(&joystick_hold);
    const uint64_t before=state.focus_task_id, pending_before=state.pending_focus_task_id;
    if(!device_handle_logical_key(logical_key) || !device_list_ready_for_hold() ||
       (state.focus_task_id==before && state.pending_focus_task_id==pending_before)) {
        sv_dashboard_joystick_hold_stop(&joystick_hold);
        return false;
    }
    sv_dashboard_joystick_hold_start(&joystick_hold,physical_key,device_clock_ms);
    return true;
}
/* One ui_tick_timer_cb at device time t: Host sync, then large_dashboard_tick(). */
static void device_ui_tick(uint32_t t) {
    device_clock_ms=t;
    if((int32_t)(t-now)>0) now=t;
    (void)mirror_sync_host_cards(false);
    if(sv_dashboard_joystick_hold_is_active(&joystick_hold) ||
       sv_dashboard_lvgl_adapter_detail_input_blocked(&adapter)) device_note_activity();
    sv_dashboard_action_t tick={.kind=SV_DASHBOARD_ACTION_TICK,.value.now_ms=t};
    (void)pool_apply_action(&tick);
    if(sv_dashboard_joystick_hold_is_scroll(&joystick_hold)) {
        uint32_t delta_y=0U;
        if(!device_detail_ready_for_scroll_hold()) {
            device_stop_joystick_hold();
        } else if(sv_dashboard_joystick_hold_take_scroll_delta(&joystick_hold,t,&delta_y)) {
            const uint32_t mapped=sv_dashboard_input_map_key(&joystick_mapping,joystick_hold.physical_key);
            const int32_t signed_delta=mapped==LV_KEY_DOWN?(int32_t)delta_y:mapped==LV_KEY_UP?-(int32_t)delta_y:0;
            sv_detail_interaction_bounds_t bounds={0};
            if(signed_delta==0 || !sv_dashboard_lvgl_detail_bounds(renderer,&bounds) ||
               !pool_apply_action(&(sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_DETAIL_SCROLL_BY,
                   .value.detail_scroll={.delta_y=signed_delta,.bounds=bounds}}))
                device_stop_joystick_hold();
        }
    } else if(state.pending_focus_task_id==0U) {
        uint32_t physical_key=0U;
        if(sv_dashboard_joystick_hold_take_repeat(&joystick_hold,t,&physical_key)) {
            const uint64_t before=state.focus_task_id, pending_before=state.pending_focus_task_id;
            if(!device_list_ready_for_hold() || !device_handle_key(physical_key) || !device_list_ready_for_hold() ||
               (state.focus_task_id==before && state.pending_focus_task_id==pending_before))
                device_stop_joystick_hold();
        }
    }
    sv_dashboard_lvgl_tick(renderer,now);
}
/* Run the device UI ticks up to target. Without a held input there is nothing
 * to step through, so a long gap (hidden panel) collapses into one tick. */
static void mirror_advance(uint32_t target) {
    if(!device_clock_valid) { device_clock_valid=true; device_clock_ms=target; }
    if((int32_t)(target-device_clock_ms)<(int32_t)MIRROR_UI_TICK_MS) return;
    unsigned steps=0U;
    while((int32_t)(target-device_clock_ms)>=(int32_t)MIRROR_UI_TICK_MS) {
        if(++steps>MIRROR_ADVANCE_MAX_STEPS || (!sv_dashboard_joystick_hold_is_active(&joystick_hold) &&
           (int32_t)(target-device_clock_ms)>(int32_t)(4U*MIRROR_UI_TICK_MS))) {
            device_clock_ms=target-MIRROR_UI_TICK_MS;
        }
        device_ui_tick(device_clock_ms+MIRROR_UI_TICK_MS);
    }
}

void nm_screen_joystick_transform(uint32_t transform) {
    joystick_mapping.transform=(sv_joystick_transform_t)transform;
    sv_joystick_mapping_canonicalize(&joystick_mapping);
}

/* fields: bit0 direction (0 center, 1 left, 2 right, 3 up, 4 down = SLASHVIBE_MIC_JOYSTICK_*),
 * bit1 button (1 pressed). arrival_ms is the Host clock passed to nm_screen_frame. */
int nm_screen_joystick(uint32_t arrival_ms, uint32_t event_ms, uint32_t epoch,
                       uint32_t fields, uint32_t direction, uint32_t button) {
    if(!renderer || !pool_mode || !(fields&3U) || ((fields&1U) && direction>4U)) return 0;
    const int32_t offset=(int32_t)(arrival_ms-event_ms);
    if(!joystick_offset_valid || epoch!=joystick_epoch || offset<joystick_offset) {
        joystick_offset=offset; joystick_offset_valid=true; joystick_epoch=epoch;
    }
    uint32_t at=event_ms+(uint32_t)joystick_offset;
    if(!device_clock_valid) { device_clock_valid=true; device_clock_ms=at; }
    mirror_advance(at);
    if((int32_t)(at-device_clock_ms)>0) device_clock_ms=at;
    if((int32_t)(device_clock_ms-now)>0) now=device_clock_ms;
    joystick_seen=true;
    joystick_last_ms=device_clock_ms;
    if(fields&1U) {
        static const uint32_t keys[5]={0U,LV_KEY_LEFT,LV_KEY_RIGHT,LV_KEY_UP,LV_KEY_DOWN};
        if(direction==0U) device_stop_joystick_hold();
        else (void)device_start_joystick_hold(keys[direction]);
    }
    if((fields&2U) && button==1U) (void)device_handle_key(LV_KEY_ENTER);
    return 1;
}

int nm_screen_task_state(const uint8_t *payload, uint32_t length, uint64_t frame_sequence) {
    if(!renderer || !payload || payload[0]!=MIRROR_SNAPSHOT_TRANSACTION_VERSION) return 0;
    if(!mirror_consume_payload(payload,length,frame_sequence)) return 0;
    if(!pool_mode) {
        pool_mode=true;
        last_snapshot_mode=SLASHVIBE_SNAPSHOT_MODE_UNKNOWN;
    }
    (void)mirror_sync_host_cards(true);
    return 1;
}

void nm_screen_voice_level(float level01) { voice_level=level01; }

/* Sound cue drain for DeviceWindowSound. Cues are produced by the firmware
 * feedback service (apps/dashboard/feedback) whenever a workspace is applied;
 * builtin PCM is the firmware's own asset data (32 kHz mono S16,
 * components/sv_sound_feedback/assets). */
int nm_screen_poll_sound_cue(void) {
    if(!sound_cue_count) return -1;
    int cue=sound_cues[sound_cue_head];
    sound_cue_head=(uint8_t)((sound_cue_head+1U)%MIRROR_SOUND_CUE_CAPACITY);
    --sound_cue_count;
    return cue;
}
const int16_t *nm_screen_builtin_sound_samples(int cue, uint32_t *sample_count) {
    size_t count=0;
    const int16_t *samples=sv_builtin_sound_samples((sv_feedback_cue_t)cue,&count);
    if(sample_count) *sample_count=(uint32_t)count;
    return samples;
}

void nm_screen_task_state_begin_connection(void) {
    if(!mirror_pipeline_init()) return;
    /* Protocol session reset, then the hello handler's session bind
     * (components/sv_hostlink/src/session/slashvibe_hostlink.c,
     * reset_protocol_session_data_locked, hostlink_apply_freshness_actions and
     * bind_session): channel and receiver reset, projection marked unavailable
     * and stale, then the task store's connection begun. */
    mirror_receiver->channel->reset();
    (void)(mirror_receiver->reset==NULL || mirror_receiver->reset());
    (void)mirror_store->mark_unavailable(MIRROR_LOCK_TIMEOUT_MS);
    mirror_store->mark_stale();
    mirror_store->begin_connection();
    device_stop_joystick_hold();
    joystick_seen=false; joystick_offset_valid=false;
    if(pool_mode) (void)mirror_sync_host_cards(true);
}

void nm_screen_task_state_reset(void) {
    bool was_pool=pool_mode;
    pool_mode=false;
    device_stop_joystick_hold();
    joystick_seen=false; joystick_offset_valid=false; device_clock_valid=false;
    memset(&json_voice,0,sizeof(json_voice));
    if(pipeline_ready) {
        mirror_receiver->channel->reset();
        (void)(mirror_receiver->reset==NULL || mirror_receiver->reset());
        sv_dashboard_host_provider_deinit(host_provider);
        const sv_app_workspace_t *initial=NULL;
        (void)sv_dashboard_host_provider_init(host_provider,&initial);
        last_host_sync_ms=0; last_snapshot_mode=SLASHVIBE_SNAPSHOT_MODE_UNKNOWN;
    }
    if(!renderer || !was_pool) return;
    if(snapshot_root) { apply_snapshot(); return; }
    sv_app_workspace_t *workspace=calloc(1,sizeof(*workspace));
    if(!workspace) return;
    sv_app_workspace_reset(workspace,SV_APP_CONNECTION_NO_AGENT);
    sv_dashboard_action_t action=sv_dashboard_action_snapshot(workspace);
    sv_dashboard_reduce(&state,&action);
    present();
    free(workspace);
}

/* Direction from the current focus to target in the Dashboard's global order. */
static int catalog_direction(uint64_t target, bool *known) {
    sv_task_read_state_t reading;
    sv_dashboard_state_read_state(&state,&reading);
    uint64_t order[SLASHVIBE_TASK_CATALOG_CAPACITY];
    uint8_t count=sv_task_catalog_order(&state.workspace.task_catalog,&reading,order);
    int focus=-1, wanted=-1;
    for(uint8_t i=0;i<count;i++) {
        if(order[i]==state.focus_task_id) focus=i;
        if(order[i]==target) wanted=i;
    }
    *known=wanted>=0;
    if(focus<0 || wanted<0 || focus==wanted) return 0;
    return wanted>focus?1:-1;
}

/* Walk the device's local focus moves one row at a time so the projection
 * anchor evolves exactly as it did for the physical joystick. */
static void follow_focus(uint64_t target) {
    if(!target || state.focus_task_id==target) return;
    bool known=false;
    for(unsigned guard=0; guard<SLASHVIBE_TASK_CATALOG_CAPACITY+2 && state.focus_task_id!=target; ++guard) {
        int direction=catalog_direction(target,&known);
        if(!direction) break;
        uint64_t before=state.focus_task_id;
        if(state.token_expanded) reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_TOKEN_COLLAPSE));
        move_focus(direction);
        if(state.focus_task_id==before) break;
    }
    (void)catalog_direction(target,&known);
    if(state.focus_task_id!=target && known)
        reduce((sv_dashboard_action_t){.kind=SV_DASHBOARD_ACTION_FOCUS_GLOBAL_TARGET,.value.focus_task_id=target});
}

/* Status lines are polled every 200 ms and may predate replayed joystick input;
 * while input is being replayed they would drag the mirror back. Status stays
 * authoritative once input has been quiet for MIRROR_FOLLOW_QUIET_MS. */
static bool follow_suppressed(void) {
    return pool_mode && joystick_seen && (sv_dashboard_joystick_hold_is_active(&joystick_hold) ||
        (int32_t)(device_clock_ms-joystick_last_ms)<(int32_t)MIRROR_FOLLOW_QUIET_MS);
}

void nm_screen_follow(uint32_t page, uint32_t focus_index, uint64_t task_id) {
    if(!renderer || page>1 || follow_suppressed()) return;
    uint64_t target=task_id;
    bool known=false;
    if(target) (void)catalog_direction(target,&known);
    if(!target || !known) {
        if(focus_index>=state.workspace.count) return;
        target=state.workspace.tasks[focus_index].task_id;
    }
    if(page==1 && state.page==SV_DASHBOARD_CORE_PAGE_DETAIL && state.detail_task_id==target) return;
    if(state.page==SV_DASHBOARD_CORE_PAGE_DETAIL) reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_BACK));
    if(state.page!=SV_DASHBOARD_CORE_PAGE_LIST) return;
    follow_focus(target);
    if(page==1 && state.focus_task_id==target) reduce(sv_dashboard_action_simple(SV_DASHBOARD_ACTION_OPEN_DETAIL));
}

/* Inspection helpers (tests / host diagnostics). */
uint32_t nm_screen_workspace(uint64_t *ids, uint32_t capacity) {
    uint32_t count=state.workspace.count;
    for(uint32_t i=0;ids && i<count && i<capacity;i++) ids[i]=state.workspace.tasks[i].task_id;
    return count;
}
int nm_screen_page(void) { return renderer?(int)state.page:-1; }
int nm_screen_pool_mode(void) { return pool_mode; }
int32_t nm_screen_detail_scroll_y(void) {
    if(state.page!=SV_DASHBOARD_CORE_PAGE_DETAIL) return 0;
    const sv_detail_interaction_t *d=&state.detail_interaction;
    if(d->document_enabled) return d->document_scroll_y;
    return d->page==SV_DETAIL_PAGE_HISTORY?d->history_scroll_y:d->page==SV_DETAIL_PAGE_CONTEXT?d->context_scroll_y:d->main_scroll_y;
}
uint32_t nm_screen_device_clock(void) { return device_clock_ms; }
int nm_screen_unread_attention(uint64_t task_id) { return sv_dashboard_state_has_unread_attention(&state,task_id)?1:0; }
int nm_screen_voice_phase(void) {
    return state.workspace.voice_overlay.present?(int)state.workspace.voice_overlay.phase:-1;
}
