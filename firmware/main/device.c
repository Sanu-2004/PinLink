#include "device.h"
#include "network.h"
#include "remote.h"
#include "clock_state.h"
#include "rtc_codec.h"
#include "driver/i2c.h"
#include <sys/time.h>
#include <time.h>
#include "wire.h"
#include "bootloader_random.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "driver/touch_pad.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_log.h"
#include "esp_random.h"
#include "esp_system.h"
#include "esp_heap_caps.h"
#include "esp_timer.h"
#include "freertos/task.h"
#include "mbedtls/md.h"
#include "nvs_flash.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

PlCore pl_core;
QueueHandle_t pl_requests;
char pl_device_id[33], pl_device_name[13], pl_boot_id[17];
uint8_t pl_radio_address[6];
static uint8_t secret[32], owner[7];
static uint8_t sessionKey[32];
enum { RESET_FACTORY = 1, RESET_BLUETOOTH = 2 };
static bool owned;
static uint8_t resetPending;
static nvs_handle_t identity;
static adc_oneshot_unit_handle_t adc;
static adc_cali_handle_t calibration;
static int8_t pwmSlots[PL_PINS];
static bool pwmRoutes[PL_PINS];
static char *lastReply;
static uint16_t lastId;
static uint32_t generation, eventSeq, historySent, lastChanged;
static uint64_t heartbeat, authAfter, authDeadline;
static unsigned authFailures;
static bool challenge, authenticated, inputEvents, ruleEvents;
static char nonceClient[65], nonceServer[65];
static uint64_t transferArmed, timeProbe;
static PlClock wall;
static bool clockEvents, rtcSource, rtcHealthy, networkSource, networkConflict;
static uint64_t rtcAt, rtcSample, rtcNext;
static const char *const zones[] = {"UTC0","IST-5:30","EST5EDT,M3.2.0,M11.1.0",
    "GMT0BST,M3.5.0/1,M10.5.0/2","PST8PDT,M3.2.0,M11.1.0"};
typedef struct {
    PlRule rule;
    PlReading sensors[PL_SENSORS], prior[PL_SENSORS];
    PlSample inputs[PL_PINS], previous[PL_PINS];
} Simulation;
static const char *tag = "PinLink";

#ifndef PL_ONBOARD_LED_ACTIVE_LEVEL
#define PL_ONBOARD_LED_ACTIVE_LEVEL 1
#endif
_Static_assert(PL_ONBOARD_LED_ACTIVE_LEVEL >= -1 && PL_ONBOARD_LED_ACTIVE_LEVEL <= 1,
               "Set onboard LED active level to 0, 1 or -1 (disabled)");
static const gpio_num_t onboardLed = GPIO_NUM_2;
enum { onboardLedMs = 2000 };

static bool has_onboard_led(void) {
    return PL_ONBOARD_LED_ACTIVE_LEVEL >= 0 && PL_TOUCH_GPIO != onboardLed &&
           PL_STATUS_GPIO != onboardLed;
}

static void release_onboard_led(void) {
    (void)gpio_set_direction(onboardLed,GPIO_MODE_DISABLE);
    (void)gpio_set_pull_mode(onboardLed,GPIO_FLOATING);
}

// GPIO2 is reserved for the onboard LED. Configure it only after boot.
// The authenticated two-second LED test temporarily takes precedence.
static void onboard_status_tick(uint64_t now, bool testing) {
    static bool configured;
    static int previous = -1;
    if (!has_onboard_led() || testing) {
        configured = false;
        previous = -1;
        return;
    }
    const char *state = pl_ble_state();
    unsigned phase = (unsigned)(now % 2000);
    bool lit;
    if (pl_core.critical || !strcmp(state,"ERROR")) {
        // Three short flashes every two seconds.
        lit = phase < 100 || (phase >= 200 && phase < 300) ||
              (phase >= 400 && phase < 500);
    } else if (authenticated) {
        lit = true;
    } else if (!strcmp(state,"PAIRING_ADVERTISING")) {
        lit = (now % 600) < 300;
    } else if (!strcmp(state,"CONNECTING") || !strcmp(state,"AUTHENTICATING")) {
        lit = phase < 100 || (phase >= 200 && phase < 300);
    } else {
        lit = phase < 80;
    }
    int level = lit ? PL_ONBOARD_LED_ACTIVE_LEVEL : 1-PL_ONBOARD_LED_ACTIVE_LEVEL;
    if (!configured) {
        if (gpio_set_pull_mode(onboardLed,GPIO_FLOATING) != ESP_OK ||
            gpio_set_level(onboardLed,level) != ESP_OK ||
            gpio_set_direction(onboardLed,GPIO_MODE_OUTPUT) != ESP_OK) return;
        configured = true;
        previous = level;
    } else if (previous != level && gpio_set_level(onboardLed,level) == ESP_OK) {
        previous = level;
    }
}

static const char *test_onboard_led(const cJSON *payload,cJSON **result,uint64_t now,
                                    uint64_t *until) {
    if (!has_onboard_led()) return "INVALID_MODE";
    if (payload->child) return "INVALID_PAYLOAD";
    if (*until || pl_core.critical) return "BUSY";
    const int level = PL_ONBOARD_LED_ACTIVE_LEVEL;
    if (gpio_set_pull_mode(onboardLed,GPIO_FLOATING) != ESP_OK ||
        gpio_set_level(onboardLed,level) != ESP_OK ||
        gpio_set_direction(onboardLed,GPIO_MODE_INPUT_OUTPUT) != ESP_OK ||
        gpio_get_level(onboardLed) != level) {
        release_onboard_led();
        return "HARDWARE_ERROR";
    }
    *until = now+onboardLedMs;
    *result = cJSON_CreateObject();
    cJSON_AddNumberToObject(*result,"pin",onboardLed);
    cJSON_AddNumberToObject(*result,"level",level);
    cJSON_AddNumberToObject(*result,"durationMs",onboardLedMs);
    return NULL;
}

uint64_t pl_now(void) { return esp_timer_get_time()/1000; }

static int adc_channel(int pin) {
    switch (pin) {
    case 36: return ADC_CHANNEL_0;
    case 39: return ADC_CHANNEL_3;
    case 32: return ADC_CHANNEL_4;
    case 33: return ADC_CHANNEL_5;
    case 34: return ADC_CHANNEL_6;
    case 35: return ADC_CHANNEL_7;
    default: return -1;
    }
}

static bool hw_configure(void *ctx, int pin, const PlPin *p) {
    (void)ctx;
    if (pwmSlots[pin] >= 0) {
        if (pwmRoutes[pin]) (void)ledc_stop(LEDC_LOW_SPEED_MODE,pwmSlots[pin],0);
        pwmSlots[pin] = -1;
        pwmRoutes[pin] = false;
    }
    if (gpio_reset_pin(pin) != ESP_OK || gpio_set_pull_mode(pin,GPIO_FLOATING) != ESP_OK)
        return false;
    if (p->mode == ADC) {
        adc_oneshot_chan_cfg_t setup = {.atten=ADC_ATTEN_DB_12,.bitwidth=ADC_BITWIDTH_12};
        return adc && adc_oneshot_config_channel(adc,adc_channel(pin),&setup) == ESP_OK;
    }
    if (p->mode == INPUT) {
        return gpio_set_direction(pin,GPIO_MODE_INPUT) == ESP_OK &&
               (!p->pull || gpio_set_pull_mode(pin,p->pull == PULL_UP ? GPIO_PULLUP_ONLY :
                                                                     GPIO_PULLDOWN_ONLY) == ESP_OK);
    }
    if (p->mode == PWM) {
        unsigned used = 0;
        for (int i = 0; i < PL_PINS; ++i) if (pwmSlots[i] >= 0) used |= 1u << pwmSlots[i];
        for (int slot = 0; slot < 4; ++slot) {
            if (used & (1u<<slot)) continue;
            ledc_timer_config_t setup = {.speed_mode=LEDC_LOW_SPEED_MODE,.duty_resolution=p->resolution,
                .timer_num=slot,.freq_hz=p->frequency,.clk_cfg=LEDC_USE_APB_CLK};
            if (ledc_timer_config(&setup) != ESP_OK) return false;
            pwmSlots[pin] = slot;
            return true;
        }
        return false;
    }
    return true;
}

static bool hw_write(void *ctx, int pin, const PlPin *p, int value) {
    (void)ctx;
    if (value < 0) {
        if (pwmRoutes[pin]) {
            if (ledc_stop(LEDC_LOW_SPEED_MODE,pwmSlots[pin],0) != ESP_OK ||
                gpio_reset_pin(pin) != ESP_OK) return false;
            pwmRoutes[pin] = false;
        }
        return gpio_set_pull_mode(pin,GPIO_FLOATING) == ESP_OK &&
               gpio_set_direction(pin,GPIO_MODE_DISABLE) == ESP_OK;
    }
    if (p->mode == OUTPUT)
        return gpio_set_level(pin,value != p->invert) == ESP_OK &&
               gpio_set_direction(pin,GPIO_MODE_OUTPUT) == ESP_OK;
    const int slot = pwmSlots[pin];
    if (slot < 0) return false;
    uint32_t duty = ((1u << p->resolution)*(uint32_t)value+500)/1000;
    if (p->driver==SERVO_MODULE) {
        unsigned us=pl_servo_us(p,value);
        if (!us) return false;
        duty=((1u<<p->resolution)*us+10000)/20000;
    }
    if (!pwmRoutes[pin]) {
        ledc_channel_config_t setup = {.gpio_num=pin,.speed_mode=LEDC_LOW_SPEED_MODE,.channel=slot,
            .intr_type=LEDC_INTR_DISABLE,.timer_sel=slot,.duty=duty,.flags.output_invert=p->invert};
        if (ledc_channel_config(&setup) != ESP_OK) return false;
        pwmRoutes[pin] = true;
        return true;
    }
    return ledc_set_duty(LEDC_LOW_SPEED_MODE,slot,duty) == ESP_OK &&
           ledc_update_duty(LEDC_LOW_SPEED_MODE,slot) == ESP_OK;
}

static bool hw_read(void *ctx, int pin, const PlPin *p, int *raw, int *mv) {
    (void)ctx;
    if (p->mode == INPUT) {
        *raw = gpio_get_level(pin);
        return true;
    }
    if (!adc || adc_oneshot_read(adc,adc_channel(pin),raw) != ESP_OK) return false;
    if (calibration && adc_cali_raw_to_voltage(calibration,*raw,mv) != ESP_OK) *mv = -1;
    return true;
}
static void init_gpio(void) {
    const adc_oneshot_unit_init_cfg_t unit = {.unit_id=ADC_UNIT_1};
    if (adc_oneshot_new_unit(&unit,&adc) == ESP_OK) {
        adc_cali_line_fitting_efuse_val_t efuse;
        const adc_cali_line_fitting_config_t cfg = {.unit_id=ADC_UNIT_1,.atten=ADC_ATTEN_DB_12,
                                                   .bitwidth=ADC_BITWIDTH_12,.default_vref=0};
        if (adc_cali_scheme_line_fitting_check_efuse(&efuse) == ESP_OK &&
            efuse != ADC_CALI_LINE_FITTING_EFUSE_VAL_DEFAULT_VREF)
            (void)adc_cali_create_scheme_line_fitting(&cfg,&calibration);
    }
    memset(pwmSlots,-1,sizeof pwmSlots);
    for (int pin = 0; pin < PL_PINS; ++pin) {
        pl_core.caps[pin] = pl_capability(pin,calibration != NULL);
        if (!adc) pl_core.caps[pin].adc = false;
    }
    pl_core.io = (PlIo){hw_configure,hw_write,hw_read,NULL};
}

static bool load_identity(void) {
    uint8_t id[16], boot[8];
    size_t size = sizeof id;
    if (nvs_open("identity",NVS_READWRITE,&identity) != ESP_OK) return false;
    const esp_err_t legacyKey = nvs_erase_key(identity,"key");
    if (legacyKey != ESP_ERR_NVS_NOT_FOUND &&
        (legacyKey != ESP_OK || nvs_commit(identity) != ESP_OK)) return false;
    if (nvs_get_u8(identity,"reset_pending",&resetPending) != ESP_OK) resetPending = 0;
    if (nvs_get_blob(identity,"id",id,&size) != ESP_OK || size != sizeof id) {
        esp_fill_random(id,sizeof id);
        if (nvs_set_blob(identity,"id",id,sizeof id) != ESP_OK || nvs_commit(identity) != ESP_OK)
            return false;
    }
    size = sizeof pl_radio_address;
    if (nvs_get_blob(identity,"radio",pl_radio_address,&size) != ESP_OK ||
        size != sizeof pl_radio_address || (pl_radio_address[5] & 0xc0) != 0xc0 ||
        (pl_radio_address[0] & 3) != 1) {
        esp_fill_random(pl_radio_address,sizeof pl_radio_address);
        // Random static address. Ensure the random bits contain a zero and a one.
        pl_radio_address[0] = (pl_radio_address[0] & 0xfc) | 1;
        pl_radio_address[5] |= 0xc0;
        if (nvs_set_blob(identity,"radio",pl_radio_address,sizeof pl_radio_address) != ESP_OK ||
            nvs_commit(identity) != ESP_OK) return false;
    }
    pl_hex(pl_device_id,id,sizeof id);
    snprintf(pl_device_name,sizeof pl_device_name,"PinLink-%.4s",pl_device_id);
    esp_fill_random(boot,sizeof boot);
    pl_hex(pl_boot_id,boot,sizeof boot);
    size = sizeof owner;
    owned = nvs_get_blob(identity,"owner",owner,&size) == ESP_OK && size == sizeof owner;
    if (owned) pl_ble_owner(owner);
    return true;
}

static bool derive(uint8_t digest[32], const char *role) {
    char message[192];
    snprintf(message,sizeof message,"PL1|%s|%s|%s|%s",role,pl_device_id,nonceClient,nonceServer);
    return mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256),secret,sizeof secret,
                           (const uint8_t *)message,strlen(message),digest) == 0;
}

static bool proof(char out[65], const char *role) {
    uint8_t digest[32];
    if (!derive(digest,role)) return false;
    pl_hex(out,digest,32);
    return true;
}

static bool constant_equal(const char *expected,const char *value) {
    uint8_t decoded[32];
    if (!pl_unhex(decoded,value,sizeof decoded)) return false;
    unsigned diff = 0;
    for (unsigned i = 0; i < 64; ++i) diff |= (uint8_t)expected[i] ^ (uint8_t)value[i];
    return diff == 0;
}

static const char macField[] = ",\"mac\":\"";
#define MAC_SUFFIX (sizeof macField - 1 + 64 + 2)
static bool signing_tag(char tagHex[65], const char *direction, const char *text, size_t prefix) {
    mbedtls_md_context_t ctx;
    uint8_t tagBytes[32];
    mbedtls_md_init(&ctx);
    const bool ok = !mbedtls_md_setup(&ctx,mbedtls_md_info_from_type(MBEDTLS_MD_SHA256),1) &&
        !mbedtls_md_hmac_starts(&ctx,sessionKey,sizeof sessionKey) &&
        !mbedtls_md_hmac_update(&ctx,(const uint8_t *)direction,strlen(direction)) &&
        !mbedtls_md_hmac_update(&ctx,(const uint8_t *)text,prefix) &&
        !mbedtls_md_hmac_update(&ctx,(const uint8_t *)"}",1) &&
        !mbedtls_md_hmac_finish(&ctx,tagBytes);
    mbedtls_md_free(&ctx);
    if (ok) pl_hex(tagHex,tagBytes,sizeof tagBytes);
    return ok;
}

static bool signed_command(const char *text) {
    const size_t length = strlen(text);
    if (length <= MAC_SUFFIX) return false;
    const size_t prefix = length-MAC_SUFFIX;
    const char *suffix = text+prefix;
    if (memcmp(suffix,macField,sizeof macField-1) || strcmp(text+length-2,"\"}")) return false;
    char supplied[65], expected[65];
    memcpy(supplied,suffix+sizeof macField-1,64);
    supplied[64] = 0;
    return signing_tag(expected,"request|",text,prefix) && constant_equal(expected,supplied);
}

static char *signed_reply(char *text) {
    if (!text) return NULL;
    const size_t prefix = strlen(text)-1;
    char tagHex[65];
    if (prefix+MAC_SUFFIX > PL_MESSAGE || !signing_tag(tagHex,"reply|",text,prefix)) {
        free(text);
        return NULL;
    }
    char *signedText = realloc(text,prefix+MAC_SUFFIX+1);
    if (!signedText) {
        free(text);
        return NULL;
    }
    snprintf(signedText+prefix,MAC_SUFFIX+1,"%s%s\"}",macField,tagHex);
    return signedText;
}

#include "sensor_io.h"
static cJSON *caps_json(void) {
    cJSON *out = cJSON_CreateObject();
    cJSON_AddStringToObject(out,"board","ESP32 DevKit V1 / WROOM-32");
    cJSON_AddNumberToObject(out,"configVersion",2);
    cJSON_AddNumberToObject(out,"maxCountdownMs",PL_WAIT_MAX);
    cJSON_AddNumberToObject(out,"maxIntervalSeconds",65535);
    cJSON_AddNumberToObject(out,"maxHoldHours",72);
    cJSON_AddNumberToObject(out,"maxSensors",PL_SENSORS);
    cJSON *catalog=cJSON_AddObjectToObject(out,"sensorDrivers");
    for (unsigned type=1;type<=BME_SENSOR;type++) {
        cJSON *props=cJSON_AddArrayToObject(catalog,pl_sensor_types[type]);
        for (unsigned j=0;j<PROPERTIES;j++) if (pl_property(type,j))
            cJSON_AddItemToArray(props,cJSON_CreateString(pl_properties[j]));
    }
    cJSON_AddNumberToObject(out,"rtcVersion",1);
    cJSON_AddNumberToObject(out,"clockVersion",1);
    cJSON_AddNumberToObject(out,"networkVersion",1);
    cJSON_AddNumberToObject(out,"remoteVersion",1);
    cJSON_AddNumberToObject(out,"scheduleVersion",1);
    cJSON_AddNumberToObject(out,"countdownVersion",1);
    cJSON_AddBoolToObject(out,"countdownOffline",true);
    cJSON *drivers = cJSON_AddObjectToObject(out,"drivers");
    const char *modes[] = {"unused","input","output","adc","pwm"};
    for (unsigned i=1;i<DRIVER_COUNT;i++) {
        cJSON *d = cJSON_AddObjectToObject(drivers,pl_drivers[i]);
        cJSON_AddStringToObject(d,"mode",modes[pl_driver_modes[i]]);
        cJSON_AddNumberToObject(d,"version",1);
    }
    cJSON_AddBoolToObject(out,"pairingReset",true);
    cJSON_AddBoolToObject(out,"phoneTriggers",true);
    cJSON_AddBoolToObject(out,"phoneActions",true);
    if (has_onboard_led()) cJSON_AddNumberToObject(out,"onboardLedPin",onboardLed);
    cJSON_AddNumberToObject(out,"maxRules",PL_RULES);
    cJSON_AddNumberToObject(out,"maxActions",PL_ACTIONS);
    cJSON_AddNumberToObject(out,"maxTimers",PL_TIMERS);
    cJSON_AddNumberToObject(out,"maxDepth",4);
    cJSON_AddNumberToObject(out,"maxLeaves",16);
    cJSON_AddNumberToObject(out,"maxNodes",PL_NODES);
    cJSON_AddNumberToObject(out,"maxPwm",4);
    cJSON_AddNumberToObject(out,"maxConfigBytes",PL_CONFIG_BYTES);
    cJSON_AddNumberToObject(out,"maxOnSeconds",3600);
    cJSON_AddNumberToObject(out,"maxPulseMs",PL_PULSE_MAX);
    cJSON_AddNumberToObject(out,"historyCapacity",PL_HISTORY);
    cJSON *pins = cJSON_AddArrayToObject(out,"pins");
    for (int i = 0; i < PL_PINS; ++i) {
        const PlCapability *cap = &pl_core.caps[i];
        cJSON *pin = cJSON_CreateObject();
        cJSON_AddItemToArray(pins,pin);
        cJSON_AddNumberToObject(pin,"pin",i);
        if (cap->reason) cJSON_AddStringToObject(pin,"reason",cap->reason);
        else {
            cJSON_AddBoolToObject(pin,"input",cap->input);
            cJSON_AddBoolToObject(pin,"output",cap->output);
            cJSON_AddBoolToObject(pin,"pull",cap->pull);
            cJSON_AddBoolToObject(pin,"adc",cap->adc);
            cJSON_AddBoolToObject(pin,"mv",cap->mv);
        }
    }
    return out;
}

// Bus pins are validated and excluded from GPIO dispatch by pl_validate.
static bool rtc_transfer(bool write, uint64_t now) {
    const PlConfig *cfg=&pl_core.config;
    rtcHealthy=false;
    rtcAt=now;
    rtcNext=now+60000;
    if (!cfg->rtc) return false;
    i2c_config_t bus={.mode=I2C_MODE_MASTER,.sda_io_num=cfg->sda,.scl_io_num=cfg->scl,
        .master.clk_speed=cfg->busKhz*1000u};
    if (i2c_param_config(I2C_NUM_0,&bus)!=ESP_OK ||
        i2c_driver_install(I2C_NUM_0,I2C_MODE_MASTER,0,0,0)!=ESP_OK) return false;
    uint8_t reg=0, data[7], status=0;
    bool ok=true;
    if (cfg->rtc==1) {
        reg=15;
        ok=i2c_master_write_read_device(0,104,&reg,1,&status,1,5)==ESP_OK;
    }
    if (ok && write) {
        time_t seconds=(wall.utc+now-wall.at)/1000;
        struct tm utc;
        ok=gmtime_r(&seconds,&utc)!=NULL && utc.tm_year>=124 && utc.tm_year<=199;
        if (ok) {
            uint8_t bytes[]={0,pl_bcd(utc.tm_sec),pl_bcd(utc.tm_min),pl_bcd(utc.tm_hour),
                pl_bcd(utc.tm_wday+1),pl_bcd(utc.tm_mday),pl_bcd(utc.tm_mon+1),pl_bcd(utc.tm_year-100)};
            ok=i2c_master_write_to_device(0,104,bytes,sizeof bytes,5)==ESP_OK;
        }
        if (ok && cfg->rtc==1) {
            uint8_t clear[]={15,status&0x7f};
            ok=i2c_master_write_to_device(0,104,clear,2,5)==ESP_OK &&
                i2c_master_write_read_device(0,104,&reg,1,&status,1,5)==ESP_OK;
        }
    }
    reg=0;
    if (ok) ok=i2c_master_write_read_device(0,104,&reg,1,data,7,5)==ESP_OK;
    i2c_driver_delete(0);
    gpio_reset_pin(cfg->sda);
    gpio_reset_pin(cfg->scl);
    rtcSample=ok ? pl_rtc_decode(data,status) : 0;
    if (write && rtcSample) {
        uint64_t expected=wall.utc+now-wall.at;
        if (rtcSample+2000<expected || rtcSample>expected+2000) rtcSample=0;
    }
    rtcHealthy=rtcSample!=0;
    return rtcHealthy;
}

static void rtc_fallback(uint64_t now) {
    if (sampling || !pl_core.config.rtc || now<rtcNext || wall.discrepancy || wall.failed) return;
    if (wall.utc && now-wall.at < (pl_core.config.holdHours ? pl_core.config.holdHours : 24)*3300000u) return;
    if (!rtc_transfer(false,now)) return;
    if (wall.utc && (rtcSample>wall.utc+now-wall.at+300000 ||
        rtcSample+300000<wall.utc+now-wall.at)) { rtcHealthy=false; return; }
    if (pl_clock_offer(&wall,now,rtcSample,1500,false)) {
        struct timeval tv={.tv_sec=rtcSample/1000};
        wall.failed=settimeofday(&tv,NULL)!=0;
        rtcSource=true; networkSource=false;
    }
}

static void network_time(uint64_t now) {
    uint64_t utc=pl_network_sample();
    if (!utc || wall.discrepancy || utc<1704067200000ULL || utc>=4102444800000ULL) return;
    if (wall.utc) {
        uint64_t expected=wall.utc+now-wall.at;
        networkConflict=utc>expected+300000 || expected>utc+300000;
        if (networkConflict || (!networkSource && now-wall.at<3600000)) return;
    }
    if (pl_clock_offer(&wall,now,utc,1500,false)) {
        struct timeval tv={.tv_sec=utc/1000,.tv_usec=(utc%1000)*1000};
        wall.failed=settimeofday(&tv,NULL)!=0;
        networkSource=true; rtcSource=false;
    }
}

static bool local_clock(uint64_t now, struct tm *local) {
    static int selected = -1;
    if (!pl_time_valid(&wall,now,pl_core.config.holdHours)) return false;
    if (selected != pl_core.config.zone) {
        if (setenv("TZ",zones[pl_core.config.zone],1)) return false;
        tzset();
        selected = pl_core.config.zone;
    }
    time_t seconds = (wall.utc + now - wall.at) / 1000;
    return localtime_r(&seconds,local) != NULL;
}

// One checkpoint covers all rules due at a local minute, including DST folds.
static void calendar_tick(uint64_t now) {
    static PlCalendarCursor cursor;
    static uint32_t checkpoint;
    struct tm local;
    pl_core.clockValid = local_clock(now,&local);
    if (!pl_core.clockValid) {
        cursor.local = 0;
        return;
    }
    pl_core.utcSeconds=(wall.utc+now-wall.at)/1000;
    unsigned date = (local.tm_year-100)*512+(local.tm_mon+1)*32+local.tm_mday;
    pl_core.minute = local.tm_hour*60+local.tm_min;
    uint32_t key = date*1440+pl_core.minute;
    uint64_t utc = (wall.utc + now-wall.at)/60000;
    if (!pl_advance_minute(&cursor,pl_core.config.zone,key,utc,local.tm_sec,checkpoint)) return;
    uint32_t mask = 0;
    for (unsigned i=0;i<pl_core.config.count;i++) {
        const PlRule *r = &pl_core.config.rules[i];
        const PlNode *n = r->tree;
        if (r->enabled && n->test == CALENDAR && n->low == pl_core.minute &&
            (n->high ? n->high == date : (n->pin & (1u<<local.tm_wday)) != 0))
            mask |= UINT32_C(1)<<i;
    }
    if (!mask) return;
    esp_err_t err = nvs_get_u32(identity,"calendar",&checkpoint);
    if (err != ESP_OK && err != ESP_ERR_NVS_NOT_FOUND) { wall.failed=true; return; }
    if (key <= checkpoint) return;
    if (nvs_set_u32(identity,"calendar",key) != ESP_OK || nvs_commit(identity) != ESP_OK) {
        wall.failed=true;
        return;
    }
    checkpoint = key;
    pl_core.calendarDue = mask;
}

static cJSON *time_status(uint64_t now) {
    struct tm local;
    bool valid = local_clock(now,&local);
    uint64_t age = now - wall.at;
    bool fresh = (networkSource ? pl_network_online() : (authenticated || rtcSource)) && age < 60000;
    cJSON *out = cJSON_CreateObject();
    cJSON_AddBoolToObject(out,"valid",valid);
    cJSON_AddStringToObject(out,"state",wall.failed || wall.discrepancy ? "ERROR" :
        !wall.utc ? "UNSYNCHRONIZED" : !valid ? "STALE" : fresh ? "SYNCHRONIZED" : "HOLDOVER");
    cJSON_AddStringToObject(out,"source",!wall.utc ? "None" : fresh ? (networkSource ? "SNTP" : rtcSource ? "RTC" : "BLE") : "Internal");
    if (pl_core.config.rtc) {
        cJSON_AddStringToObject(out,"rtc",!rtcAt ? "Untested" : rtcHealthy ? "Read OK" : "Invalid or unreachable");
        if (rtcHealthy) cJSON_AddNumberToObject(out,"rtcSampleMs",rtcSample);
    }
    cJSON_AddBoolToObject(out,"networkConflict",networkConflict);
    cJSON_AddBoolToObject(out,"discrepancy",wall.discrepancy);
    cJSON_AddNumberToObject(out,"zone",pl_core.config.zone);
    if (wall.utc) {
        cJSON_AddNumberToObject(out,"lastSyncMs",wall.utc);
        cJSON_AddNumberToObject(out,"ageMs",age);
        cJSON_AddNumberToObject(out,"uncertaintyMs",wall.uncertainty + age/5000);
    }
    if (valid) {
        char text[32];
        strftime(text,sizeof text,"%Y-%m-%d %H:%M:%S",&local);
        cJSON_AddStringToObject(out,"local",text);
        cJSON_AddNumberToObject(out,"utcMs",wall.utc + age);
    }
    return out;
}

static const char *sync_phone(const cJSON *payload, uint64_t now) {
    const cJSON *stamp = pl_field(payload,"utcMs");
    int uncertainty;
    bool confirm;
    if (!timeProbe || now - timeProbe > 5000 || !cJSON_IsNumber(stamp) ||
        !(stamp->valuedouble >= 1704067200000.0 && stamp->valuedouble < 4102444800000.0) ||
        (double)(uint64_t)stamp->valuedouble != stamp->valuedouble ||
        !pl_int(payload,"uncertaintyMs",1,5000,0,&uncertainty) ||
        !pl_bool(payload,"confirm",false,&confirm)) return "INVALID_PAYLOAD";
    uint64_t utc = stamp->valuedouble;
    if (now-timeProbe > (unsigned)uncertainty) uncertainty = now-timeProbe;
    timeProbe = 0;
    if (!pl_clock_offer(&wall,now,utc,uncertainty,confirm))
        return wall.discrepancy ? NULL : "BUSY";
    rtcSource=false; networkSource=false; networkConflict=false;
    struct timeval tv = {.tv_sec=utc/1000,.tv_usec=(utc%1000)*1000};
    wall.failed = settimeofday(&tv,NULL) != 0;
    return wall.failed ? "HARDWARE_ERROR" : NULL;
}

static cJSON *state_json(uint64_t now) {
    cJSON *out = cJSON_CreateObject();
    cJSON_AddStringToObject(out,"bootId",pl_boot_id);
    cJSON_AddNumberToObject(out,"timeMs",now);
    cJSON_AddBoolToObject(out,"fault",pl_core.critical);
    if (clockEvents) cJSON_AddItemToObject(out,"clock",time_status(now));
    cJSON *sensors=cJSON_AddArrayToObject(out,"sensors");
    for (unsigned i=0;i<PL_SENSORS;i++) {
        const PlSensor *sensor=&pl_core.config.sensors[i];
        if (!sensor->type) continue;
        const PlReading *reading=&pl_core.readings[i];
        cJSON *row=cJSON_CreateObject();
        cJSON_AddItemToArray(sensors,row);
        cJSON_AddNumberToObject(row,"id",i+1);
        if(remote_mask(i+PL_PINS))cJSON_AddNumberToObject(row,"remote",remote_mask(i+PL_PINS));
        cJSON_AddBoolToObject(row,"valid",reading->valid);
        if (reading->sampled) cJSON_AddNumberToObject(row,"ageMs",now-reading->sampled);
        for (unsigned j=0;j<PROPERTIES;j++) if (reading->valid && pl_property(sensor->type,j))
            cJSON_AddNumberToObject(row,pl_properties[j],reading->values[j]/(j==LUX?1.0:10.0));
    }
    cJSON *pins = cJSON_AddArrayToObject(out,"pins");
    for (int i = 0; i < PL_PINS; ++i) {
        const PlPin *p = &pl_core.config.pins[i];
        if (!p->mode) continue;
        cJSON *pin = cJSON_CreateObject();
        cJSON_AddItemToArray(pins,pin);
        cJSON_AddNumberToObject(pin,"pin",i);
        if(remote_mask(i))cJSON_AddNumberToObject(pin,"remote",remote_mask(i));
        if (p->mode == OUTPUT || p->mode == PWM) {
            const PlOutput *o = &pl_core.outputs[i];
            cJSON_AddNumberToObject(pin,"value",o->value);
            if (o->timed) {
                cJSON_AddBoolToObject(pin,"paused",o->pausedMs!=0);
                cJSON_AddNumberToObject(pin,"timedValue",o->timedValue);
                cJSON_AddNumberToObject(pin,"remainingMs",o->pausedMs ? o->pausedMs :
                    o->pulseUntil>now ? o->pulseUntil-now : 0);
            }
            if (o->offAt > now) cJSON_AddNumberToObject(pin,"offInMs",o->offAt-now);
            cJSON_AddBoolToObject(pin,"fault",o->fault || (pl_core.inhibited & (UINT64_C(1)<<i)));
            cJSON_AddBoolToObject(pin,"owned",(pl_core.owned & (UINT64_C(1)<<i)) != 0);
            cJSON_AddNumberToObject(pin,"overrideMs",o->overrideUntil > now ? o->overrideUntil-now : 0);
        } else {
            const PlSample *s = &pl_core.samples[i];
            if (s->valid) {
                cJSON_AddNumberToObject(pin,"value",s->value);
                int percent = pl_percent(p,s->raw);
                if (percent >= 0) cJSON_AddNumberToObject(pin,"percent",percent);
                cJSON_AddNumberToObject(pin,"ageMs",now-s->sampled);
                if (p->mode == ADC && s->mv >= 0) cJSON_AddNumberToObject(pin,"mV",s->mv);
            }
            cJSON_AddBoolToObject(pin,"valid",s->valid);
            if (p->driver==PIR_MODULE && s->valid && s->motionAt) {
                cJSON_AddNumberToObject(pin,"lastMotionMs",s->motionAt);
                cJSON_AddNumberToObject(pin,"inactiveMs",s->value?0:now-s->inactiveAt);
            }
        }
    }
    return out;
}

static cJSON *rule_status(uint64_t now) {
    cJSON *out = cJSON_CreateObject(), *rules = cJSON_AddArrayToObject(out,"rules");
    cJSON_AddStringToObject(out,"bootId",pl_boot_id);
    for (unsigned i = 0; i < pl_core.config.count; ++i) {
        const PlRule *r = &pl_core.config.rules[i];
        const PlRuleState *s = &pl_core.rules[i];
        cJSON *rule = cJSON_CreateObject();
        cJSON_AddItemToArray(rules,rule);
        unsigned pending = 0;
        for (unsigned j = 0; j < PL_TIMERS; ++j)
            if (pl_core.timers[j].used && pl_core.timers[j].rule == i) pending++;
        cJSON_AddNumberToObject(rule,"id",r->id);
        cJSON_AddStringToObject(rule,"status",!r->enabled ? "disabled" : pl_core.critical ? "fault" :
                                (!pl_core.clockValid && (r->tree->test == CALENDAR ||
                                (r->tree->test == INTERVAL && r->tree->high != r->tree->hysteresis))) ?
                                "waiting for clock" : !s->healthy ? "waiting for inputs" : pending ? "pending" :
                                s->coolUntil > now ? "cooldown" : "armed");
        cJSON_AddNumberToObject(rule,"pending",pending);
        if (r->enabled && r->tree->test==INTERVAL && s->initialized) {
            uint64_t due=s->since+r->tree->low*1000u;
            cJSON_AddNumberToObject(rule,"intervalRemainingMs",due>now ? due-now : 0);
        }
        if (s->last) cJSON_AddNumberToObject(rule,"lastMs",s->last);
    }
    return out;
}

static cJSON *history_json(uint32_t after) {
    static const char *outcomes[] = {"fired","applied","suppressed","cancelled","fault","overflow","restored"};
    cJSON *out = cJSON_CreateObject(), *entries = cJSON_AddArrayToObject(out,"entries");
    cJSON_AddStringToObject(out,"bootId",pl_boot_id);
    const uint32_t last = pl_core.historySeq;
    const uint32_t first = last > PL_HISTORY ? last-PL_HISTORY+1 : 1;
    cJSON_AddNumberToObject(out,"last",last);
    cJSON_AddBoolToObject(out,"gap",after < first-1 || after > last);
    if (after > last) after = 0;
    for (uint32_t seq = after >= first ? after+1 : first; seq && seq <= last; ++seq) {
        const PlHistory *entry = &pl_core.history[(seq-1)%PL_HISTORY];
        cJSON *row = cJSON_CreateObject();
        cJSON_AddItemToArray(entries,row);
        cJSON_AddNumberToObject(row,"seq",seq);
        cJSON_AddNumberToObject(row,"ruleId",entry->rule);
        cJSON_AddNumberToObject(row,"timeMs",entry->time);
        if (entry->utcSeconds) cJSON_AddNumberToObject(row,"utcSeconds",entry->utcSeconds);
        cJSON_AddStringToObject(row,"outcome",outcomes[entry->outcome]);
        cJSON_AddStringToObject(row,"reason",entry->reason);
        if (entry->pin >= 0) {
            cJSON_AddNumberToObject(row,"pin",entry->pin);
            cJSON_AddNumberToObject(row,"value",entry->value);
        }
        cJSON *samples = cJSON_AddObjectToObject(row,"inputs");
        for (unsigned pin = 0; pin < PL_PINS; ++pin) {
            if (!(entry->sampledPins & (UINT64_C(1)<<pin))) continue;
            char number[5];
            snprintf(number,sizeof number,"%u",pin);
            cJSON_AddNumberToObject(samples,number,entry->input[pin]);
        }
    }
    return out;
}

static const char *simulation_samples(const cJSON *values, PlSample *samples, PlReading *readings) {
    memset(readings,0,sizeof(PlReading)*PL_SENSORS);
    memset(samples,0,sizeof(PlSample)*PL_PINS);
    const cJSON *value;
    if (!cJSON_IsArray(values)) return "INVALID_PAYLOAD";
    cJSON_ArrayForEach(value,values) {
        int pin, raw, mv;
        if (pl_field(value,"sensor")) {
            int id;
            const char *property=pl_string(value,"property");
            if (!property || !pl_int(value,"sensor",1,PL_SENSORS,0,&id) ||
                !pl_int(value,"value",-1000,65535,-2000,&raw)) return "INVALID_PAYLOAD";
            unsigned j=0;
            while (j<PROPERTIES && strcmp(property,pl_properties[j])) j++;
            if (!pl_property(pl_core.config.sensors[id-1].type,j)) return "INVALID_PAYLOAD";
            readings[id-1].valid=true;
            readings[id-1].values[j]=raw;
            continue;
        }
        if (!pl_int(value,"pin",0,39,-1,&pin) || samples[pin].valid ||
            !pl_int(value,"value",0,4095,-1,&raw) || !pl_int(value,"mV",-1,3300,-1,&mv))
            return "INVALID_PAYLOAD";
        if ((pl_core.config.pins[pin].mode != ADC && raw > 1) ||
            (pl_core.config.pins[pin].mode != INPUT && pl_core.config.pins[pin].mode != OUTPUT && pl_core.config.pins[pin].mode != ADC))
            return "INVALID_MODE";
        samples[pin] = (PlSample){.valid=true,.value=raw,.raw=raw,.mv=mv};
    }
    return NULL;
}

static const char *dry_run(const cJSON *payload, cJSON **result, Simulation *scratch) {
    PlSample *simulatedInputs = scratch->inputs, *simulatedPrevious = scratch->previous;
    PlRule *r = &scratch->rule;
    memset(r,0,sizeof *r);
    if (!pl_rule_json(pl_field(payload,"rule"),r)) return "INVALID_PAYLOAD";
    r->enabled = true;
    PlError error = pl_validate_rule(&pl_core.config,pl_core.caps,r);
    if (error != PL_OK) return pl_error(error);
    const cJSON *previous = pl_field(payload,"previous");
    const char *problem = simulation_samples(pl_field(payload,"inputs"),simulatedInputs,scratch->sensors);
    if (!problem && previous) problem = simulation_samples(previous,simulatedPrevious,scratch->prior);
    if (problem) return problem;
    bool valid, edge, matched = pl_simulate_readings(r,previous ? simulatedPrevious : NULL,simulatedInputs,scratch->prior,scratch->sensors,&valid,&edge);
    *result = cJSON_CreateObject();
    cJSON_AddBoolToObject(*result,"simulated",true);
    cJSON_AddBoolToObject(*result,"valid",valid);
    cJSON_AddBoolToObject(*result,"matched",matched);
    cJSON_AddBoolToObject(*result,"edge",edge);
    return NULL;
}

static const char *simulate(const cJSON *payload, cJSON **result) {
    Simulation *scratch = malloc(sizeof *scratch);
    if (!scratch) return "RESOURCE_EXHAUSTED";
    const char *error = dry_run(payload,result,scratch);
    free(scratch);
    return error;
}

static const char *authorise(const char *op, const cJSON *payload, cJSON **result, uint64_t now) {
    uint8_t peer[7];
    bool enrollment;
    if (!pl_ble_peer(generation,peer,&enrollment) ||
        (owned ? memcmp(owner,peer,sizeof owner) != 0 : !enrollment)) return "UNAUTHORIZED";
    if (now < authAfter && (!challenge || strcmp(op,"authenticate"))) return "BUSY";
    if (!strcmp(op,"hello")) {
        uint8_t decoded[32];
        const char *client = pl_string(payload,"clientNonce");
        challenge = false;
        if (!pl_unhex(decoded,client,sizeof decoded)) return "INVALID_PAYLOAD";
        memcpy(nonceClient,client,sizeof nonceClient);
        esp_fill_random(decoded,sizeof decoded);
        pl_hex(nonceServer,decoded,sizeof decoded);
        esp_fill_random(secret,sizeof secret);
        char serverProof[65];
        if (!proof(serverProof,"server")) return "BUSY";
        *result = cJSON_CreateObject();
        cJSON_AddStringToObject(*result,"deviceId",pl_device_id);
        cJSON_AddStringToObject(*result,"serverNonce",nonceServer);
        cJSON_AddStringToObject(*result,"proof",serverProof);
        pl_hex(serverProof,secret,sizeof secret);
        cJSON_AddStringToObject(*result,"sessionSeed",serverProof);
        explicit_bzero(serverProof,sizeof serverProof);
        challenge = true;
        authDeadline = now + 15000;
        authAfter = now + 250;
        return NULL;
    }
    if (!challenge || now > authDeadline) return "UNAUTHORIZED";
    challenge = false;
    char expected[65];
    if (!proof(expected,"client")) return "BUSY";
    if (!constant_equal(expected,pl_string(payload,"proof"))) {
        if (authFailures < 5) authFailures++;
        authAfter = now + (1000u << authFailures);
        return "UNAUTHORIZED";
    }
    if (!derive(sessionKey,"session")) return "BUSY";
    explicit_bzero(secret,sizeof secret);
    if (!owned) {
        if (nvs_set_blob(identity,"owner",peer,sizeof peer) != ESP_OK ||
            nvs_commit(identity) != ESP_OK) return "STORAGE_ERROR";
        memcpy(owner,peer,sizeof owner);
        owned = true;
        pl_ble_owner(owner);
    }
    authenticated = true;
    authFailures = 0;
    pl_connect(&pl_core,true,now);
    pl_ble_ready(generation);
    *result = cJSON_CreateObject();
    cJSON_AddStringToObject(*result,"deviceId",pl_device_id);
    return NULL;
}

static bool mark_reset(uint8_t kind) {
    if (nvs_set_u8(identity,"reset_pending",kind) != ESP_OK || nvs_commit(identity) != ESP_OK)
        return false;
    resetPending = kind;
    return true;
}

static const char *command(const char *op, const cJSON *payload, cJSON **result, uint64_t now,
                           uint64_t *ledUntil,uint64_t *resetAt) {
    if (*resetAt) return "BUSY";
    if (!strcmp(op,"hello") || !strcmp(op,"authenticate"))
        return authenticated ? "BUSY" : authorise(op,payload,result,now);
    if (!authenticated) return "UNAUTHORIZED";
    if (!strcmp(op,"remote")) return remote_command(payload,result,now,generation);
    if (!strcmp(op,"network")) return pl_network_command(payload,result);
    if (!strcmp(op,"countdown")) {
        static const char *const policies[]={"restart","extend","ignore","pause","resume","cancel"};
        const char *policy=pl_string(payload,"policy");
        int pin,value,ms;
        if (!policy || !pl_int(payload,"pin",0,39,-1,&pin) ||
            !pl_int(payload,"value",0,1,1,&value) ||
            !pl_int(payload,"durationMs",0,PL_WAIT_MAX,0,&ms)) return "INVALID_PAYLOAD";
        unsigned index=0;
        while (index<=TIMER_CANCEL && strcmp(policy,policies[index])) index++;
        PlError err=pl_countdown(&pl_core,pin,value,ms,index,now);
        if (err!=PL_OK) return pl_error(err);
        *result=state_json(now);
        return NULL;
    }
    if (!strcmp(op,"get_time_status")) {
        timeProbe = now;
        *result = time_status(now);
        return NULL;
    }
    if (!strcmp(op,"test_rtc") || !strcmp(op,"write_rtc")) {
        bool write=!strcmp(op,"write_rtc");
        if (!pl_core.config.rtc || payload->child) return "INVALID_PAYLOAD";
        if (sampling) return "BUSY";
        if (rtcAt && now-rtcAt<2000) return "BUSY";
        if (write && (rtcSource || !pl_time_valid(&wall,now,pl_core.config.holdHours) ||
                      now-wall.at>60000)) return "INVALID_PAYLOAD";
        bool ok=rtc_transfer(write,now);
        if (write && !ok) return "HARDWARE_ERROR";
        *result=time_status(now);
        return NULL;
    }
    if (!strcmp(op,"get_time_sources")) {
        *result = cJSON_CreateObject();
        cJSON_AddBoolToObject(*result,"ble",true);
        cJSON_AddBoolToObject(*result,"internal",true);
        cJSON_AddBoolToObject(*result,"sntp",true);
        cJSON_AddBoolToObject(*result,"rtc",pl_core.config.rtc!=0);
        return NULL;
    }
    if (!strcmp(op,"subscribe_time_status")) {
        if (!pl_bool(payload,"enabled",true,&clockEvents)) return "INVALID_PAYLOAD";
        *result = time_status(now);
        return NULL;
    }
    if (!strcmp(op,"sync_time")) {
        const char *problem = sync_phone(payload,now);
        if (problem) return problem;
        *result = time_status(now);
        return NULL;
    }
    if (!strcmp(op,"reset_bluetooth")) {
        if (payload->child) return "INVALID_PAYLOAD";
        if (!owned || generation != pl_ble_session()) return "UNAUTHORIZED";
        *result = cJSON_CreateObject();
        if (!*result || !cJSON_AddNumberToObject(*result,"confirmSeconds",30))
            return "RESOURCE_EXHAUSTED";
        transferArmed = now;
        return NULL;
    }
    if (!strcmp(op,"factory_reset")) {
        if (payload->child) return "INVALID_PAYLOAD";
        if (!mark_reset(RESET_FACTORY)) return "STORAGE_ERROR";
        pl_critical(&pl_core);
        *resetAt = now+2000;
        return NULL;
    }
    if (!strcmp(op,"test_onboard_led")) return test_onboard_led(payload,result,now,ledUntil);
    if (!strcmp(op,"get_capabilities")) *result = caps_json();
    else if (!strcmp(op,"get_config")) *result = pl_snapshot();
    else if (!strcmp(op,"get_state")) *result = state_json(now);
    else if (!strcmp(op,"get_rule_status")) *result = rule_status(now);
    else if (!strcmp(op,"get_rule_history")) {
        int after;
        if (!pl_int(payload,"after",0,INT32_MAX,0,&after)) return "INVALID_PAYLOAD";
        *result = history_json(after);
    } else if (!strcmp(op,"simulate_rule")) return simulate(payload,result);
    else if (!strcmp(op,"apply_config")) {
        const char *epoch = pl_string(payload,"epoch");
        const cJSON *revision = pl_field(payload,"revision");
        if (!epoch || !cJSON_IsNumber(revision) ||
            !(revision->valuedouble >= 0 && revision->valuedouble <= 9007199254740991.0))
            return "INVALID_PAYLOAD";
        const uint64_t expected = (uint64_t)revision->valuedouble;
        if ((double)expected != revision->valuedouble) return "INVALID_PAYLOAD";
        int version;
        if (!pl_int(payload,"configVersion",1,2,1,&version)) return "UNSUPPORTED_VERSION";
        if (version<2) {
            const PlConfig *old=&pl_core.config;
            for (unsigned i=0;i<PL_SENSORS;i++) if (old->sensors[i].type) return "UNSUPPORTED_VERSION";
            if (old->rtc || old->zone || old->noPhoneTime || (old->holdHours && old->holdHours!=24))
                return "UNSUPPORTED_VERSION";
            for (unsigned i=0;i<PL_PINS;i++)
                if (old->pins[i].driver || old->pins[i].maxOnSeconds) return "UNSUPPORTED_VERSION";
            for (unsigned i=0;i<old->count;i++)
                for (unsigned j=0;j<old->rules[i].nodes;j++) {
                    const PlNode *n=&old->rules[i].tree[j];
                    if (n->negate || (n->test>OR && n->count) || n->test>=INTERVAL) return "UNSUPPORTED_VERSION";
                }
        }
        if (sampling) { quietUntil=now+250; return "BUSY"; }
        bool reconnectOnly = false;
        uint64_t previousRevision = pl_version.revision;
        PlError error = pl_commit(pl_field(payload,"config"),epoch,expected,&reconnectOnly);
        if (error != PL_OK) return pl_error(error);
        if (reconnectOnly) remote_reconnect_changed(previousRevision);
        else remote_changed();
        pl_ble_policy(pl_core.config.reconnect);
        if (reconnectOnly) {
            *result = pl_snapshot();
            return NULL;
        }
        quietUntil=0;
        memset(dueSensor,0,sizeof dueSensor);
        memset(converting,0,sizeof converting);
        rtcAt=rtcNext=0;
        rtcHealthy=false;
        *result = pl_snapshot();
    } else if (!strcmp(op,"manual_override")) {
        int pin, ms;
        if (!pl_int(payload,"pin",0,39,-1,&pin) || !pl_int(payload,"durationMs",0,PL_WAIT_MAX,-1,&ms))
            return "INVALID_PAYLOAD";
        PlError error = pl_override(&pl_core,pin,ms,now);
        if (error != PL_OK) return pl_error(error);
        *result = state_json(now);
    } else if (!strcmp(op,"subscribe_inputs")) inputEvents = true;
    else if (!strcmp(op,"unsubscribe_inputs")) inputEvents = false;
    else if (!strcmp(op,"subscribe_rule_events")) {
        if (!pl_bool(payload,"enabled",true,&ruleEvents)) return "INVALID_PAYLOAD";
        historySent = pl_core.historySeq;
    } else if (!strcmp(op,"get_info")) {
        *result = cJSON_CreateObject();
        cJSON_AddStringToObject(*result,"firmware","2.0.3");
        cJSON_AddNumberToObject(*result,"heapFree",heap_caps_get_free_size(MALLOC_CAP_8BIT));
        cJSON_AddNumberToObject(*result,"largestBlock",heap_caps_get_largest_free_block(MALLOC_CAP_8BIT));
        cJSON_AddNumberToObject(*result,"dispatchStackFreeMin",uxTaskGetStackHighWaterMark(NULL));
        cJSON_AddNumberToObject(*result,"sensorStackFreeMin",uxTaskGetStackHighWaterMark(sensorTask));
        cJSON_AddStringToObject(*result,"name",pl_device_name);
        cJSON_AddStringToObject(*result,"deviceId",pl_device_id);
        cJSON_AddStringToObject(*result,"state",pl_ble_state());
    } else if (strcmp(op,"ping")) {
        const char *type = !strcmp(op,"set_output") ? "set" : !strcmp(op,"set_outputs") ? "group" :
                           !strcmp(op,"set_pwm") ? "pwm" : !strcmp(op,"pulse") ? "pulse" : NULL;
        if (!type) return "INVALID_PAYLOAD";
        cJSON *action = cJSON_Duplicate(payload,true);
        cJSON_DeleteItemFromObjectCaseSensitive(action,"type");
        cJSON_AddStringToObject(action,"type",type);
        PlAction a = {0};
        bool valid = pl_action_json(action,&a);
        cJSON_Delete(action);
        if (!valid) return "INVALID_PAYLOAD";
        PlError error = pl_manual(&pl_core,&a,now);
        if (error != PL_OK) return pl_error(error);
        *result = state_json(now);
    }
    return NULL;
}

static void response(PlMessage *request, uint64_t now,uint64_t *ledUntil,uint64_t *resetAt) {
    if (!request->generation || request->generation != generation ||
        request->generation != pl_ble_session()) return;
    const PlRequestOrder order = pl_request_order(lastId,request->id);
    const bool signedSession = authenticated;
    const bool authRetry = order == REQUEST_DUPLICATE && lastReply && !strstr(lastReply,macField);
    if (signedSession && !authRetry && !signed_command(request->json)) return;
    if (order == REQUEST_DUPLICATE && lastReply) {
        (void)pl_ble_send((PlMessage){generation,lastId,strdup(lastReply)});
        return;
    }
    cJSON *root = pl_parse(request->json,strlen(request->json)), *result = NULL;
    const char *op = pl_string(root,"op"), *error = NULL;
    const cJSON *payload = pl_field(root,"payload");
    int id, version;
    if (order != REQUEST_NEXT) error = "INVALID_PAYLOAD";
    else if (!pl_int(root,"v",1,65535,0,&version) || version != 1) error = "UNSUPPORTED_VERSION";
    else if (!pl_int(root,"id",1,65535,0,&id) || id != request->id ||
             !op || !cJSON_IsObject(payload)) error = "INVALID_PAYLOAD";
    else error = command(op,payload,&result,now,ledUntil,resetAt);
    const char *sensitive=pl_string(payload,"password");
    if (sensitive) explicit_bzero((char*)sensitive,strlen(sensitive));
    sensitive=pl_string(payload,"token");
    if (sensitive) explicit_bzero((char*)sensitive,strlen(sensitive));
    cJSON_Delete(root);
    cJSON *reply = cJSON_CreateObject();
    cJSON_AddNumberToObject(reply,"v",1);
    cJSON_AddNumberToObject(reply,"id",request->id);
    cJSON_AddBoolToObject(reply,"ok",!error);
    if (error) {
        cJSON_Delete(result);
        cJSON *detail = cJSON_AddObjectToObject(reply,"error");
        cJSON_AddStringToObject(detail,"code",error);
        cJSON_AddStringToObject(detail,"message",error);
        if (!strcmp(error,"REVISION_CONFLICT")) {
            cJSON_AddStringToObject(detail,"epoch",pl_version.epoch);
            cJSON_AddNumberToObject(detail,"revision",pl_version.revision);
        }
    } else cJSON_AddItemToObject(reply,"result",result ? result : cJSON_CreateObject());
    char *text = cJSON_PrintUnformatted(reply);
    cJSON_Delete(reply);
    if (signedSession) text = signed_reply(text);
    if (order == REQUEST_NEXT) {
        lastId = request->id;
        free(lastReply);
        lastReply = text ? strdup(text) : NULL;
    }
    (void)pl_ble_send((PlMessage){generation,request->id,text});
}

static bool send_event(const char *name,cJSON *data) {
    cJSON *json = cJSON_CreateObject();
    cJSON_AddNumberToObject(json,"v",1);
    cJSON_AddNumberToObject(json,"id",0);
    cJSON_AddStringToObject(json,"event",name);
    cJSON_AddNumberToObject(json,"seq",++eventSeq);
    cJSON_AddItemToObject(json,"data",data);
    char *text = cJSON_PrintUnformatted(json);
    cJSON_Delete(json);
    return pl_ble_send((PlMessage){generation,0,signed_reply(text)});
}

static void process_connection(uint64_t now) {
    uint32_t current = pl_ble_session();
    if (current == generation) return;
    generation = current;
    lastId = 0;
    free(lastReply);
    lastReply = NULL;
    eventSeq = lastChanged = 0;
    clockEvents = false;
    timeProbe = 0;
    transferArmed = 0;
    challenge = authenticated = inputEvents = ruleEvents = false;
    explicit_bzero(sessionKey,sizeof sessionKey);
    explicit_bzero(secret,sizeof secret);
    pl_connect(&pl_core,false,now);
}

static void reset_device(uint8_t kind) {
    if (has_onboard_led()) release_onboard_led();
    ESP_LOGW(tag,"Reset confirmed. Applying safe states.");
    pl_critical(&pl_core);
    if (!resetPending) ESP_ERROR_CHECK(mark_reset(kind) ? ESP_OK : ESP_FAIL);
    ESP_ERROR_CHECK(remote_reset()?ESP_OK:ESP_FAIL);
    ESP_ERROR_CHECK(pl_network_clear()?ESP_OK:ESP_FAIL);
    pl_ble_disconnect(pl_ble_session());
    ESP_ERROR_CHECK(pl_ble_clear_bonds() ? ESP_OK : ESP_FAIL);
    const char *keys[] = {"owner","key","id","radio"};
    for (unsigned i = 0; i < sizeof keys / sizeof keys[0]; ++i) {
        if (i == 2 && kind == RESET_BLUETOOTH) continue;
        const esp_err_t error = nvs_erase_key(identity,keys[i]);
        if (error != ESP_ERR_NVS_NOT_FOUND) ESP_ERROR_CHECK(error);
    }
    if (kind == RESET_FACTORY) {
        esp_err_t err = nvs_erase_key(identity,"calendar");
        if (err != ESP_ERR_NVS_NOT_FOUND) ESP_ERROR_CHECK(err);
        ESP_ERROR_CHECK(pl_reset_config() ? ESP_OK : ESP_FAIL);
    }
    ESP_ERROR_CHECK(nvs_set_u8(identity,"pair_next",kind == RESET_BLUETOOTH));
    ESP_ERROR_CHECK(nvs_commit(identity));
    ESP_ERROR_CHECK(nvs_erase_key(identity,"reset_pending"));
    ESP_ERROR_CHECK(nvs_commit(identity));
    esp_restart();
}

static const int touchPins[] = {4,0,2,15,13,12,14,27,33,32};
#define STATUS_PIN_ALLOWED(pin) ((pin)==18 || (pin)==19 || (pin)==21 || (pin)==22 || \
                                 (pin)==23 || (pin)==25 || (pin)==26 || (pin)==32 || (pin)==33)
_Static_assert(PL_STATUS_GPIO == -1 ||
               (STATUS_PIN_ALLOWED(PL_STATUS_GPIO) && PL_STATUS_GPIO != PL_TOUCH_GPIO),
               "Status LED must use a safe output candidate distinct from the touch pin");
_Static_assert(PL_TOUCH_GPIO == 4 || PL_TOUCH_GPIO == 13 || PL_TOUCH_GPIO == 14 ||
               PL_TOUCH_GPIO == 27 || PL_TOUCH_GPIO == 32 || PL_TOUCH_GPIO == 33,
               "Touch electrode must use a non-strapping touch pad on the original ESP32");
static int touchChannel = -1;
#include "touch_state.h"
static uint64_t touchNext;
static PlTouch electrode;
static void touch_led(bool enabled) {
    if (PL_STATUS_GPIO >= 0) (void)gpio_set_level(PL_STATUS_GPIO,enabled);
}
static void init_touch(void) {
    for (unsigned i = 0; i < sizeof touchPins/sizeof touchPins[0]; ++i)
        if (PL_TOUCH_GPIO == touchPins[i] && pl_capability(touchPins[i],false).reason)
            touchChannel = i;
    if (PL_STATUS_GPIO >= 0) {
        (void)gpio_set_direction(PL_STATUS_GPIO,GPIO_MODE_OUTPUT);
        touch_led(false);
    }
    if (touchChannel >= 0 && (touch_pad_init() != ESP_OK ||
        touch_pad_config(touchChannel,0) != ESP_OK)) touchChannel = -1;
    if (touchChannel < 0) ESP_LOGE(tag,"Touch initialization failed. Pairing disabled.");
}

static void touch_tick(uint64_t now) {
    if (touchChannel < 0 || now < touchNext) return;
    touchNext = now + 20;
    uint16_t sample=0;
    if (touch_pad_read(touchChannel,&sample) != ESP_OK) sample=0;
    uint64_t duration=pl_touch_sample(&electrode,now,sample);
    if (!duration || resetPending) return;
    bool confirmed = authenticated && generation == pl_ble_session() &&
        pl_transfer_confirmed(transferArmed,electrode.down,now);
    if (confirmed || duration >= 6000) reset_device(RESET_BLUETOOTH);
    else if (duration >= 1000) pl_ble_window(true);
}

void app_main(void) {
    pl_json_init();
    ESP_ERROR_CHECK(nvs_flash_init());
    bootloader_random_enable();
    const bool identityReady = load_identity();
    bootloader_random_disable();
    ESP_ERROR_CHECK(identityReady ? ESP_OK : ESP_FAIL);
    init_gpio();
    init_touch();
    pl_requests = xQueueCreate(2,sizeof(PlMessage));
    ESP_ERROR_CHECK(pl_requests && pl_ble_init() ? ESP_OK : ESP_FAIL);
    if (resetPending) reset_device(resetPending);
    ESP_ERROR_CHECK(sensor_init() ? ESP_OK : ESP_FAIL);
    ESP_ERROR_CHECK(pl_load_config() ? ESP_OK : ESP_FAIL);
    pl_network_start();
    remote_start();
    pl_ble_policy(pl_core.config.reconnect);
    uint8_t pairNext = 0;
    if (nvs_get_u8(identity,"pair_next",&pairNext) == ESP_OK && pairNext) {
        ESP_ERROR_CHECK(nvs_set_u8(identity,"pair_next",0));
        ESP_ERROR_CHECK(nvs_commit(identity));
        pl_ble_window(true);
    }
    uint64_t nextTick = 0, ledUntil = 0, resetAt = 0;
    for (;;) {
        uint64_t now = pl_now();
        if (resetAt && now >= resetAt) reset_device(RESET_FACTORY);
        process_connection(now);
        if (now >= nextTick) {
            network_time(now);
            rtc_fallback(now);
            sensor_tick(now);
            calendar_tick(now);
            pl_tick(&pl_core,now);
            if (!resetPending) remote_tick(now,authenticated,generation);
            for(int i=0;i<PL_PINS;i++)pl_core.outputs[i].timerEvent=0;
            if (!pl_core.critical && pl_core.linkAction) {
                pl_ble_rule_action(pl_core.linkAction);
                pl_core.linkAction = 0;
            }
            nextTick = now+5;
        }
        if (ledUntil && (now >= ledUntil || !authenticated || pl_core.critical ||
                         generation != pl_ble_session())) {
            release_onboard_led();
            ledUntil = 0;
        }
        onboard_status_tick(now,ledUntil != 0);
        touch_tick(now);
        PlMessage message;
        if (xQueueReceive(pl_requests,&message,0) == pdTRUE) {
            response(&message,now,&ledUntil,&resetAt);
            if (message.json) explicit_bzero(message.json,strlen(message.json));
            free(message.json);
        }
        if (authenticated && now >= heartbeat) {
            heartbeat = now+500;
            if (inputEvents && !send_event("state",state_json(now))) lastChanged++;
            if (clockEvents && !inputEvents) send_event("time",time_status(now));
            if (ruleEvents && historySent != pl_core.historySeq &&
                send_event("rules",history_json(historySent))) historySent = pl_core.historySeq;
        }
        vTaskDelay(pdMS_TO_TICKS(2));
    }
}
