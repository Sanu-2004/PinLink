#include "telegram.h"
#include "network.h"
#include "device.h"
#include "esp_http_client.h"
#include "esp_crt_bundle.h"
#include "sdkconfig.h"
#if !CONFIG_MBEDTLS_HAVE_TIME_DATE || !CONFIG_MBEDTLS_CERTIFICATE_BUNDLE || defined(CONFIG_ESP_TLS_INSECURE)
#error "PinLink requires certificate dates, CA validation and secure TLS"
#endif
#include "esp_log.h"
#include "esp_heap_caps.h"
#include <stdatomic.h>
#include <string.h>
#include <stdio.h>

static const char *const methods[]={"getMe","getWebhookInfo","getUpdates","sendMessage",
    "editMessageText","answerCallbackQuery","setMyCommands"};
static atomic_uint epoch,stackMargin,minimumHeap;
unsigned tg_stack(void){return atomic_load(&stackMargin);}
unsigned tg_heap(void){return atomic_load(&minimumHeap);}
static QueueHandle_t requests,results;

void tg_invalidate(void) { atomic_fetch_add(&epoch,1); }
unsigned tg_generation(void) { return atomic_load(&epoch); }
static bool current(const TgJob *j) {
    return j->generation==tg_generation() && j->network==pl_network_generation() &&
        pl_network_online() && pl_now()<j->deadline;
}
// Owned exclusively by the Telegram worker. Never retry an ambiguous POST.
static esp_http_client_handle_t session;
static unsigned sessionEpoch,sessionNetwork;
static uint64_t openedAt,usedAt;
static void release_client(void) {
    if (session) esp_http_client_cleanup(session);
    session=0;
}
static void expire_client(void) {
    uint64_t now=pl_now();
    if (session && (sessionEpoch!=tg_generation() || sessionNetwork!=pl_network_generation() ||
        !pl_network_online() || now-usedAt>=8000 || now-openedAt>=300000)) release_client();
}
static void perform(TgJob *j) {
    enum { LIMIT=4096 };
    expire_client();
    if (!current(j) || j->method>TG_COMMANDS) return;
    if (heap_caps_get_free_size(MALLOC_CAP_8BIT)<(session?26000:53000) ||
        heap_caps_get_largest_free_block(MALLOC_CAP_8BIT)<(session?6000:19000)) { release_client(); j->status=-2; return; }
    char *response=NULL;
    char path[160];
    snprintf(path,sizeof path,"/bot%s/%s",j->token,methods[j->method]);
    esp_http_client_config_t cfg={
        .host="api.telegram.org",.path=path,.port=443,
        .transport_type=HTTP_TRANSPORT_OVER_SSL,.crt_bundle_attach=esp_crt_bundle_attach,
        .disable_auto_redirect=true,.method=HTTP_METHOD_POST,
        .timeout_ms=6000,.buffer_size=768,.buffer_size_tx=768,
    };
    if (!session) {
        session=esp_http_client_init(&cfg);
        sessionEpoch=j->generation;
        sessionNetwork=j->network;
        openedAt=pl_now();
    } else if (esp_http_client_set_url(session,path)!=ESP_OK) release_client();
    esp_http_client_handle_t h=session;
    int size=strlen(j->body),n=0;
    bool complete=false;
    if (h && current(j) &&
        esp_http_client_set_header(h,"Content-Type","application/json")==ESP_OK &&
        esp_http_client_open(h,size)==ESP_OK && current(j) &&
        esp_http_client_write(h,j->body,size)==size &&
        esp_http_client_fetch_headers(h)>=0) {
        j->status=esp_http_client_get_status_code(h);
        response=malloc(LIMIT+1);
        if (!response)j->status=-2;
        while (response && current(j) && n<LIMIT) {
            int amount=esp_http_client_read(h,response+n,LIMIT-n);
            if (amount<=0) break;
            n+=amount;
        }
        complete=esp_http_client_is_complete_data_received(h);
    }
    usedAt=pl_now();
    explicit_bzero(path,sizeof path);
    if (!response){release_client();return;}
    response[n]=0;
    if (current(j) && complete && n>0 && n<LIMIT) {
        unsigned tokens=0;
        for (int i=0;i<n;i++) if (strchr("{[,:",response[i])) tokens++;
        if (tokens<=320) j->reply=pl_parse(response,n);
    } else if (n>=LIMIT) j->status=-3;
    explicit_bzero(response,LIMIT+1);
    free(response);
    if (!j->reply || j->status!=200 || !current(j)) release_client();
}
static void poller(void *unused) {
    TgJob *job;
    for (;;) {
        if (xQueueReceive(requests,&job,pdMS_TO_TICKS(1000))!=pdTRUE) {expire_client();continue;}
        perform(job);
        atomic_store(&stackMargin,uxTaskGetStackHighWaterMark(NULL));
        atomic_store(&minimumHeap,heap_caps_get_minimum_free_size(MALLOC_CAP_8BIT));
        explicit_bzero(job->token,sizeof job->token);
        free(job->body);job->body=NULL;
        xQueueSend(results,&job,portMAX_DELAY);
    }
}
bool tg_submit(TgJob *j) {
    if (!requests) {
        esp_log_level_set("HTTP_CLIENT",ESP_LOG_NONE);
        esp_log_level_set("esp-tls",ESP_LOG_NONE);
        requests=xQueueCreate(1,sizeof(TgJob*));
        results=xQueueCreate(1,sizeof(TgJob*));
        if (!requests || !results || xTaskCreatePinnedToCore(poller,"plTelegram",6144,NULL,1,NULL,1)!=pdPASS) {
            if (requests) vQueueDelete(requests);
            if (results) vQueueDelete(results);
            requests=results=NULL;
            return false;
        }
    }
    return xQueueSend(requests,&j,0)==pdTRUE;
}
TgJob *tg_result(void) {
    TgJob *j=NULL;
    if (results) xQueueReceive(results,&j,0);
    return j;
}
