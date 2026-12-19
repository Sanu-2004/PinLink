#include "config.h"
#include "wire.h"
#include "esp_random.h"
#include "mbedtls/sha256.h"
#include "nvs.h"
#include <stdlib.h>
#include <string.h>

#define RECORD_HEADER 36
#define RECORD_MAX (PL_CONFIG_BYTES + RECORD_HEADER)
#define MAX_REVISION UINT64_C(9007199254740991)
static uint8_t record[RECORD_MAX];
static PlConfig staging;
static char *canonical;
static int activeSlot = -1;
static bool jsonAllocationFailed;
PlVersion pl_version;

static void *allocate_json(size_t bytes) {
    void *memory = malloc(bytes);
    if (!memory) jsonAllocationFailed = true;
    return memory;
}

void pl_json_init(void) {
    cJSON_Hooks hooks = {.malloc_fn=allocate_json,.free_fn=free};
    cJSON_InitHooks(&hooks);
}

void pl_hex(char *out, const uint8_t *data, size_t count) {
    static const char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < count; ++i) {
        out[i*2] = digits[data[i] >> 4];
        out[i*2+1] = digits[data[i] & 15];
    }
    out[count*2] = 0;
}
bool pl_unhex(uint8_t *out, const char *text, size_t count) {
    if (!text || strlen(text) != count*2) return false;
    for (size_t i = 0; i < count*2; ++i) {
        char c = text[i];
        int digit = c >= '0' && c <= '9' ? c-'0' : c >= 'a' && c <= 'f' ? c-'a'+10 : -1;
        if (digit < 0) return false;
        if (i & 1) out[i/2] |= digit;
        else out[i/2] = digit << 4;
    }
    return true;
}

static bool unique(const cJSON *json) {
    for (const cJSON *a = json->child; a; a = a->next) {
        if (a->string)
            for (const cJSON *b = a->next; b; b = b->next)
                if (b->string && !strcmp(a->string, b->string)) return false;
        if (!unique(a)) return false;
    }
    return true;
}
cJSON *pl_parse(const char *text, size_t length) {
    if (!length || !pl_json_encoding((const uint8_t *)text, length)) return NULL;
    cJSON *json = cJSON_ParseWithLengthOpts(text, length+1, NULL, true);
    if (!cJSON_IsObject(json) || !unique(json)) {
        cJSON_Delete(json);
        return NULL;
    }
    return json;
}
const cJSON *pl_field(const cJSON *json, const char *key) {
    return cJSON_GetObjectItemCaseSensitive(json, key);
}
const char *pl_string(const cJSON *json, const char *key) {
    return cJSON_GetStringValue(pl_field(json, key));
}
bool pl_int(const cJSON *json, const char *key, int min, int max, int fallback, int *out) {
    const cJSON *field = pl_field(json, key);
    if (field && (!cJSON_IsNumber(field) || !(field->valuedouble >= min && field->valuedouble <= max)
                  || field->valuedouble != field->valueint)) return false;
    *out = field ? field->valueint : fallback;
    return *out >= min && *out <= max;
}
bool pl_bool(const cJSON *json, const char *key, bool fallback, bool *out) {
    const cJSON *field = pl_field(json, key);
    if (field && !cJSON_IsBool(field)) return false;
    *out = field ? cJSON_IsTrue(field) : fallback;
    return true;
}

static const char *modes[] = {"unused","input","output","adc","pwm",NULL};
static const char *pulls[] = {"none","up","down",NULL};
static const char *policies[] = {"safe","hold","autonomous",NULL};
static const char *tests[] = {"and","or","low","high","rising","falling","above","below",
                              "crossAbove","crossBelow","inside","outside",
                              "phoneConnected","phoneDisconnected",NULL};
static const char *actions[] = {"set","toggle","pulse","pwm","group","cancel",
                                "bleReconnect","bleDisconnect",NULL};
static const char *units[] = {"raw","mV",NULL};

static int choice(const cJSON *json, const char *key, const char **values, int fallback) {
    if (!pl_field(json,key)) return fallback;
    const char *text = pl_string(json,key);
    if (text) for (int i = 0; values[i]; ++i) if (!strcmp(text,values[i])) return i;
    return -1;
}
static bool label(const cJSON *json, const char *key, char *dst, size_t capacity, bool required) {
    const char *s = pl_string(json,key);
    if (!pl_field(json,key) && !required) return true;
    if (!s || (required && !s[0]) || strlen(s) >= capacity) return false;
    strcpy(dst,s);
    return true;
}

#define NUM(field, key, min, max, dflt) \
    do { if (!pl_int(json, key, min, max, dflt, &n)) return false; field = n; } while (0)
#define BOOL(field, key, dflt) \
    do { if (!pl_bool(json, key, dflt, &field)) return false; } while (0)
#define ENUM(field, key, values, dflt) \
    do { n=choice(json,key,values,dflt); if (n<0) return false; field=n; } while (0)

static bool pin_json(const cJSON *json, PlPin *p) {
    int n;
    if (!label(json,"label",p->label,sizeof p->label,false)) return false;
    ENUM(p->mode,"mode",modes,-1);
    ENUM(p->pull,"pull",pulls,FLOATING);
    ENUM(p->disconnect,"disconnectPolicy",policies,SAFE);
    NUM(p->safe,"safeState",-1,1000,0);
    NUM(p->debounce,"debounceMs",0,5000,30);
    NUM(p->sample,"sampleIntervalMs",10,5000,100);
    NUM(p->maxOnSeconds,"maxOnSeconds",0,3600,0);
    NUM(p->filter,"filter",1,16,4);
    NUM(p->frequency,"pwmFrequency",5,40000,1000);
    NUM(p->resolution,"pwmResolution",1,14,10);
    BOOL(p->invert,"invert",false);
    BOOL(p->startup,"startupPolicy",false);
    return p->mode != UNUSED;
}

static bool node_json(const cJSON *json, PlRule *r, unsigned depth) {
    if (!cJSON_IsObject(json) || r->nodes >= PL_NODES || depth > 4) return false;
    PlNode *node = &r->tree[r->nodes++];
    int n;
    ENUM(node->test,"test",tests,-1);
    if (node->test <= OR) {
        const cJSON *children = pl_field(json,"children");
        if (!cJSON_IsArray(children)) return false;
        const cJSON *child;
        cJSON_ArrayForEach(child,children) {
            if (++node->count > 16 || !node_json(child,r,depth+1)) return false;
        }
        if (node->count < 2) return false;
    } else if (node->test >= PHONE_CONNECTED) {
        if (pl_field(json,"pin") || pl_field(json,"threshold") || pl_field(json,"upper") ||
            pl_field(json,"hysteresis") || pl_field(json,"unit") || pl_field(json,"children"))
            return false;
    } else {
        NUM(node->pin,"pin",0,39,-1);
        NUM(node->low,"threshold",0,4095,0);
        NUM(node->high,"upper",0,4095,0);
        NUM(node->hysteresis,"hysteresis",0,4095,0);
        ENUM(node->mv,"unit",units,0);
    }
    node->end = r->nodes;
    return true;
}

static bool target_json(const cJSON *json, PlAction *a, unsigned i) {
    int n;
    NUM(a->pins[i],"pin",0,39,-1);
    NUM(a->values[i],"value",0,1000,a->type == TOGGLE ? 0 : -1);
    return true;
}

bool pl_action_json(const cJSON *json, PlAction *a) {
    int n;
    if (!cJSON_IsObject(json)) return false;
    ENUM(a->type,"type",actions,-1);
    NUM(a->delay,"delayMs",0,PL_WAIT_MAX,0);
    NUM(a->name,"pendingId",0,65535,0);
    NUM(a->width,"widthMs",0,PL_PULSE_MAX,0);
    if (pl_ble_action(a->type))
        return !a->width && !pl_field(json,"pin") && !pl_field(json,"value") &&
               !pl_field(json,"targets");
    if (a->type == CANCEL) return a->name > 0;
    if (a->type == GROUP) {
        const cJSON *targets = pl_field(json,"targets");
        if (!cJSON_IsArray(targets)) return false;
        const cJSON *target;
        cJSON_ArrayForEach(target,targets) {
            if (a->count == PL_GROUP || !target_json(target,a,a->count++)) return false;
        }
        return a->count > 0;
    }
    a->count = 1;
    return target_json(json,a,0);
}

static bool sequence(const cJSON *arr, PlAction *list, uint8_t *count, unsigned available) {
    if (!arr) return true;
    if (!cJSON_IsArray(arr)) return false;
    const cJSON *a;
    cJSON_ArrayForEach(a,arr) {
        if (*count == available || !pl_action_json(a,&list[(*count)++])) return false;
    }
    return true;
}

bool pl_rule_json(const cJSON *json, PlRule *r) {
    int n;
    NUM(r->id,"id",1,65535,0);
    NUM(r->priority,"priority",-32768,32767,0);
    NUM(r->duration,"durationMs",0,PL_WAIT_MAX,0);
    NUM(r->delay,"delayMs",0,PL_WAIT_MAX,0);
    NUM(r->cooldown,"cooldownMs",0,PL_WAIT_MAX,0);
    BOOL(r->enabled,"enabled",true);
    BOOL(r->startup,"startup",false);
    BOOL(r->offline,"offline",false);
    if (!label(json,"name",r->name,sizeof r->name,true) ||
        !node_json(pl_field(json,"when"),r,1)) return false;
    if (pl_field(json,"guard")) {
        r->guard = r->nodes;
        if (!node_json(pl_field(json,"guard"),r,1)) return false;
    }
    return sequence(pl_field(json,"then"),r->actions,&r->thenCount,PL_ACTIONS) &&
           sequence(pl_field(json,"else"),r->actions+r->thenCount,&r->elseCount,PL_ACTIONS-r->thenCount);
}

static int compare_rule(const void *left, const void *right) {
    return (int)((const PlRule *)left)->id - ((const PlRule *)right)->id;
}

PlError pl_config_json(const cJSON *json, PlConfig *cfg) {
    memset(cfg,0,sizeof *cfg);
    const cJSON *pins = pl_field(json,"pins"), *rules = pl_field(json,"rules");
    if (!cJSON_IsArray(pins) || !cJSON_IsArray(rules) || !pl_bool(json,"reconnect",false,&cfg->reconnect))
        return PL_INVALID_PAYLOAD;
    const cJSON *item;
    cJSON_ArrayForEach(item,pins) {
        int pin;
        if (!pl_int(item,"pin",0,39,-1,&pin) || cfg->pins[pin].mode) return PL_INVALID_PIN;
        if (!pin_json(item,&cfg->pins[pin])) return PL_INVALID_PAYLOAD;
    }
    cJSON_ArrayForEach(item,rules) {
        if (cfg->count == PL_RULES) return PL_RESOURCE_EXHAUSTED;
        if (!pl_rule_json(item,&cfg->rules[cfg->count++])) return PL_INVALID_PAYLOAD;
    }
    qsort(cfg->rules,cfg->count,sizeof cfg->rules[0],compare_rule);
    return pl_validate(cfg,pl_core.caps);
}

#define JNUM(key, val) cJSON_AddNumberToObject(json,key,val)
#define JBOOL(key, val) cJSON_AddBoolToObject(json,key,val)
#define JSTR(key, val) cJSON_AddStringToObject(json,key,val)

static cJSON *node_to_json(const PlNode *tree, unsigned i) {
    const PlNode *node = &tree[i];
    cJSON *json = cJSON_CreateObject();
    JSTR("test",tests[node->test]);
    if (node->test <= OR) {
        cJSON *children = cJSON_AddArrayToObject(json,"children");
        for (unsigned j = i+1; j < node->end; j = tree[j].end)
            cJSON_AddItemToArray(children,node_to_json(tree,j));
    } else if (node->test < PHONE_CONNECTED) {
        JNUM("pin",node->pin);
        if (node->test >= ABOVE) {
            JNUM("threshold",node->low);
            if (node->test >= INSIDE) JNUM("upper",node->high);
            if (node->hysteresis) JNUM("hysteresis",node->hysteresis);
            JSTR("unit",units[node->mv]);
        }
    }
    return json;
}

static void add_actions(cJSON *arr, const PlAction *list, unsigned count) {
    for (unsigned i = 0; i < count; ++i) {
        const PlAction *a = &list[i];
        cJSON *json = cJSON_CreateObject();
        cJSON_AddItemToArray(arr,json);
        JSTR("type",actions[a->type]);
        if (a->delay) JNUM("delayMs",a->delay);
        if (a->name) JNUM("pendingId",a->name);
        if (a->type == PULSE) JNUM("widthMs",a->width);
        if (a->type == GROUP) {
            cJSON *targets = cJSON_AddArrayToObject(json,"targets");
            for (unsigned j = 0; j < a->count; ++j) {
                cJSON *target = cJSON_CreateObject();
                cJSON_AddItemToArray(targets,target);
                cJSON_AddNumberToObject(target,"pin",a->pins[j]);
                cJSON_AddNumberToObject(target,"value",a->values[j]);
            }
        } else if (a->type != CANCEL && !pl_ble_action(a->type)) {
            JNUM("pin",a->pins[0]);
            if (a->type != TOGGLE) JNUM("value",a->values[0]);
        }
    }
}
cJSON *pl_config_to_json(const PlConfig *cfg) {
    cJSON *root = cJSON_CreateObject();
    cJSON_AddBoolToObject(root,"reconnect",cfg->reconnect);
    cJSON *pins = cJSON_AddArrayToObject(root,"pins");
    cJSON *rules = cJSON_AddArrayToObject(root,"rules");
    for (int pin = 0; pin < PL_PINS; ++pin) {
        const PlPin *p = &cfg->pins[pin];
        if (!p->mode) continue;
        cJSON *json = cJSON_CreateObject();
        cJSON_AddItemToArray(pins,json);
        JNUM("pin",pin);
        JSTR("mode",modes[p->mode]);
        if (p->label[0]) JSTR("label",p->label);
        if (p->invert) JBOOL("invert",true);
        if (p->mode == INPUT) {
            JSTR("pull",pulls[p->pull]);
            JNUM("debounceMs",p->debounce);
        } else if (p->mode == ADC) {
            JNUM("sampleIntervalMs",p->sample);
            JNUM("filter",p->filter);
        } else {
            JNUM("safeState",p->safe);
            JSTR("disconnectPolicy",policies[p->disconnect]);
            if (p->maxOnSeconds) JNUM("maxOnSeconds",p->maxOnSeconds);
            if (p->startup) JBOOL("startupPolicy",true);
            if (p->mode == PWM) {
                JNUM("pwmFrequency",p->frequency);
                JNUM("pwmResolution",p->resolution);
            }
        }
    }
    for (unsigned i = 0; i < cfg->count; ++i) {
        const PlRule *r = &cfg->rules[i];
        cJSON *json = cJSON_CreateObject();
        cJSON_AddItemToArray(rules,json);
        JNUM("id",r->id); JSTR("name",r->name); JBOOL("enabled",r->enabled);
        JNUM("priority",r->priority);
        if (r->startup) JBOOL("startup",true);
        if (r->offline) JBOOL("offline",true);
        if (r->duration) JNUM("durationMs",r->duration);
        if (r->delay) JNUM("delayMs",r->delay);
        if (r->cooldown) JNUM("cooldownMs",r->cooldown);
        cJSON_AddItemToObject(json,"when",node_to_json(r->tree,0));
        if (r->guard) cJSON_AddItemToObject(json,"guard",node_to_json(r->tree,r->guard));
        add_actions(cJSON_AddArrayToObject(json,"then"),r->actions,r->thenCount);
        if (r->elseCount) add_actions(cJSON_AddArrayToObject(json,"else"),r->actions+r->thenCount,r->elseCount);
    }
    return root;
}

static char *serialize(const PlConfig *cfg) {
    jsonAllocationFailed = false;
    cJSON *json = pl_config_to_json(cfg);
    char *data = cJSON_PrintUnformatted(json);
    cJSON_Delete(json);
    if (jsonAllocationFailed) {
        free(data);
        return NULL;
    }
    return data;
}
static void set_version(char *data, const uint8_t epoch[16], uint64_t revision, int slot) {
    uint8_t hash[32];
    mbedtls_sha256((const uint8_t *)data,strlen(data),hash,0);
    pl_hex(pl_version.hash,hash,sizeof hash);
    pl_hex(pl_version.epoch,epoch,16);
    pl_version.revision = revision;
    activeSlot = slot;
    free(canonical);
    canonical = data;
}

cJSON *pl_snapshot(void) {
    cJSON *json = cJSON_CreateObject();
    JSTR("epoch",pl_version.epoch);
    JNUM("revision",pl_version.revision);
    JSTR("hash",pl_version.hash);
    cJSON_AddItemToObject(json,"config",cJSON_CreateRaw(canonical));
    return json;
}

static const char *slot_name(int slot) { return slot ? "config1" : "config0"; }

static bool store(const char *data, const uint8_t epoch[16], uint64_t revision, int slot) {
    size_t length = strlen(data);
    uint32_t crc;
    if (length > PL_CONFIG_BYTES) return false;
    memcpy(record,"PL01",4);
    memset(record+4,0,4);
    memcpy(record+8,epoch,16);
    memcpy(record+24,&revision,8);
    memcpy(record+32,&(uint32_t){length},4);
    memcpy(record+RECORD_HEADER,data,length);
    crc = pl_crc32(record+8,length+RECORD_HEADER-8);
    memcpy(record+4,&crc,4);
    nvs_handle_t nvs;
    if (nvs_open("pinlink",NVS_READWRITE,&nvs) != ESP_OK) return false;
    bool ok = nvs_set_blob(nvs,slot_name(slot),record,length+RECORD_HEADER) == ESP_OK &&
              nvs_commit(nvs) == ESP_OK;
    nvs_close(nvs);
    return ok;
}

static bool read_slot(nvs_handle_t nvs, int slot, uint8_t epoch[16], uint64_t *revision, char **data) {
    size_t size = sizeof record;
    if (nvs_get_blob(nvs,slot_name(slot),record,&size) != ESP_OK || size <= RECORD_HEADER ||
        memcmp(record,"PL01",4)) return false;
    uint32_t crc, length;
    memcpy(&crc,record+4,4);
    memcpy(epoch,record+8,16);
    memcpy(revision,record+24,8);
    memcpy(&length,record+32,4);
    if (length != size-RECORD_HEADER || *revision > MAX_REVISION ||
        crc != pl_crc32(record+8,size-8)) return false;
    *data = malloc(length+1);
    if (!*data) return false;
    memcpy(*data,record+RECORD_HEADER,length);
    (*data)[length] = 0;
    return true;
}

bool pl_load_config(void) {
    nvs_handle_t nvs;
    uint8_t epoch[2][16];
    uint64_t revision[2] = {0};
    char *data[2] = {NULL,NULL};
    if (nvs_open("pinlink",NVS_READWRITE,&nvs) == ESP_OK) {
        for (int i = 0; i < 2; ++i) (void)read_slot(nvs,i,epoch[i],&revision[i],&data[i]);
        nvs_close(nvs);
    }
    int latest = revision[1] > revision[0] ? 1 : 0;
    for (int i = 0; i < 2; ++i) {
        int slot = latest ^ i;
        if (!data[slot]) continue;
        cJSON *root = pl_parse(data[slot],strlen(data[slot]));
        bool valid = root && pl_config_json(root,&staging) == PL_OK;
        cJSON_Delete(root);
        if (valid && pl_install(&pl_core,&staging,true)) {
            set_version(data[slot],epoch[slot],revision[slot],slot);
            free(data[slot ^ 1]);
            return true;
        }
    }
    free(data[0]); free(data[1]);
    return pl_reset_config();
}

PlError pl_commit(const cJSON *config, const char *expectedEpoch, uint64_t expectedRevision) {
    if (!expectedEpoch || strcmp(expectedEpoch,pl_version.epoch) || expectedRevision != pl_version.revision)
        return PL_REVISION_CONFLICT;
    PlError error = pl_config_json(config,&staging);
    if (error != PL_OK) return error;
    char *data = serialize(&staging);
    if (!data) return PL_RESOURCE_EXHAUSTED;
    if (strlen(data) > PL_CONFIG_BYTES || pl_version.revision == MAX_REVISION) {
        free(data);
        return PL_RESOURCE_EXHAUSTED;
    }
    if (!strcmp(data,canonical)) { free(data); return PL_OK; }
    uint8_t epoch[16];
    if (!pl_unhex(epoch,pl_version.epoch,16)) { free(data); return PL_STORAGE_ERROR; }
    if (!pl_install(&pl_core,&staging,false)) error = PL_HARDWARE_ERROR;
    else if (!store(data,epoch,pl_version.revision+1,activeSlot^1)) {
        cJSON *previous = pl_parse(canonical,strlen(canonical));
        if (!previous || pl_config_json(previous,&staging) != PL_OK ||
            !pl_install(&pl_core,&staging,false)) pl_critical(&pl_core);
        cJSON_Delete(previous);
        error = PL_STORAGE_ERROR;
    }
    if (error != PL_OK) { free(data); return error; }
    set_version(data,epoch,pl_version.revision+1,activeSlot^1);
    return PL_OK;
}

bool pl_reset_config(void) {
    nvs_handle_t nvs;
    if (nvs_open("pinlink",NVS_READWRITE,&nvs) != ESP_OK) return false;
    for (int i = 0; i < 2; ++i) {
        esp_err_t rc = nvs_erase_key(nvs,slot_name(i));
        if (rc != ESP_OK && rc != ESP_ERR_NVS_NOT_FOUND) {
            nvs_close(nvs);
            return false;
        }
    }
    const bool cleared = nvs_commit(nvs) == ESP_OK;
    nvs_close(nvs);
    if (!cleared) return false;
    uint8_t epoch[16];
    esp_fill_random(epoch,sizeof epoch);
    memset(&staging,0,sizeof staging);
    staging.reconnect = true;
    char *data = serialize(&staging);
    bool ok = data && pl_install(&pl_core,&staging,true) && store(data,epoch,0,0);
    if (ok) set_version(data,epoch,0,0);
    else free(data);
    return ok;
}
