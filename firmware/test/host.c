#include "config.h"
#include "remote_policy.h"
#include "wire.h"
#include "nvs.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

PlCore pl_core;
static PlCore *c = &pl_core;
static PlConfig cfg;
static int levels[PL_PINS], reads[PL_PINS];
static bool broken[PL_PINS], failWrite, failCommit;
static uint8_t slots[2][PL_CONFIG_BYTES+36];
static size_t sizes[2];

static bool configure(void *ctx, int pin, const PlPin *p) {
    (void)ctx; (void)pin; (void)p;
    return true;
}
static bool write_pin(void *ctx, int pin, const PlPin *p, int value) {
    (void)ctx; (void)p;
    if (failWrite) return false;
    levels[pin] = value;
    return true;
}
static bool read_pin(void *ctx, int pin, const PlPin *p, int *value, int *mv) {
    (void)ctx; (void)p;
    *value = *mv = reads[pin];
    return !broken[pin];
}

esp_err_t nvs_open(const char *name, nvs_open_mode_t mode, nvs_handle_t *out) {
    (void)name; (void)mode; *out = 1; return ESP_OK;
}
static unsigned slot(const char *key) { return key[strlen(key)-1] == '1'; }
esp_err_t nvs_set_blob(nvs_handle_t handle, const char *key, const void *data, size_t size) {
    (void)handle;
    if (failCommit) return ESP_FAIL;
    memcpy(slots[slot(key)],data,size); sizes[slot(key)] = size;
    return ESP_OK;
}
esp_err_t nvs_get_blob(nvs_handle_t handle, const char *key, void *data, size_t *size) {
    (void)handle;
    const size_t actual = sizes[slot(key)];
    if (!actual || *size < actual) return ESP_ERR_NVS_NOT_FOUND;
    memcpy(data,slots[slot(key)],actual); *size = actual;
    return ESP_OK;
}
esp_err_t nvs_erase_key(nvs_handle_t handle, const char *key) {
    (void)handle; sizes[slot(key)] = 0; return ESP_OK;
}
esp_err_t nvs_commit(nvs_handle_t handle) { (void)handle; return ESP_OK; }
void nvs_close(nvs_handle_t handle) { (void)handle; }
void esp_fill_random(void *dst, size_t count) {
    static uint8_t next = 0xb4;
    memset(dst,next++,count);
}
int mbedtls_sha256(const unsigned char *data, size_t length, unsigned char out[32], int sha224) {
    (void)sha224;
    uint32_t crc = pl_crc32(data,length);
    memset(out,0,32); memcpy(out,&crc,sizeof crc); return 0;
}

static void init(void) {
    memset(c,0,sizeof *c);
    memset(&cfg,0,sizeof cfg);
    memset(reads,0,sizeof reads); memset(levels,0,sizeof levels); memset(broken,0,sizeof broken);
    failCommit = failWrite = false;
    c->io = (PlIo){configure,write_pin,read_pin,NULL};
    for (int pin=0; pin<PL_PINS; ++pin) c->caps[pin] = pl_capability(pin,false);
    cfg.pins[19] = (PlPin){.mode=INPUT,.sample=10,.filter=1};
    cfg.pins[21] = cfg.pins[19];
    cfg.pins[23] = (PlPin){.mode=OUTPUT,.sample=10,.filter=1};
    cfg.pins[34] = (PlPin){.mode=ADC,.sample=10,.filter=1};
}
static PlAction set(int pin,int value) {
    return (PlAction){.type=SET,.count=1,.pins={pin},.values={value}};
}
static PlRule *rule(unsigned index, PlTest test, int pin) {
    if (cfg.count<=index) cfg.count=index+1;
    PlRule *r=&cfg.rules[index];
    *r=(PlRule){.id=index+1,.name="Test rule",.enabled=true,.nodes=1,.thenCount=1,.elseCount=1};
    r->tree[0]=(PlNode){.test=test,.pin=pin,.end=1};
    r->actions[0]=set(23,1);
    r->actions[1]=set(23,0);
    return r;
}
static void start(bool connected) {
    assert(pl_validate(&cfg,c->caps)==PL_OK);
    assert(pl_install(c,&cfg,true));
    pl_connect(c,connected,0);
    pl_tick(c,0);
}
static cJSON *fixture_json(const char *path) {
    FILE *file=fopen(path,"rb");
    assert(file);
    char text[4096];
    const size_t length=fread(text,1,sizeof text-1,file);
    fclose(file);
    text[length]=0;
    return pl_parse(text,length);
}
static cJSON *golden(void) {return fixture_json("protocol/fixtures/golden.json");}
static void framing(void) {
    cJSON *shared=golden();
    const char *message=pl_string(shared,"ping");
    const char *frame=pl_string(shared,"frame");
    uint8_t expected[20], bytes[PL_FRAME];
    PlReceiver receiver={0};
    assert(pl_unhex(expected,frame,20));
    assert(pl_frame(bytes,(const uint8_t *)message,strlen(message),7,0,20)==20);
    assert(!memcmp(expected,bytes,20));
    assert(pl_receive(&receiver,bytes,20,0)==WIRE_PENDING);
    assert(pl_receive(&receiver,bytes,20,1)==WIRE_PENDING);
    size_t length=pl_frame(bytes,(const uint8_t *)message,strlen(message),7,2,20);
    assert(pl_receive(&receiver,bytes,length,2)==WIRE_BAD);
    assert(pl_receive(&receiver,bytes,length,3)==WIRE_BAD);
    for (unsigned i=0;i<4;i++) {
        length=pl_frame(bytes,(const uint8_t *)message,strlen(message),7,i,20);
        assert(length>0);
        assert(pl_receive(&receiver,bytes,length,i)==(i==3?WIRE_COMPLETE:WIRE_PENDING));
    }
    assert(!strcmp(message,(const char *)receiver.data));
    assert(!pl_parse("{\"a\":1,\"a\":2}",13));
    assert(!pl_json_encoding((const uint8_t *)"\"\xc0\x80\"",4));
    assert(pl_crc32("123456789",9)==0xcbf43926);
    assert(pl_request_order(0,0)==REQUEST_OLD);
    assert(pl_request_order(0,7)==REQUEST_NEXT);
    assert(pl_request_order(7,7)==REQUEST_DUPLICATE);
    assert(pl_request_order(7,6)==REQUEST_OLD);
    assert(pl_request_order(7,65535)==REQUEST_NEXT);
    init();
    const cJSON *upgrade=pl_field(shared,"phase1");
    assert(pl_config_json(upgrade,&cfg)==PL_OK);
    cJSON *roundtrip=pl_config_to_json(&cfg);
    assert(cJSON_Compare(upgrade,roundtrip,true));
    cJSON_Delete(roundtrip);
    assert(cfg.sensors[0].type==DHT22_SENSOR && cfg.rules[0].tree[0].low==1260);
    PlRule example={0};
    assert(pl_rule_json(pl_field(shared,"buttonRule"),&example));
    assert(example.tree[0].pin==19 && example.actions[0].pins[0]==23);
    cJSON_Delete(shared);
}
static void digital(void) {
    init();
    PlRule *r=rule(0,HIGH,19);
    r->duration=30; r->delay=20; r->cooldown=70;
    cfg.pins[19].debounce=10;
    start(true);
    pl_tick(c,10);
    reads[19]=1; pl_tick(c,20); pl_tick(c,30); pl_tick(c,50);
    assert(levels[23]==0);
    pl_tick(c,60); pl_tick(c,79); assert(levels[23]==0);
    pl_tick(c,80); assert(levels[23]==1);
    reads[19]=0; pl_tick(c,90); pl_tick(c,100); assert(levels[23]==1);
    assert(c->history[(c->historySeq-1)%PL_HISTORY].outcome==SUPPRESSED);
    reads[19]=1; pl_tick(c,120); pl_tick(c,130); pl_tick(c,160); pl_tick(c,180);
    reads[19]=0; pl_tick(c,230); pl_tick(c,240); pl_tick(c,260);
    assert(levels[23]==0);
    reads[19]=1; pl_tick(c,330); pl_tick(c,340); pl_tick(c,370);
    reads[19]=0; pl_tick(c,380); pl_tick(c,390);
    assert(levels[23]==0);
}
static void analog(void) {
    init();
    PlRule *r=rule(0,ABOVE,34);
    r->tree[0].low=100;
    r->tree[0].hysteresis=10;
    start(true);
    reads[34]=100; pl_tick(c,10); assert(levels[23]==1);
    reads[34]=96; pl_tick(c,20); assert(levels[23]==1);
    reads[34]=89; pl_tick(c,30); assert(levels[23]==0);
    reads[34]=101; pl_tick(c,40); assert(levels[23]==1);
    broken[34]=true; pl_tick(c,50); assert(levels[23]==0);
    assert(c->history[(c->historySeq-1)%PL_HISTORY].outcome==FAULT);
    c->config.rules[0].tree[0].test=CROSS_ABOVE;
    broken[34]=false;
    pl_automation_reset(c);
    pl_tick(c,60); assert(levels[23]==0);
    reads[34]=80; pl_tick(c,70);
    reads[34]=110; pl_tick(c,80); assert(levels[23]==1);
}
static void radio_actions(void) {
    init();
    PlRule *reconnect = rule(0,CROSS_ABOVE,34);
    reconnect->tree[0].low = 500;
    reconnect->actions[0] = (PlAction){.type=BLE_RECONNECT};
    reconnect->elseCount = 0;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PAYLOAD);
    reconnect->offline = true;
    PlRule *disconnect = rule(1,FALLING,21);
    disconnect->actions[0] = (PlAction){.type=BLE_DISCONNECT};
    disconnect->elseCount = 0;
    disconnect->offline = true;
    disconnect->priority = 10;
    reads[21] = 1;
    start(false);
    assert(!c->linkAction);
    reads[34] = 500; pl_tick(c,10);
    assert(c->linkAction==BLE_RECONNECT && !c->owned);
    pl_tick(c,20); assert(!c->linkAction);
    pl_connect(c,true,20);
    assert(pl_manual(c,&reconnect->actions[0],20)==PL_INVALID_PAYLOAD);
    reads[21] = 0; pl_tick(c,30); assert(c->linkAction==BLE_DISCONNECT);
    reads[21] = 1; reads[34] = 0; pl_tick(c,40);
    reads[21] = 0; reads[34] = 500; pl_tick(c,50);
    assert(c->linkAction==BLE_DISCONNECT);
    assert(c->history[(c->historySeq-1)%PL_HISTORY].outcome==SUPPRESSED);
    cJSON *snapshot = pl_config_to_json(&cfg);
    assert(snapshot && pl_config_json(snapshot,&cfg)==PL_OK);
    assert(cfg.rules[0].actions[0].type==BLE_RECONNECT);
    assert(cfg.rules[1].actions[0].type==BLE_DISCONNECT);
    cJSON_Delete(snapshot);
}
static void compound(void) {
    init();
    PlRule *r=rule(0,AND,19);
    r->nodes=5; r->delay=20;
    r->tree[0]=(PlNode){.test=AND,.count=2,.end=5};
    r->tree[1]=(PlNode){.test=HIGH,.pin=21,.end=2};
    r->tree[2]=(PlNode){.test=OR,.count=2,.end=5};
    r->tree[3]=(PlNode){.test=RISING,.pin=19,.end=4};
    r->tree[4]=(PlNode){.test=ABOVE,.pin=34,.low=100,.end=5};
    start(true);
    reads[19]=1; pl_tick(c,10); pl_tick(c,30); assert(levels[23]==0);
    reads[21]=1; pl_tick(c,40); pl_tick(c,60); assert(levels[23]==0);
    reads[19]=0; pl_tick(c,70); reads[19]=1; pl_tick(c,80);
    reads[19]=0; pl_tick(c,90); pl_tick(c,100); assert(levels[23]==1);
    reads[34]=200; pl_tick(c,110); pl_tick(c,130);
    reads[34]=0; pl_tick(c,140); pl_tick(c,160); assert(levels[23]==0);
}
static void arbitration(void) {
    init();
    PlRule *a=rule(0,HIGH,19), *b=rule(1,HIGH,21);
    b->actions[0]=set(23,0);
    b->priority=9;
    start(true);
    reads[19]=reads[21]=1; pl_tick(c,10); assert(levels[23]==0);
    assert(c->history[(c->historySeq-1)%PL_HISTORY].outcome==SUPPRESSED);
    PlAction manual=set(23,1);
    assert(pl_manual(c,&manual,11)==PL_BUSY);
    assert(pl_override(c,23,10,11)==PL_OK);
    manual.type=PULSE; manual.width=40;
    assert(pl_manual(c,&manual,12)==PL_OK);
    assert(levels[23]==1);
    pl_tick(c,21); assert(levels[23]==0);
    pl_tick(c,60); assert(levels[23]==0);
    assert(pl_manual(c,&manual,60)==PL_BUSY);
    a->enabled=b->enabled=false;
    assert(pl_install(c,&cfg,false));
    manual.values[0]=0;
    manual.width=20;
    PlAction next=set(23,1);
    assert(pl_manual(c,&manual,61)==PL_OK);
    assert(pl_manual(c,&next,62)==PL_OK);
    pl_tick(c,100);
    assert(levels[23]==1);
    pl_connect(c,false,100); assert(levels[23]==0);
}
static void offline_and_overflow(void) {
    init();
    PlRule *r=rule(0,RISING,19);
    r->offline=true;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_MODE);
    cfg.pins[23].disconnect=AUTONOMOUS;
    r->delay=20;
    start(false);
    reads[19]=1; pl_tick(c,10); pl_tick(c,30); assert(levels[23]==1);
    reads[19]=0; pl_tick(c,40); reads[19]=1; pl_tick(c,50);
    r->enabled=false;
    assert(pl_install(c,&cfg,false)); pl_tick(c,80); assert(levels[23]==0);
    r->enabled=true; r->delay=60000;
    assert(pl_install(c,&cfg,true));
    for (unsigned i=1;i<70;i++) {reads[19]=i%2==0;pl_tick(c,100+i*10);}
    assert(c->critical && levels[23]==0);
    r->tree[0].pin=23;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PAYLOAD);
    r->tree[0].pin=19;
    cfg.pins[6]=cfg.pins[23];
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PIN);
}
static void recovery(void) {
    init();
    assert(pl_reset_config());
    cJSON *good=cJSON_Parse("{\"reconnect\":true,\"pins\":[{\"pin\":23,\"mode\":\"output\"}],\"rules\":[]}");
    assert(pl_commit(good,pl_version.epoch,1,NULL)==PL_REVISION_CONFLICT);
    assert(pl_commit(good,"stale epoch",0,NULL)==PL_REVISION_CONFLICT);
    assert(pl_commit(good,pl_version.epoch,0,NULL)==PL_OK && pl_version.revision==1);
    cJSON_ReplaceItemInObjectCaseSensitive(good,"reconnect",cJSON_CreateFalse());
    bool reconnectOnly = false;
    failCommit=true;
    assert(pl_commit(good,pl_version.epoch,1,&reconnectOnly)==PL_STORAGE_ERROR);
    assert(!reconnectOnly);
    assert(pl_version.revision==1 && c->config.reconnect);
    failCommit=false;
    levels[23]=1;
    assert(pl_commit(good,pl_version.epoch,1,&reconnectOnly)==PL_OK && pl_version.revision==2);
    assert(reconnectOnly && levels[23]==1 && !c->config.reconnect);
    slots[0][37]^=1;
    init();
    assert(pl_load_config());
    assert(pl_version.revision==1 && c->config.reconnect);
    assert(c->config.pins[23].mode==OUTPUT && levels[23]==0);

    char previousEpoch[sizeof pl_version.epoch];
    memcpy(previousEpoch,pl_version.epoch,sizeof previousEpoch);
    assert(pl_reset_config());
    assert(pl_version.revision==0 && strcmp(pl_version.epoch,previousEpoch));
    assert(pl_commit(good,previousEpoch,0,NULL)==PL_REVISION_CONFLICT);
    init();
    assert(pl_load_config());
    assert(pl_version.revision==0 && strcmp(pl_version.epoch,previousEpoch));
    assert(!c->config.pins[23].mode && !c->config.count && c->config.reconnect);
    cJSON_Delete(good);
}

static void guard_sequence_and_dry_run(void) {
    init();
    PlRule *r = rule(0,RISING,19);
    r->guard = 1;
    r->nodes = 2;
    r->thenCount = 2;
    r->elseCount = 0;
    r->tree[1] = (PlNode){.test=HIGH,.pin=21,.end=2};
    r->delay = 20;
    r->actions[1] = set(23,0);
    r->actions[1].delay = 20;
    reads[21] = 1;
    start(true);
    PlSample before[PL_PINS] = {0}, current[PL_PINS] = {0};
    before[19].valid = before[21].valid = true;
    before[21].value = 1;
    memcpy(current,before,sizeof current);
    current[19].value = 1;
    bool valid, edge;
    assert(!pl_simulate(r,NULL,current,&valid,&edge) && valid && !edge);
    assert(pl_simulate(r,before,current,&valid,&edge) && valid && edge);
    reads[19] = 1; pl_tick(c,10);
    reads[21] = 0; pl_tick(c,20);
    reads[21] = 1; pl_tick(c,30); assert(levels[23] == 0);
    reads[19] = 0; pl_tick(c,40);
    reads[19] = 1; pl_tick(c,50); pl_tick(c,70); assert(levels[23] == 1);
    pl_tick(c,89); assert(levels[23] == 1);
    pl_tick(c,90); assert(levels[23] == 0);
}

#include "clock_state.h"
#include "touch_state.h"
#include "rtc_codec.h"
#include "sensor_codec.h"
#include "remote_checks.h"
#include "transport_checks.h"
int main(void) {
    PlCalendarCursor cursor={0};
    assert(!pl_advance_minute(&cursor,2,100,1000,0,0)); // first observation
    assert(pl_advance_minute(&cursor,2,101,1001,1,0));
    assert(!pl_advance_minute(&cursor,2,101,1001,1,101));
    assert(!pl_advance_minute(&cursor,2,42,1002,0,101)); // repeated DST hour
    assert(!pl_advance_minute(&cursor,2,101,1061,0,101));
    assert(pl_advance_minute(&cursor,2,102,1062,0,101));
    assert(!pl_advance_minute(&cursor,3,202,1063,0,101)); // timezone edit
    assert(pl_advance_minute(&cursor,3,263,1064,0,101)); // spring gap
    assert(!pl_advance_minute(&cursor,3,300,1101,0,101)); // no catch-up
    cursor=(PlCalendarCursor){0};
    assert(!pl_advance_minute(&cursor,3,261,1062,0,263));
    assert(!pl_advance_minute(&cursor,3,262,1063,0,263));
    PlClock clock = {0};
    const uint64_t epoch = UINT64_C(1800000000000);
    assert(!pl_time_valid(&clock,10,1));
    assert(!pl_clock_offer(&clock,10,100,100,false));
    assert(!pl_clock_offer(&clock,10,epoch,5001,false));
    assert(pl_clock_offer(&clock,10,epoch,100,false));
    assert(!pl_clock_offer(&clock,100,epoch,100,false));
    assert(pl_time_valid(&clock,3600009,1));
    assert(!pl_time_valid(&clock,3600010,1));
    assert(!pl_clock_offer(&clock,3600010,epoch,100,false));
    assert(clock.discrepancy && !pl_time_valid(&clock,3600010,24));
    assert(pl_clock_offer(&clock,3600010,epoch,100,true));
    assert(!pl_transfer_confirmed(0,100,1200));
    assert(!pl_transfer_confirmed(200,100,1200));
    assert(!pl_transfer_confirmed(100,200,1199));
    assert(pl_transfer_confirmed(100,200,1200));
    assert(!pl_transfer_confirmed(100,28000,30101));
    pl_json_init();
    radio_actions();
    framing();
    digital();
    analog();
    compound();
    arbitration();
    offline_and_overflow();
    guard_sequence_and_dry_run();
    init();
    cfg.pins[23].disconnect = AUTONOMOUS;
    PlRule *connected = rule(0,PHONE_CONNECTED,0);
    connected->elseCount = 0;
    PlRule *disconnected = rule(1,PHONE_DISCONNECTED,0);
    disconnected->elseCount = 0;
    assert(pl_validate(&cfg,c->caps) == PL_INVALID_PAYLOAD);
    disconnected->offline = true;
    start(false);
    assert(c->historySeq == 0 && levels[23] == 0);
    pl_connect(c,true,20);
    pl_tick(c,20);
    assert(c->historySeq == 2 && levels[23] == 1);
    pl_connect(c,true,25);
    pl_tick(c,25);
    assert(c->historySeq == 2);
    pl_connect(c,false,30);
    assert(levels[23] == 0);
    pl_tick(c,30);
    assert(c->historySeq == 4 && levels[23] == 1);
    pl_tick(c,40);
    assert(c->historySeq == 4);
    init();
    const int additional[] = {4,13,14};
    for (unsigned i=0; i<sizeof additional/sizeof additional[0]; ++i) {
        const int pin = additional[i];
        assert(c->caps[pin].input && c->caps[pin].output && c->caps[pin].pull &&
               !c->caps[pin].adc && !c->caps[pin].reason);
    }
    cfg.pins[2] = cfg.pins[23];
    assert(pl_validate(&cfg,c->caps) == PL_INVALID_PIN);
    cfg.pins[2].mode = UNUSED;
    cfg.pins[34] = cfg.pins[23];
    assert(pl_validate(&cfg,c->caps) == PL_INVALID_MODE);
    cfg.pins[34] = cfg.pins[19];
    cfg.pins[34].pull = PULL_UP;
    assert(pl_validate(&cfg,c->caps) == PL_INVALID_MODE);
    cfg.pins[34].pull = FLOATING;
    c->caps[23].input = false;
    assert(pl_validate(&cfg,c->caps) == PL_OK);
    cfg.pins[23].mode = INPUT;
    assert(pl_validate(&cfg,c->caps) == PL_INVALID_MODE);
    init();
    cfg.pins[18] = (PlPin){.mode=PWM,.sample=100,.filter=1,.frequency=5,.resolution=8};
    assert(pl_validate(&cfg,c->caps) == PL_INVALID_PAYLOAD);
    cfg.pins[18].resolution = 14;
    assert(pl_validate(&cfg,c->caps) == PL_OK);
    init();
    cfg.pins[23].maxOnSeconds = 1;
    cfg.pins[23].disconnect = HOLD;
    cfg.pins[23].safe = 1;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PAYLOAD);
    cfg.pins[23].safe = 0;
    start(true);
    PlAction on = set(23,1);
    assert(pl_manual(c,&on,10)==PL_OK);
    assert(pl_manual(c,&on,990)==PL_OK);
    pl_connect(c,false,995);
    pl_tick(c,1009); assert(levels[23]==1);
    pl_tick(c,1010); assert(levels[23]==0);
    pl_connect(c,true,1100);
    assert(pl_manual(c,&on,1110)==PL_OK);
    on.type=PULSE; on.width=2000;
    assert(pl_manual(c,&on,1200)==PL_OK);
    pl_tick(c,2110); assert(levels[23]==0);
    pl_tick(c,3200); assert(levels[23]==0);
    init();
    PlRule *scheduled=rule(0,HIGH,19);
    scheduled->elseCount=0;
    scheduled->tree[0]=(PlNode){.test=INTERVAL,.low=10,.end=1};
    start(true);
    pl_tick(c,9999); assert(!levels[23]);
    pl_tick(c,10000); assert(levels[23]);
    scheduled->tree->high=1380; scheduled->tree->hysteresis=60;
    start(true);
    pl_tick(c,10000); assert(!levels[23]);
    c->clockValid=true; c->minute=30;
    pl_tick(c,20000); assert(levels[23]);
    scheduled->delay=1000;
    start(true);
    c->clockValid=true; c->minute=59;
    pl_tick(c,10000); assert(!levels[23] && c->timers[0].used);
    c->minute=60;
    pl_tick(c,11000); assert(!levels[23] && !c->timers[0].used);
    c->minute=1380;
    pl_tick(c,20000); assert(!levels[23]);
    pl_tick(c,21000); assert(levels[23]);
    scheduled->delay=0;
    scheduled->tree[0]=(PlNode){.test=CALENDAR,.pin=127,.low=1080,.end=1};
    start(true);
    c->clockValid=true;
    c->calendarDue=1;
    pl_tick(c,20); assert(levels[23] && !c->calendarDue);
    scheduled->tree->high=25*512+2*32+29;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PAYLOAD);
    init();
    cfg.pins[23].driver=RELAY_MODULE;
    cfg.pins[23].invert=true;
    cfg.pins[23].minSwitchMs=500;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PAYLOAD);
    cfg.pins[23].maxOnSeconds=1;
    start(true);
    PlAction relay=set(23,1);
    assert(pl_manual(c,&relay,50)==PL_BUSY);
    assert(pl_manual(c,&relay,500)==PL_OK);
    pl_tick(c,1500);
    assert(c->outputs[23].value==0);
    assert(pl_manual(c,&relay,1510)==PL_BUSY);
    PlPin soil={.driver=SOIL_MODULE,.zero=3500,.full=1500};
    assert(pl_percent(&soil,2500)==50 && pl_percent(&soil,3900)==0);
    soil.full=soil.zero;
    assert(pl_percent(&soil,2500)==-1);
    init(); start(true);
    assert(pl_countdown(c,23,1,500,TIMER_RESTART,0)==PL_OK);
    assert(pl_countdown(c,23,1,100,TIMER_IGNORE,50)==PL_OK);
    assert(pl_countdown(c,23,1,300,TIMER_EXTEND,100)==PL_OK);
    assert(pl_countdown(c,23,1,0,TIMER_PAUSE,200)==PL_OK);
    assert(c->outputs[23].pausedMs==600 && !levels[23]);
    assert(pl_countdown(c,23,1,0,TIMER_RESUME,1000)==PL_OK);
    pl_tick(c,1599); assert(levels[23]);
    pl_tick(c,1600); assert(!levels[23]);
    assert(pl_countdown(c,23,1,500,TIMER_RESTART,1700)==PL_OK);
    pl_connect(c,false,1750);
    assert(levels[23] && c->outputs[23].timed);
    pl_tick(c,2199); assert(levels[23]);
    pl_tick(c,2200); assert(!levels[23] && !c->outputs[23].timed);
    // Reconnection does not restart the deadline.
    pl_connect(c,true,2300);
    assert(pl_countdown(c,23,1,500,TIMER_RESTART,2400)==PL_OK);
    pl_connect(c,false,2450);
    pl_connect(c,true,2600);
    pl_tick(c,2899); assert(levels[23]);
    pl_tick(c,2900); assert(!levels[23]);
    // A paused timer is cancelled safely on disconnect.
    assert(pl_countdown(c,23,1,500,TIMER_RESTART,3000)==PL_OK);
    assert(pl_countdown(c,23,1,0,TIMER_PAUSE,3100)==PL_OK);
    pl_connect(c,false,3200); assert(!levels[23] && !c->outputs[23].timed);
    // A timed LOW must never restore HIGH after a disconnect.
    pl_connect(c,true,3300);
    PlAction high=set(23,1);
    assert(pl_manual(c,&high,3400)==PL_OK);
    assert(pl_countdown(c,23,0,500,TIMER_RESTART,3500)==PL_OK);
    pl_connect(c,false,3600);
    pl_tick(c,4000); assert(!levels[23] && !c->outputs[23].timed);
    init();
    cfg.rtc=1; cfg.busKhz=400; cfg.sda=18; cfg.scl=22;
    assert(pl_validate(&cfg,c->caps)==PL_OK);
    cfg.sda=23;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PIN);
    cfg.sda=27;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PIN);
    uint8_t date[]={0,0,0,2,1,1,0x24};
    assert(pl_rtc_decode(date,0)==UINT64_C(1704067200000));
    assert(!pl_rtc_decode(date,128));
    date[0]=128; assert(!pl_rtc_decode(date,0));
    date[0]=0; date[4]=pl_bcd(29); date[5]=2;
    assert(pl_rtc_decode(date,0));
    date[6]=0x25; assert(!pl_rtc_decode(date,0));
    init();
    cfg.pins[18]=(PlPin){.mode=PWM,.driver=SERVO_MODULE,.frequency=50,.resolution=14,
        .zero=1000,.full=2000,.travel=120,.safe=-1,.maxOnSeconds=3,.sample=100,.filter=1};
    start(true);
    PlAction move={.type=DUTY,.count=1,.pins={18},.values={60}};
    assert(pl_manual(c,&move,10)==PL_INVALID_MODE);
    move.angle=true;
    assert(pl_manual(c,&move,10)==PL_OK && pl_servo_us(&cfg.pins[18],60)==1500);
    move.values[0]=121;
    assert(pl_manual(c,&move,20)==PL_INVALID_MODE);
    move.values[0]=0;
    assert(pl_manual(c,&move,25)==PL_OK);
    pl_tick(c,3010); assert(c->outputs[18].value==-1);
    init();
    cfg.sensors[0]=(PlSensor){.name="Room",.type=BME_SENSOR,.a=18,.b=22,.address=118,.interval=2000};
    cfg.sensors[1]=cfg.sensors[0];
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PIN);
    cfg.sensors[1].type=BH_SENSOR; cfg.sensors[1].address=35;
    assert(pl_validate(&cfg,c->caps)==PL_OK);
    cfg.sensors[2]=(PlSensor){.name="Range",.type=HCSR04,.a=18,.b=35,.interval=200};
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PIN);
    cfg.sensors[2].a=25;
    PlRule *heat=rule(0,ABOVE,PL_PINS);
    heat->tree[0].low=1250;
    start(true);
    c->readings[0]=(PlReading){.valid=true,.sampled=5,.values={200}};
    pl_tick(c,5); assert(!levels[23]);
    c->readings[0].values[0]=260;
    pl_tick(c,10); assert(levels[23]);
    pl_tick(c,8000); assert(!levels[23]);
    uint8_t packet[]={2,0,0,250,252};
    assert(pl_dht(packet,true,&c->readings[0]) && c->readings[0].values[0]==250);
    packet[1]=1; assert(!pl_dht(packet,true,&c->readings[0]));
    init();
    cfg.pins[18]=cfg.pins[23];
    PlRule *follow=rule(0,RISING,18);
    follow->tree[0].count=255;
    start(true);
    PlAction activate=set(18,1);
    assert(pl_manual(c,&activate,5)==PL_OK);
    pl_tick(c,10); assert(levels[23]);
    PlRule *cycle=rule(1,HIGH,23);
    cycle->tree[0].count=255;
    cycle->actions[0]=set(18,1); cycle->elseCount=0;
    assert(pl_validate(&cfg,c->caps)==PL_INVALID_PAYLOAD);
    init();
    PlRule *scale=rule(0,ABOVE,34);
    scale->tree[0].count=64; // multiply by two
    scale->tree[0].low=300;
    start(true);
    reads[34]=160; pl_tick(c,10); assert(levels[23]);
    init();
    cfg.pins[23].maxOnSeconds=1;
    PlRule *repeat=rule(0,HIGH,19);
    repeat->tree[0]=(PlNode){.test=INTERVAL,.low=1,.end=1};
    repeat->elseCount=0;
    start(true);
    pl_tick(c,1000); assert(levels[23]);
    pl_tick(c,2000); assert(!levels[23]);
    assert(c->history[(c->historySeq-1)%PL_HISTORY].outcome==SUPPRESSED);
    pl_tick(c,3000); assert(levels[23]);
    PlReading measured={0};
    assert(!pl_echo(-1,&measured));
    assert(pl_echo(5800,&measured) && measured.values[DISTANCE]==1000);
    uint8_t trim[26]={0}, humidity[7]={0}, rawData[]={0x65,0x5a,0xc0,0x7e,0xed,0,0,1};
    int coefficients[]={27504,26435,-1000,36477,-10685,3024,2855,140,-7,15500,-14600,6000};
    for (unsigned i=0;i<12;i++) {
        trim[i*2]=(uint8_t)coefficients[i];
        trim[i*2+1]=(uint16_t)coefficients[i]>>8;
    }
    assert(pl_bme_compensate(trim,humidity,rawData,&measured));
    assert(measured.values[TEMPERATURE]==251 && measured.values[PRESSURE]==10065);
    PlTouch touch={0};
    for (unsigned t=0;t<1600;t+=20) assert(!pl_touch_sample(&touch,t,1000));
    assert(touch.count==80 && touch.baseline==1000);
    for (unsigned t=1600;t<2600;t+=20) assert(!pl_touch_sample(&touch,t,t<1700?700:830));
    for (unsigned t=2600;t<2680;t+=20) assert(!pl_touch_sample(&touch,t,1000));
    assert(pl_touch_sample(&touch,2680,1000)==1000);
    for (unsigned t=2700;t<3100;t+=20) assert(!pl_touch_sample(&touch,t,700));
    for (unsigned t=9500;t<9800;t+=20) assert(!pl_touch_sample(&touch,t,1000));
    for (unsigned t=9800;t<15800;t+=20) assert(!pl_touch_sample(&touch,t,700));
    for (unsigned t=15800;t<15880;t+=20) assert(!pl_touch_sample(&touch,t,1000));
    assert(pl_touch_sample(&touch,15880,1000)==6000);
    assert(!pl_touch_sample(&touch,15900,0) && touch.waitRelease);
    recovery();
    memset(c,0,sizeof *c);
    Grant g={.mask=WRITE_STATE|WRITE_TIMED,.high=1,.seconds=20,.interval=3};
    assert(!pl_grant_valid(c,23,g));
    c->config.pins[23].mode=OUTPUT;
    assert(pl_remote_allowed(c,23,g,WRITE_STATE,1,3000));
    assert(!pl_remote_allowed(c,23,g,WRITE_STATE,1,2999));
    assert(!pl_remote_allowed(c,23,g,WRITE_TIMED,21,3000));
    assert(!pl_remote_allowed(c,23,g,CANCEL_TIMED,0,3000));
    c->owned=1ULL<<23;
    assert(!pl_remote_allowed(c,23,g,WRITE_STATE,1,3000));
    c->config.sensors[0].type=DS18_SENSOR;
    assert(pl_grant_valid(c,40,(Grant){.mask=1<<TEMPERATURE}));
    assert(!pl_grant_valid(c,40,(Grant){.mask=1<<HUMIDITY}));
    assert(!pl_private(1,1,2,1) && !pl_private(1,-1,1,-1) && pl_private(1,1,1,1));
    assert(!pl_fresh(3,3,0,0) && !pl_fresh(2,3,1,0) && pl_fresh(2,3,1,1));
    assert(!pl_token_format("1234:abcdefghijklmnopqrstu/anything"));
    PlAction notification={.type=SEND_NOTIFICATION};
    assert(pl_validate_action(&c->config,&notification)==PL_OK);
    notification.values[0]=8;
    assert(pl_validate_action(&c->config,&notification)==PL_INVALID_PAYLOAD);
    remote_checks();
    adapter_checks();
    puts("PinLink host checks passed (simulated GPIO, monotonic clock and NVS).");
    return 0;
}
