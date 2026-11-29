#pragma once

/* Device logging is silent in the Mac mirror. */
#define ESP_LOGD(tag, format, ...) do { (void)(tag); } while(0)
#define ESP_LOGI(tag, format, ...) do { (void)(tag); } while(0)
#define ESP_LOGW(tag, format, ...) do { (void)(tag); } while(0)
#define ESP_LOGE(tag, format, ...) do { (void)(tag); } while(0)
