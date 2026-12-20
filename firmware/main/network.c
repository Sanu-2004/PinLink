#include "network.h"
#include "device.h"
#include "esp_wifi.h"
#include "esp_wifi_default.h"
#include "esp_netif.h"
#include "esp_sntp.h"
#include "esp_event.h"
#include "esp_log.h"
#include "esp_random.h"
#include "esp_heap_caps.h"
#include "nvs.h"
#include <stdatomic.h>
#include <string.h>

typedef struct {
    char ssid[33],password[65];
    uint8_t enabled,automatic;
} Credentials;
static Credentials saved;
static TaskHandle_t worker;
static atomic_uint linkEpoch;
static atomic_bool online,acceptTime;
static portMUX_TYPE lock=portMUX_INITIALIZER_UNLOCKED;
static uint64_t sample;
static char address[16],networks[8][33];
static unsigned found;
static atomic_int strength, reason;
static atomic_bool scanning,initFailed;
static const char *atomic_state="Disabled";
enum { CHANGE=1, SCAN=2, LOST=4, GOT=8, SCAN_COMPLETE=16 };

static void state(const char *value) {
    portENTER_CRITICAL(&lock);
    atomic_state=value;
    portEXIT_CRITICAL(&lock);
}
bool pl_network_online(void) { return atomic_load(&online); }
uint32_t pl_network_generation(void) { return atomic_load(&linkEpoch); }
static void invalidate(void) {
    atomic_store(&online,false);
    atomic_store(&acceptTime,false);
    atomic_fetch_add(&linkEpoch,1);
    portENTER_CRITICAL(&lock);
    sample=0;
    portEXIT_CRITICAL(&lock);
}
// Replace IDF's weak default. Only the dispatcher may set wall time.
void sntp_sync_time(struct timeval *tv) {
    if (!atomic_load(&acceptTime) || tv->tv_sec<1704067200 || tv->tv_usec<0 || tv->tv_usec>=1000000) return;
    portENTER_CRITICAL(&lock);
    if (atomic_load(&acceptTime)) sample=(uint64_t)tv->tv_sec*1000+tv->tv_usec/1000;
    portEXIT_CRITICAL(&lock);
}
uint64_t pl_network_sample(void) {
    portENTER_CRITICAL(&lock);
    uint64_t value=sample;
    sample=0;
    portEXIT_CRITICAL(&lock);
    return value;
}
static void event(void *arg,esp_event_base_t base,int32_t id,void *data) {
    if (!worker) return;
    if (base==IP_EVENT && id==IP_EVENT_STA_GOT_IP) {
        const ip_event_got_ip_t *ip=data;
        char buf[16]={0};
        snprintf(buf,sizeof buf,IPSTR,IP2STR(&ip->ip_info.ip));
        portENTER_CRITICAL(&lock);
        memcpy(address,buf,sizeof buf);
        portEXIT_CRITICAL(&lock);
        xTaskNotify(worker,GOT,eSetBits);
    } else if (base==WIFI_EVENT && id==WIFI_EVENT_STA_DISCONNECTED) {
        invalidate();
        atomic_store(&reason,((wifi_event_sta_disconnected_t*)data)->reason);
        xTaskNotify(worker,LOST,eSetBits);
    } else if (base==WIFI_EVENT && id==WIFI_EVENT_SCAN_DONE) xTaskNotify(worker,SCAN_COMPLETE,eSetBits);
}
static bool init_wifi(void) {
    if (esp_netif_init()!=ESP_OK) return false;
    esp_err_t r=esp_event_loop_create_default();
    if (r!=ESP_OK && r!=ESP_ERR_INVALID_STATE) return false;
    // The SDK convenience constructor aborts on failure. Leave BLE and local rules running.
    esp_netif_config_t sta=ESP_NETIF_DEFAULT_WIFI_STA();
    esp_netif_t *iface=esp_netif_new(&sta);
    if (!iface) return false;
    if (esp_netif_attach_wifi_station(iface)!=ESP_OK || esp_wifi_set_default_wifi_sta_handlers()!=ESP_OK) {
        esp_netif_destroy_default_wifi(iface);
        return false;
    }
    wifi_init_config_t cfg=WIFI_INIT_CONFIG_DEFAULT();
    cfg.nvs_enable=0;
    cfg.static_rx_buf_num=4;
    cfg.dynamic_rx_buf_num=8;
    cfg.dynamic_tx_buf_num=8;
    cfg.rx_ba_win=4;
    cfg.mgmt_sbuf_num=6;
    esp_log_level_set("wifi",ESP_LOG_ERROR);
    return esp_wifi_init(&cfg)==ESP_OK &&
        esp_wifi_set_storage(WIFI_STORAGE_RAM)==ESP_OK &&
        esp_wifi_set_mode(WIFI_MODE_STA)==ESP_OK &&
        esp_event_handler_register(WIFI_EVENT,ESP_EVENT_ANY_ID,event,NULL)==ESP_OK &&
        esp_event_handler_register(IP_EVENT,IP_EVENT_STA_GOT_IP,event,NULL)==ESP_OK;
}
static void scan_results(void) {
    uint16_t n=8;
    wifi_ap_record_t *aps=calloc(n,sizeof *aps);
    if (!aps || esp_wifi_scan_get_ap_records(&n,aps)!=ESP_OK) {
        n=0; esp_wifi_clear_ap_list();
    }
    portENTER_CRITICAL(&lock);
    found=0;
    for (int i=0;i<n;i++) {
        if (!aps[i].ssid[0]) continue;
        memcpy(networks[found],aps[i].ssid,32);
        networks[found++][32]=0;
    }
    portEXIT_CRITICAL(&lock);
    free(aps);
    atomic_store(&scanning,false);
}
static void run(void *arg) {
    bool active=false,sntp=false;
    Credentials c={0};
    unsigned delay=1;
    uint64_t due=0,scanUntil=0;
    uint32_t flags;
    if (!init_wifi()) {
        atomic_store(&initFailed,true);
        state("Wi-Fi resources unavailable");
        atomic_store(&scanning,false);
        for (;;) vTaskDelay(portMAX_DELAY);
        return;
    }
    for (;;) {
        flags=0;
        xTaskNotifyWait(0,UINT32_MAX,&flags,pdMS_TO_TICKS(500));
        uint64_t now=pl_now();
        if (flags&(LOST|CHANGE)) {
            if (sntp) esp_sntp_stop();
            sntp=false;
            invalidate();
            state("Reconnecting");
            due=now+delay*1000+esp_random()%500;
            if (delay<60) delay=delay>=32?60:delay*2;
        }
        if (flags&CHANGE) {
            if (active) esp_wifi_stop();
            active=false;
            portENTER_CRITICAL(&lock);
            c=saved;
            portEXIT_CRITICAL(&lock);
            due=now; delay=1;
            if (!c.enabled) state("Disabled");
        }
        if (!active && (c.enabled || (flags&SCAN))) {
            if (esp_wifi_start()!=ESP_OK) {
                state("Station start failed");
                atomic_store(&scanning,false);
                continue;
            }
            active=true;
        }
        if (flags&SCAN) {
            wifi_scan_config_t scan={.show_hidden=true};
            if (esp_wifi_scan_start(&scan,false)==ESP_OK) scanUntil=now+15000;
            else { atomic_store(&scanning,false); state("Scan busy"); }
        }
        if ((flags&SCAN_COMPLETE) || (scanUntil && now>=scanUntil)) {
            if (!(flags&SCAN_COMPLETE)) esp_wifi_scan_stop();
            scan_results(); scanUntil=0;
            if (!c.enabled && active) { esp_wifi_stop(); active=false; }
        }
        if (!c.enabled || !active) continue;
        if ((flags&GOT) && !(flags&(LOST|CHANGE))) {
            wifi_ap_record_t ap;
            if (esp_wifi_sta_get_ap_info(&ap)!=ESP_OK || strcmp((const char*)ap.ssid,c.ssid)) continue;
            atomic_store(&online,true);
            atomic_store(&reason,0);
            state("Connected"); delay=1;
            if (c.automatic && !sntp) {
                atomic_store(&acceptTime,true);
                esp_sntp_setoperatingmode(SNTP_OPMODE_POLL);
                esp_sntp_setservername(0,"pool.ntp.org");
                sntp_set_sync_interval(3600000);
                esp_sntp_init(); sntp=true;
            }
        }
        if (pl_network_online()) {
            wifi_ap_record_t ap;
            if (esp_wifi_sta_get_ap_info(&ap)==ESP_OK) atomic_store(&strength,ap.rssi);
        } else if (!scanUntil && now>=due) {
            wifi_config_t cfg={0};
            memcpy(cfg.sta.ssid,c.ssid,strlen(c.ssid));
            memcpy(cfg.sta.password,c.password,strlen(c.password));
            cfg.sta.threshold.authmode=WIFI_AUTH_WPA2_PSK;
            cfg.sta.pmf_cfg.capable=true;
            bool ok=esp_wifi_set_config(WIFI_IF_STA,&cfg)==ESP_OK && esp_wifi_connect()==ESP_OK;
            explicit_bzero(&cfg,sizeof cfg);
            state(ok?"Joining":"Retry pending");
            due=now+30000;
        }
    }
}
static bool ensure_worker(void) {
    if (worker) return !atomic_load(&initFailed);
    if (heap_caps_get_free_size(MALLOC_CAP_8BIT)<74000 ||
        xTaskCreatePinnedToCore(run,"plWifi",4096,NULL,1,&worker,1)!=pdPASS) {
        state("Insufficient memory"); return false;
    }
    return true;
}
static bool persist(const Credentials *next) {
    nvs_handle_t h;
    if (nvs_open("pl_network",NVS_READWRITE,&h)!=ESP_OK) return false;
    esp_err_t e=next?nvs_set_blob(h,"sta",next,sizeof *next):nvs_erase_all(h);
    bool ok=e==ESP_OK && nvs_commit(h)==ESP_OK;
    nvs_close(h);
    if (!ok) return false;
    invalidate();
    portENTER_CRITICAL(&lock);
    if (next) saved=*next;
    else explicit_bzero(&saved,sizeof saved);
    portEXIT_CRITICAL(&lock);
    if (worker) xTaskNotify(worker,CHANGE,eSetBits);
    return true;
}
bool pl_network_clear(void) { return persist(NULL); }
void pl_network_start(void) {
    nvs_handle_t h;
    if (nvs_open("pl_network",NVS_READONLY,&h)!=ESP_OK) return;
    size_t len=sizeof saved;
    if (nvs_get_blob(h,"sta",&saved,&len)!=ESP_OK || len!=sizeof saved ||
        saved.ssid[32] || saved.password[64]) memset(&saved,0,sizeof saved);
    nvs_close(h);
    if (saved.enabled && ensure_worker()) xTaskNotify(worker,CHANGE,eSetBits);
}
const char *pl_network_command(const cJSON *p,cJSON **out) {
    const char *action=pl_string(p,"action");
    if (!action) return "INVALID_PAYLOAD";
    if (!strcmp(action,"scan")) {
        if (!ensure_worker()) return "RESOURCE_EXHAUSTED";
        if (atomic_exchange(&scanning,true)) return "BUSY";
        xTaskNotify(worker,SCAN,eSetBits);
    } else if (!strcmp(action,"forget")) {
        if (!pl_network_clear()) return "STORAGE_ERROR";
    } else if (!strcmp(action,"save") || !strcmp(action,"disable") || !strcmp(action,"connect")) {
        Credentials next=saved;
        bool automatic;
        if (!pl_bool(p,"sntp",saved.automatic,&automatic)) return "INVALID_PAYLOAD";
        next.automatic=automatic;
        next.enabled=strcmp(action,"disable")!=0;
        if (!strcmp(action,"save")) {
            const char *ssid=pl_string(p,"ssid"), *pass=pl_string(p,"password");
            if (!ssid || !*ssid || strlen(ssid)>32 || !pass || strlen(pass)<8 || strlen(pass)>63)
                return "INVALID_PAYLOAD";
            memset(next.ssid,0,sizeof next.ssid);
            explicit_bzero(next.password,sizeof next.password);
            strcpy(next.ssid,ssid); strcpy(next.password,pass);
        }
        if (!next.ssid[0]) return "INVALID_PAYLOAD";
        if (next.enabled && !ensure_worker()) return "RESOURCE_EXHAUSTED";
        bool ok=persist(&next);
        explicit_bzero(&next,sizeof next);
        if (!ok) return "STORAGE_ERROR";
    } else if (strcmp(action,"status")) return "INVALID_PAYLOAD";
    char ip[16],names[8][33]; unsigned count;
    portENTER_CRITICAL(&lock);
    const char *status=atomic_state;
    memcpy(ip,address,sizeof ip);
    count=found;
    memcpy(names,networks,sizeof names);
    portEXIT_CRITICAL(&lock);
    *out=cJSON_CreateObject();
    if (!*out) return "RESOURCE_EXHAUSTED";
    cJSON_AddStringToObject(*out,"status",status);
    cJSON_AddStringToObject(*out,"ssid",saved.ssid);
    cJSON_AddBoolToObject(*out,"enabled",saved.enabled);
    cJSON_AddBoolToObject(*out,"sntp",saved.automatic);
    cJSON_AddBoolToObject(*out,"online",pl_network_online());
    cJSON_AddBoolToObject(*out,"scanning",atomic_load(&scanning));
    cJSON_AddNumberToObject(*out,"reason",atomic_load(&reason));
    if (pl_network_online()) {
        cJSON_AddStringToObject(*out,"ip",ip);
        cJSON_AddNumberToObject(*out,"rssi",atomic_load(&strength));
    }
    cJSON *list=cJSON_AddArrayToObject(*out,"networks");
    for (unsigned i=0;i<count;i++) cJSON_AddItemToArray(list,cJSON_CreateString(names[i]));
    return NULL;
}
