// Compile the outbound adapter against deterministic SDK boundaries, without sockets.
#define tg_invalidate adapter_invalidate
#define tg_generation adapter_generation
#define tg_submit adapter_submit
#define tg_result adapter_result
#define tg_heap adapter_heap
#define tg_stack adapter_stack
#define explicit_bzero(p,n) memset(p,0,n)
#define esp_crt_bundle_attach 123
enum { HTTP_METHOD_POST=2,HTTP_TRANSPORT_OVER_SSL=3,MALLOC_CAP_8BIT=1,pdTRUE=1,pdPASS=1,portMAX_DELAY=42,ESP_LOG_NONE=0 };
typedef struct {
    const char *host,*path;
    int port,transport_type,crt_bundle_attach,method,timeout_ms,buffer_size,buffer_size_tx;
    bool disable_auto_redirect;
} esp_http_client_config_t;
typedef int esp_http_client_handle_t;
typedef void *QueueHandle_t;
void adapter_invalidate(void);
static struct {
    const char *text;
    int status,openError,sent,position,closed,free;
    bool complete,disconnect;
} mock;
static int esp_http_client_init(esp_http_client_config_t *config) {
    assert(config->port==443 && !strcmp(config->host,"api.telegram.org"));
    assert(config->transport_type==HTTP_TRANSPORT_OVER_SSL && config->crt_bundle_attach==esp_crt_bundle_attach);
    assert(config->disable_auto_redirect && config->method==HTTP_METHOD_POST);
    assert(strstr(config->path,"/getUpdates"));
    return 1;
}
#define esp_http_client_set_header(h,k,v) ESP_OK
#define esp_http_client_set_url(h,path) ESP_OK
#define esp_http_client_open(h,n) mock.openError
#define esp_http_client_write(h,b,n) (mock.sent++,(n))
#define esp_http_client_fetch_headers(h) 0
#define esp_http_client_get_status_code(h) mock.status
static int esp_http_client_read(int h,char *buffer,int length) {
    assert(h && length>0);
    if (mock.disconnect)adapter_invalidate();
    int n=strlen(mock.text)-mock.position;
    if (n>length)n=length;
    if (n>13)n=13;
    memcpy(buffer,mock.text+mock.position,n);mock.position+=n;
    return n;
}
#define esp_http_client_is_complete_data_received(h) mock.complete
#define esp_http_client_cleanup(h) mock.closed++
#define heap_caps_get_free_size(x) mock.free
#define heap_caps_get_largest_free_block(x) mock.free
#define heap_caps_get_minimum_free_size(x) mock.free
#define uxTaskGetStackHighWaterMark(x) 1024
#define pdMS_TO_TICKS(ms) (ms)
// Model real calls so GCC accepts both checked and intentionally ignored results.
static int xQueueReceive(QueueHandle_t queue, void *item, unsigned wait) {
    (void)queue; (void)item; (void)wait;
    return 0;
}
#define xQueueCreate(n,size) ((n)==1?(void*)&mock:NULL)
static int xQueueSend(QueueHandle_t queue, const void *item, unsigned wait) {
    (void)queue; (void)item; (void)wait;
    return pdTRUE;
}
#define vQueueDelete(q) ((void)0)
#define xTaskCreatePinnedToCore(fn,name,stack,arg,pri,h,core) ((void)fn,pdPASS)
#define esp_log_level_set(tag,level) ((void)0)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wuninitialized"
#include "../main/telegram.c"
#pragma GCC diagnostic pop
static void adapter_checks(void) {
    TgJob j={.method=TG_POLL,.body="{}",.network=1,.deadline=11000};
    mock.text="{\"ok\":true,\"result\":[]}";mock.complete=true;mock.free=70000;mock.status=200;
    perform(&j);assert(j.reply && mock.sent==1 && !mock.closed);
    cJSON_Delete(j.reply);j.reply=NULL;mock.position=0;
    perform(&j);assert(j.reply && mock.sent==2 && !mock.closed);
    adapter_invalidate();j.generation=adapter_generation();
    expire_client();assert(mock.closed==1);
    cJSON_Delete(j.reply);j.reply=NULL;
    mock.openError=ESP_FAIL; // DNS, TLS hostname or certificate verification failed
    j.status=0;perform(&j);assert(!j.reply && !j.status && mock.sent==2 && mock.closed==2);
    mock.openError=0;mock.complete=false;
    perform(&j);assert(!j.reply && mock.closed==3);
    mock.position=0;mock.complete=true;mock.text="{invalid";
    perform(&j);assert(!j.reply);
    static char oversized[4200];memset(oversized,'a',sizeof oversized-1);
    mock.position=0;mock.text=oversized;perform(&j);assert(!j.reply && j.status==-3);
    mock.position=0;mock.text="{\"ok\":true}";mock.disconnect=true;
    perform(&j);assert(!j.reply);
    int sent=mock.sent;
    perform(&j);assert(mock.sent==sent);
    j.generation=adapter_generation();mock.free=10000;perform(&j);assert(j.status==-2 && mock.sent==sent);
    mock.free=70000;j.deadline=10000;perform(&j);assert(mock.sent==sent);
}
#undef explicit_bzero
#undef tg_invalidate
#undef tg_generation
#undef tg_submit
#undef tg_result
#undef tg_stack
#undef tg_heap
