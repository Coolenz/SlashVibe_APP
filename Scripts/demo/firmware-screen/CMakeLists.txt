cmake_minimum_required(VERSION 3.22)
project(SlashVibeFirmwareScreen C OBJC)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_DISABLE_FIND_PACKAGE_PkgConfig TRUE)
set(CMAKE_DISABLE_FIND_PACKAGE_SDL2 TRUE)
set(LV_BUILD_CONF_PATH "${SLASHVIBE_SCREEN_SOURCE_ROOT}/simulator/lv_conf.h" CACHE STRING "" FORCE)
add_subdirectory("${SLASHVIBE_SCREEN_SOURCE_ROOT}/simulator" firmware)
get_target_property(screen_sources slashvibe_screen_simulator SOURCES)
get_target_property(screen_includes slashvibe_screen_simulator INCLUDE_DIRECTORIES)
get_target_property(screen_links slashvibe_screen_simulator LINK_LIBRARIES)
get_target_property(screen_definitions slashvibe_screen_simulator COMPILE_DEFINITIONS)
set(native_sources "")
foreach(source IN LISTS screen_sources)
  if(source MATCHES "^(src/main|scenarios/|capture/)")
    continue()
  endif()
  if(NOT IS_ABSOLUTE "${source}")
    set(source "${SLASHVIBE_SCREEN_SOURCE_ROOT}/simulator/${source}")
  endif()
  list(APPEND native_sources "${source}")
endforeach()

set(_fw "${SLASHVIBE_SCREEN_SOURCE_ROOT}")
set(_hostlink "${_fw}/components/sv_hostlink")
set(_tasks "${_fw}/components/sv_hostlink_tasks")
set(_dashboard "${_fw}/apps/dashboard")
set(_core "${_dashboard}/components/slashvibe_dashboard_core")
set(_sound "${_fw}/components/sv_sound_feedback")
# simulator/CMakeLists.txt adds these with directory-level include_directories();
# the target property harvest above does not return directory-level includes.
set(simulator_directory_includes
  "${_fw}/components/slashvibe_markdown"
  "${_dashboard}/include"
  "${_fw}/components/sv_input/include"
  "${_hostlink}/include"
  "${_tasks}/include")
# Public and private include dirs of the two HostLink components and the
# Dashboard host-task module, as declared in their CMakeLists.txt. The mirror's
# own shims come first: its esp_log.h keeps device logging silent, where the
# firmware simulator's prints to stderr. simulator/compat is the firmware
# simulator's host header set, the one screen_includes gives the renderer
# sources; it supplies esp_err.h and sdkconfig.h to the pipeline. The FreeRTOS
# headers under device_compat have no firmware host counterpart. The LVGL root
# is listed because the Dashboard controller header (task_feedback) reaches
# large_dashboard.h and thereby lvgl.h.
set(device_pipeline_includes
  "${CMAKE_CURRENT_LIST_DIR}/device_compat"
  "${_fw}/simulator/compat"
  ${simulator_directory_includes}
  "${_tasks}/private"
  "${_dashboard}/host_tasks/include"
  "${_dashboard}/feedback/include"
  "${_core}/include"
  "${_sound}/include"
  "${_sound}/private"
  "${SLASHVIBE_LVGL_SOURCE_ROOT}")

# Device HostLink pipeline: the sources behind sv_hostlink_task_receiver, the
# receiver the device session binds (components/sv_hostlink_tasks/src/receiver.c),
# plus the Dashboard host provider that turns its cards into a workspace. They
# turn the exact V6 snapshot transactions the device ACKed into the device's own
# task pool, SnapshotStore and workspace, so the mirror draws the device's order.
add_library(SlashVibeFirmwareScreenDevicePipeline OBJECT
  "${_hostlink}/src/messages/snapshot/channel.c"
  "${_hostlink}/src/messages/snapshot/decode.c"
  "${_hostlink}/src/messages/snapshot/reassemble.c"
  "${_hostlink}/src/protocol.c"
  "${_hostlink}/src/slashvibe_hostlink_types.c"
  "${_hostlink}/src/slashvibe_utf8.c"
  "${_tasks}/src/receiver.c"
  "${_tasks}/src/task_state.c"
  "${_tasks}/src/task_state_v6.c"
  "${_tasks}/src/task_pool.c"
  "${_tasks}/src/task_transaction.c"
  "${_tasks}/src/snapshot_store.c"
  "${_tasks}/src/task_reader.c"
  "${_tasks}/src/slashvibe_hostlink_focus_shift.c"
  "${_dashboard}/host_tasks/slashvibe_dashboard_host_provider.c"
  "${_dashboard}/host_tasks/slashvibe_dashboard_host_sync.c"
  "${_dashboard}/host_tasks/slashvibe_hostlink_adapter.c"
  "${_dashboard}/host_tasks/slashvibe_hostlink_adapter_compare.c"
  "${_dashboard}/host_tasks/slashvibe_hostlink_adapter_map.c"
  "${_dashboard}/feedback/slashvibe_feedback_service.c"
  "${_dashboard}/feedback/slashvibe_feedback_runtime.c"
  "${_dashboard}/feedback/task_feedback.c"
  "${_sound}/src/feedback_policy.c"
  "${_sound}/src/builtin_sounds.c")
target_include_directories(SlashVibeFirmwareScreenDevicePipeline PRIVATE ${device_pipeline_includes})
# The simulator target compiles with the same two lv_conf defines; it receives
# them through the lvgl link interface, which this object library does not link.
target_compile_definitions(SlashVibeFirmwareScreenDevicePipeline PRIVATE ${screen_definitions}
  "LV_CONF_INCLUDE_SIMPLE" "LV_CONF_PATH=\"${LV_BUILD_CONF_PATH}\"")
set_target_properties(SlashVibeFirmwareScreenDevicePipeline PROPERTIES C_STANDARD 11)

add_library(SlashVibeFirmwareScreen SHARED bridge.m ${native_sources}
  "${_dashboard}/pages/slashvibe_dashboard_lvgl_adapter.c"
  $<TARGET_OBJECTS:SlashVibeFirmwareScreenDevicePipeline>)
target_sources(SlashVibeFirmwareScreen PRIVATE voice_level.c) # mic-level stage of the beam (agent E)
target_include_directories(SlashVibeFirmwareScreen PRIVATE ${screen_includes}
  ${simulator_directory_includes} "${_tasks}/private"
  "${_dashboard}/host_tasks/include" "${_dashboard}/feedback/include"
  "${_dashboard}/input" "${_sound}/include" "${_sound}/private")
target_compile_definitions(SlashVibeFirmwareScreen PRIVATE ${screen_definitions})
target_link_libraries(SlashVibeFirmwareScreen PRIVATE ${screen_links} "-framework Foundation")
set_target_properties(SlashVibeFirmwareScreen PROPERTIES INSTALL_NAME_DIR "@rpath")

set_source_files_properties(bridge.m PROPERTIES COMPILE_FLAGS "-fobjc-arc")

# Mirror pipeline regression: builds only on request (not by build_firmware_screen.sh).
add_executable(SlashVibeFirmwareScreenMirrorPipelineTest EXCLUDE_FROM_ALL mirror_pipeline_test.c)
target_include_directories(SlashVibeFirmwareScreenMirrorPipelineTest PRIVATE ${device_pipeline_includes})
target_link_libraries(SlashVibeFirmwareScreenMirrorPipelineTest PRIVATE SlashVibeFirmwareScreen)
set_target_properties(SlashVibeFirmwareScreenMirrorPipelineTest PROPERTIES C_STANDARD 11
  BUILD_RPATH "$<TARGET_FILE_DIR:SlashVibeFirmwareScreen>")
target_compile_options(SlashVibeFirmwareScreenMirrorPipelineTest PRIVATE -UNDEBUG)
