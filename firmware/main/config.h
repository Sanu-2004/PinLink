#ifndef PINLINK_CONFIG_H
#define PINLINK_CONFIG_H
#include "cJSON.h"
#include "core.h"
typedef struct {
    uint64_t revision;
    char epoch[33], hash[65];
} PlVersion;
extern PlCore pl_core;
extern PlVersion pl_version;
extern void pl_hex(char *out, const uint8_t *data, size_t count);
extern bool pl_unhex(uint8_t *out, const char *text, size_t count);
cJSON *pl_parse(const char *text, size_t length);
void pl_json_init(void);
const cJSON *pl_field(const cJSON *json, const char *key);
const char *pl_string(const cJSON *json, const char *key);
bool pl_int(const cJSON *json, const char *key, int min, int max, int fallback, int *out);
bool pl_bool(const cJSON *json, const char *key, bool fallback, bool *out);
bool pl_action_json(const cJSON *json, PlAction *action);
bool pl_rule_json(const cJSON *json, PlRule *rule);
PlError pl_config_json(const cJSON *json, PlConfig *config);
cJSON *pl_config_to_json(const PlConfig *config);
cJSON *pl_snapshot(void);
PlError pl_commit(const cJSON *config, const char *expectedEpoch, uint64_t expectedRevision,
                  bool *reconnectOnly);
bool pl_load_config(void);
bool pl_reset_config(void);
#endif
