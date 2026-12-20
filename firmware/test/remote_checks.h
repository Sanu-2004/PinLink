// Exercise the real dispatcher with deterministic private-chat and NVS fixtures.
#define PINLINK_DEVICE_H
#define BIT64(i) (UINT64_C(1)<<(i))
#define NVS_READONLY 0
#define explicit_bzero(p,n) memset(p,0,n)
#define strdup(s) fixture_copy(s)
#include "telegram.h"
static char *fixture_copy(const char *s){
    char *v=malloc(strlen(s)+1);return strcpy(v,s);
}
static unsigned fixtureGeneration;
static char pl_device_name[]="Fixture";
static uint64_t pl_now(void){return 10000;}
static uint32_t esp_random(void){return 100;}
static esp_err_t nvs_get_str(int h,const char *k,char *s,size_t *n){return nvs_get_blob(h,k,s,n);}
static esp_err_t nvs_set_str(int h,const char *k,const char *s){return nvs_set_blob(h,k,s,strlen(s)+1);}
static esp_err_t nvs_erase_all(int h){(void)h;return ESP_OK;}
void tg_invalidate(void){fixtureGeneration++;}
unsigned tg_generation(void){return fixtureGeneration;}
unsigned tg_stack(void){return 0;}
unsigned tg_heap(void){return 0;}
bool pl_network_online(void){return true;}
uint32_t pl_network_generation(void){return 1;}
bool tg_submit(TgJob *job){(void)job;return false;}
TgJob *tg_result(void){return NULL;}
#include "../main/remote.c"
#undef strdup
#undef explicit_bzero
static void callback_for(int actor,const char *key,uint64_t now) {
    char buf[512];
    snprintf(buf,sizeof buf,"{\"callback_query\":{\"from\":{\"id\":%d,\"is_bot\":false},"
        "\"id\":\"9\",\"data\":\"%s\",\"message\":{\"message_id\":8,\"chat\":{\"id\":123,\"type\":\"private\"}}}}",actor,key);
    cJSON *json=pl_parse(buf,strlen(buf));assert(json);
    update(json,now);cJSON_Delete(json);
}
static void remote_checks(void) {
    assert(timed_seconds("12min 3s")==723 && timed_seconds("12 * 60 + 3")==723);
    assert(timed_seconds("1hr")==3600 && timed_seconds("500ms+500ms")==1);
    assert(!timed_seconds("500ms") && !timed_seconds("1hr 1s") && !timed_seconds("10+"));
    assert(!timed_seconds("3000000*3000000") && !timed_seconds("1min 3") && !timed_seconds("1.1"));
    init();assert(pl_install(c,&cfg,true));
    assert(allocate());
    cJSON *example=fixture_json("protocol/fixtures/remote-policy.json");
    Policy candidate=r->policy;
    assert(example && parse_policy(pl_field(example,"payload"),&candidate));
    assert(candidate.grants[23].mask==(READ_STATE|WRITE_TIMED|CANCEL_TIMED));
    assert(candidate.events[0].event==8 && candidate.events[0].id==23);
    assert(!pl_remote_allowed(c,23,candidate.grants[23],WRITE_STATE,1,9000));
    assert(pl_remote_allowed(c,23,candidate.grants[23],WRITE_TIMED,60,9000));
    assert(!pl_remote_allowed(c,23,candidate.grants[23],WRITE_TIMED,61,9000));
    cJSON_Delete(example);
    PlAction notify={0};
    example=cJSON_Parse("{\"type\":\"notify\",\"slot\":7}");
    assert(pl_action_json(example,&notify) && notify.type==SEND_NOTIFICATION && notify.values[0]==7);
    assert(pl_validate_action(&c->config,&notify)==PL_OK);
    cJSON_Delete(example);
    r->policy.user=r->policy.chat=123;
    r->policy.grants[23]=(Grant){.mask=WRITE_STATE,.high=1,.interval=1};
    strcpy(c->config.pins[19].label,"Hidden");
    r->policy.grants[23].mask=0;
    strcpy(c->config.pins[23].label,"Desk fixture");
    menu(0,"",NULL);assert(!strstr(r->pending,"Desk fixture") && r->nhandles==0);
    r->policy.grants[23].mask=READ_STATE;
    menu(0,"",NULL);assert(strstr(r->pending,"OFF") && r->nhandles==1);
    r->policy.grants[23].mask=READ_STATE|WRITE_STATE;
    menu(0,"",NULL);assert(strstr(r->pending,"OFF") && r->nhandles==3);
    r->policy.grants[23].mask=WRITE_STATE;
    assert(!pl_grant_valid(c,19,r->policy.grants[23]));
    menu(0,"Status",NULL);
    assert(r->pending && !strstr(r->pending,"Hidden") && !strstr(r->pending,"Value"));
    r->messageId=8;
    char key[25];strcpy(key,r->handles[0].key);
    callback_for(456,key,1000);assert(!levels[23]);
    callback_for(123,key,2000);assert(!levels[23] && r->handles[0].kind==CONFIRM);
    strcpy(key,r->handles[0].key);
    callback_for(123,key,3000);assert(levels[23]==1);
    pl_safe(c,23);
    callback_for(123,key,4500);assert(!levels[23]);
    menu(0,"",NULL);
    callback_for(123,r->handles[0].key,5500);
    strcpy(key,r->handles[0].key);
    r->policy.grants[23].mask=0;
    callback_for(123,key,6500);assert(!levels[23]);
    r->policy.grants[23]=(Grant){.mask=WRITE_TIMED,.seconds=5,.interval=1};
    Handle h={.endpoint=23,.generation=generation_of(23),.until=12000,.op=WRITE_TIMED,.value=2};
    assert(execute(h,8000) && levels[23]);
    assert(!execute(h,9500));
    pl_tick(c,10000);assert(!levels[23]);
    close_session();assert(!r->nhandles && !r->pending);
    r->linked=true;r->policy.enabled=true;r->policy.user=r->policy.chat=0;
    r->step=3;c->utcSeconds=1730000000;
    cJSON *reply=NULL;
    cJSON *req=cJSON_CreateObject();
    cJSON_AddStringToObject(req,"action","pair");
    cJSON_AddStringToObject(req,"epoch",pl_version.epoch);
    cJSON_AddNumberToObject(req,"configRevision",pl_version.revision);
    cJSON_AddNumberToObject(req,"revision",0);
    assert(!remote_command(req,&reply,10000,7));
    assert(pl_string(reply,"code") && !pl_field(reply,"token"));
    char raw[400];
    snprintf(raw,sizeof raw,"{\"message\":{\"date\":1730000000,\"from\":{\"id\":123,\"is_bot\":false},"
        "\"chat\":{\"id\":123,\"type\":\"private\"},\"text\":\"/pair %s\"}}",pl_string(reply,"code"));
    cJSON_Delete(reply);
    cJSON *msg=pl_parse(raw,strlen(raw));
    cJSON *chat=cJSON_GetObjectItem(cJSON_GetObjectItem(msg,"message"),"chat");
    cJSON_ReplaceItemInObject(chat,"type",cJSON_CreateString("group"));
    update(msg,10500);assert(!r->candidate);
    cJSON_ReplaceItemInObject(chat,"type",cJSON_CreateString("private"));
    cJSON_AddObjectToObject(cJSON_GetObjectItem(msg,"message"),"forward_origin");
    update(msg,10700);assert(!r->candidate);
    cJSON_DeleteItemFromObject(cJSON_GetObjectItem(msg,"message"),"forward_origin");
    update(msg,11000);cJSON_Delete(msg);
    assert(r->candidate==123 && !r->policy.user);
    cJSON_ReplaceItemInObject(req,"action",cJSON_CreateString("confirm"));
    cJSON_AddNumberToObject(req,"user",123);cJSON_AddNumberToObject(req,"chat",123);
    assert(equal(remote_command(req,&reply,12000,6),"INVALID_PAYLOAD"));
    assert(!remote_command(req,&reply,12000,7));cJSON_Delete(reply);
    assert(r->policy.user==123 && !r->expires);
    assert(equal(remote_command(req,&reply,13000,7),"REVISION_CONFLICT"));
    cJSON_Delete(req);
    r->policy.alerts=true;
    Alert a={.id=19,.event=1,.duration=1,.cooldown=10,.message="{name} {value} {utc}"};
    assert(!valid_alert(&r->policy,&a));
    r->policy.grants[19].mask=READ_STATE;
    r->policy.events[0]=a;
    c->samples[19]=(PlSample){.valid=true,.value=0};
    detect(15000,false);
    c->samples[19].value=1;
    detect(16000,false);detect(16999,false);assert(r->alert<0);
    detect(17000,false);assert(r->alert==0);
    char *alert=notification();assert(alert && strstr(alert,"Hidden 1 1730000000"));free(alert);
    r->policy.grants[19].mask=0;
    assert(!notification());
    r->policy.quietFrom=1320;r->policy.quietTo=360;
    c->minute=30;assert(quiet());c->minute=500;assert(!quiet());
    TgJob job={.method=TG_POLL,.status=429};
    job.reply=cJSON_Parse("{\"parameters\":{\"retry_after\":90}}");
    received(&job,20000);assert(r->after>=110000 && r->drain);cJSON_Delete(job.reply);
    // Replay a deterministic Bot API transcript through the production reply parser.
    r->after=0;r->tries=0;r->policy.alerts=false;
    job=(TgJob){.method=TG_ID,.status=200};
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":{\"is_bot\":true,\"username\":\"fixture_bot\"}}");
    received(&job,21000);assert(r->step==1 && equal(r->username,"fixture_bot"));cJSON_Delete(job.reply);
    job.method=TG_WEBHOOK;
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":{\"url\":\"\"}}");
    received(&job,22000);assert(r->step==2 && r->drain);cJSON_Delete(job.reply);
    job.method=TG_POLL;
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":[{\"update_id\":14,\"message\":{\"date\":1730000000,"
        "\"from\":{\"id\":123,\"is_bot\":false},\"chat\":{\"id\":123,\"type\":\"private\"},\"text\":\"/menu\"}}]}");
    received(&job,23000);assert(r->drain && !r->pending && r->offset==15);cJSON_Delete(job.reply);
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":[]}");
    received(&job,24000);assert(r->step==3 && !r->drain);cJSON_Delete(job.reply);
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":[{\"update_id\":15,\"message\":{\"date\":1730000000,"
        "\"from\":{\"id\":123,\"is_bot\":false},\"chat\":{\"id\":123,\"type\":\"private\"},\"text\":\"/menu\"}}]}");
    received(&job,25000);assert(r->pending && r->offset==16);
    received(&job,26000);assert(!r->pending && r->drain && r->offset==-1);cJSON_Delete(job.reply);
    job.status=401;job.reply=NULL;
    received(&job,27000);assert(r->after==UINT64_MAX && !r->nhandles);
    r->policy.grants[23].mask=WRITE_STATE;
    c->config.count=1;
    c->config.rules[0]=(PlRule){.enabled=true,.nodes=1,.tree={{.test=HIGH,.count=255,.pin=23}}};
    assert(!pl_grant_valid(c,23,r->policy.grants[23]));
    c->config.rules[0].tree[0]=(PlNode){.test=ABOVE,.pin=PL_PINS+HUMIDITY};
    a=(Alert){.event=9,.id=0};
    r->policy.grants[40].mask=1<<TEMPERATURE;
    assert(!valid_alert(&r->policy,&a));
    r->policy.grants[40].mask=1<<HUMIDITY;
    assert(valid_alert(&r->policy,&a));
    r->policy.ruleReads=1;
    menu(ENDPOINTS,"",NULL);
    assert(r->pending && strstr(r->pending,"Next rule") && !strstr(r->pending,"Hidden"));
    r->policy.grants[40].mask=0;
    free(r->pending);r->pending=NULL;
    menu(ENDPOINTS,"",NULL);assert(!r->pending);
    r->policy.enabled=false;
    r->checking=70000;
    job.method=TG_POLL;job.status=200;
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":[{\"update_id\":2222}]}");
    received(&job,28500);assert(!r->checking && r->offset==-1 && !r->pending);cJSON_Delete(job.reply);
    job.reply=cJSON_Parse("{\"ok\":true,\"result\":{}}");
    received(&job,29000);assert(r->drain && r->after>29000);cJSON_Delete(job.reply);
    for(unsigned status=403;status<=409;status+=6){
        job.status=status;job.reply=NULL;
        received(&job,30000);assert(r->after==UINT64_MAX && !r->nhandles);
    }
    r->policy.enabled=true;pl_version.revision++;
    remote_changed();
    assert(!remote_mask(23) && !r->policy.grants[40].mask);
    r->policy.grants[23]=(Grant){.mask=WRITE_STATE,.interval=1,.high=1,.maxOn=2};
    c->config.count=0;
    h=(Handle){.endpoint=23,.op=WRITE_STATE,.value=1,.until=31000,.generation=generation_of(23)};
    assert(!execute(h,31000));h.until=50000;
    assert(execute(h,32000) && c->outputs[23].offAt==34000);
    h.generation=generation_of(23);assert(execute(h,33000) && c->outputs[23].offAt==34000);
    pl_tick(c,34000);assert(!levels[23]);
    h.generation=generation_of(23);assert(execute(h,36000));
    close_session();assert(!levels[23]);
    h.generation=generation_of(23);assert(execute(h,38000));
    PlAction local=set(23,1);assert(pl_execute(c,&local,39000,true)==PL_OK);
    close_session();assert(levels[23]);
    pl_tick(c,40000);assert(!levels[23]);
    init();
    cfg.pins[4]=cfg.pins[23];
    cfg.pins[13]=(PlPin){.mode=PWM,.driver=SERVO_MODULE,.frequency=50,.resolution=14,
        .zero=1000,.full=2000,.travel=120,.safe=-1,.maxOnSeconds=3,.sample=100,.filter=1};
    PlRule *servo=rule(0,HIGH,4);
    servo->tree[0].count=255;
    servo->actions[0]=(PlAction){.type=DUTY,.angle=true,.count=1,.pins={13},.values={90},.delay=100};
    servo->actions[1]=servo->actions[0];servo->actions[1].values[0]=0;
    start(false);
    Grant trigger={.mask=READ_STATE|WRITE_STATE,.interval=1,.high=1};
    assert(!pl_grant_valid(c,4,trigger));
    trigger.mask|=WRITE_TRIGGER;
    assert(pl_grant_valid(c,4,trigger) && !pl_grant_valid(c,13,trigger));
    r->policy.grants[4]=trigger;
    menu(-1,"",NULL);
    assert(strstr(r->pending,"Choose a control") && !strstr(r->pending,"GPIO 13"));
    r->policy.grants[23].mask=0;
    menu(-1,"",NULL);r->messageId=8;
    assert(strstr(r->pending,"Runs automation") && strstr(r->pending,"Refresh"));
    callback_for(123,r->handles[0].key,41000);
    assert(!levels[4] && r->handles[0].kind==CONFIRM);
    callback_for(123,r->handles[0].key,42000);
    assert(levels[4]);
    pl_tick(c,42005);pl_tick(c,42110);assert(levels[13]>0);
    callback_for(123,r->handles[1].key,43000);
    callback_for(123,r->handles[0].key,44000);
    assert(!levels[4]);
    pl_tick(c,44005);pl_tick(c,44110);assert(!levels[13]);
    close_session();
    free(r);r=NULL;
}
