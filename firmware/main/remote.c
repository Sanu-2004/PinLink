#include "remote.h"
#include "telegram.h"
#include "remote_policy.h"
#include "network.h"
#include "device.h"
#include "esp_random.h"
#include "nvs.h"
#include <stdio.h>
#include <inttypes.h>
#include <math.h>
#include <string.h>
#include <stdlib.h>

#define ENDPOINTS (PL_PINS+PL_SENSORS)
#define ALERTS 8
#define HANDLES 12
typedef struct {
    uint8_t event,id,prop,source;
    int32_t threshold;
    uint16_t cooldown,hysteresis,duration;
    uint8_t severity;
    char title[25];
    char message[85];
} Alert;
typedef struct {
    uint32_t format,revision;
    char epoch[33];
    uint64_t config;
    int64_t user,chat;
    bool enabled,alerts;
    uint16_t quietFrom,quietTo,minimum;
    uint32_t ruleReads;
    Grant grants[ENDPOINTS];
    Alert events[ALERTS];
} Policy;
enum {NAV=10,EDIT_VALUE,CONFIRM,RULE_PAGE,PICKER};
typedef struct {
    char key[25];
    unsigned generation;
    uint64_t until;
    int endpoint,op,value,kind;
} Handle;
typedef struct {
    Policy policy;
    char token[100],username[40],code[17];
    uint32_t pairingSession,net,checkSession;
    uint64_t checking;
    int64_t candidate,chat,offset;
    uint64_t expires,after,lastMessage,lastSent,lastUpdate,lastIncoming;
    uint64_t writeAt[PL_PINS],reported[ALERTS];
    uint32_t owned[PL_PINS],drops,sent,failures,history;
    int previous[ALERTS];
    uint64_t since[ALERTS];
    bool has[ALERTS],busy,edit,linked,drain;
    uint32_t applied,rejected,coalesced;
    uint64_t lastCommand;
    unsigned lastEndpoint;
    uint64_t sharedAt;
    const char *lastResult;
    unsigned step,tries,nhandles,attempts;
    const char *status;
    Handle handles[HANDLES],input;
    int64_t messageId;
    char *pending;
    TgMethod method;
    char ack[80];
    int alert;
    uint64_t alertUntil;
} Remote;
static Remote *r;
static const char *events[]={"off","motion","inactive","above","below","invalid","on","low",
    "timeout","rule","fault","restart","recovery","clockLost","clockReady","suppressed","notify","timer cancelled","schedule paused","schedule completed","schedule skipped","summary",NULL};
static bool storage(Policy *p,const char *token) {
    nvs_handle_t h;
    if (nvs_open("pl_telegram",NVS_READWRITE,&h)!=ESP_OK) return false;
    esp_err_t e=ESP_OK;
    if (p) e=nvs_set_blob(h,"policy",p,sizeof *p);
    if (e==ESP_OK && token) e=nvs_set_str(h,"token",token);
    if (!p && !token) e=nvs_erase_all(h);
    bool ok=e==ESP_OK && nvs_commit(h)==ESP_OK;
    nvs_close(h);
    return ok;
}
static void close_session(void) {
    tg_invalidate();r->checking=0;
    r->offset=-1; r->drain=true; r->step=0; r->nhandles=0; r->input.until=0;
    r->messageId=0;r->ack[0]=0;r->edit=false;
    free(r->pending); r->pending=NULL;
    if (r->alert>=0) r->drops++;
    r->alert=-1; r->lastUpdate=0;
    pl_core.remoteEdges=0;
    for(unsigned i=0;i<PL_TIMERS;i++)if(pl_core.timers[i].remote)pl_core.timers[i].used=false;
    for(unsigned i=0;i<pl_core.config.count;i++){
        PlRuleState *state=pl_core.rules+i;
        if(state->remotePending){
            state->timing=false;state->edgeLatch=0;state->remotePending=false;
        }
    }
    for (unsigned i=0;i<PL_PINS;i++) {
        if (pl_core.outputs[i].remoteAction) pl_safe(&pl_core,i);
        if (r->owned[i] && r->owned[i]==pl_core.outputs[i].generation) pl_safe(&pl_core,i);
        r->owned[i]=0;
    }
}
static void end_pair(void) {
    r->expires=0;r->candidate=r->chat=0;r->attempts=0;
    explicit_bzero(r->code,sizeof r->code);
}
static bool save(Policy *p) {
    p->format=4;
    p->revision=r->policy.revision+1;
    if (!p->revision || p->revision>=INT32_MAX) return false;
    strcpy(p->epoch,pl_version.epoch);
    p->config=pl_version.revision;
    if (!storage(p,NULL)) return false;
    close_session();end_pair();
    r->policy=*p;r->sharedAt=pl_now();
    memset(r->has,0,sizeof r->has);
    memset(r->since,0,sizeof r->since);
    memset(r->reported,0,sizeof r->reported);
    r->after=0; r->tries=0; r->history=pl_core.historySeq;
    r->status=p->enabled?"Connecting":"Disabled";
    return true;
}
static bool bound(void) {
    return r && !strcmp(r->policy.epoch,pl_version.epoch) && r->policy.config==pl_version.revision;
}
unsigned remote_mask(unsigned id) {
    return bound() && r->policy.enabled && r->policy.user && id<ENDPOINTS ? r->policy.grants[id].mask:0;
}
void remote_changed(void) {
    if (!r || bound()) return;
    close_session();end_pair();
    memset(r->policy.grants,0,sizeof r->policy.grants);
    memset(r->policy.events,0,sizeof r->policy.events);
    r->policy.ruleReads=0;r->policy.alerts=false;
    if (!save(&r->policy)) {r->policy.enabled=false;r->status="Storage error";}
}
void remote_reconnect_changed(uint64_t previousRevision) {
    if (!r) return;
    if (strcmp(r->policy.epoch,pl_version.epoch) || r->policy.config != previousRevision ||
        pl_version.revision != previousRevision+1) {
        remote_changed();
        return;
    }
    Policy *next=malloc(sizeof *next);
    if (!next) { remote_changed(); return; }
    *next=r->policy;
    next->config=pl_version.revision;
    next->revision++;
    if (!next->revision || next->revision>=INT32_MAX || !storage(next,NULL)) {
        free(next);
        remote_changed();
        return;
    }
    r->policy=*next;
    free(next);
    // Endpoint permissions are unchanged. Invalidate old menu handles.
    r->nhandles=0;
    end_pair();
}
static bool allocate(void) {
    if (r) return true;
    r=calloc(1,sizeof *r);
    if (!r) return false;
    r->alert=-1;r->offset=-1;r->drain=true;r->status="Disabled";
    strcpy(r->policy.epoch,pl_version.epoch);
    r->policy.config=pl_version.revision;
    r->policy.minimum=10;
    return true;
}
void remote_start(void) {
    nvs_handle_t h;
    if (nvs_open("pl_telegram",NVS_READONLY,&h)!=ESP_OK) return;
    if (allocate()) {
        size_t len=sizeof(Policy),t=sizeof r->token;
        if (nvs_get_blob(h,"policy",&r->policy,&len)!=ESP_OK || len!=sizeof(Policy) ||
            r->policy.format!=4 || r->policy.epoch[32] ||
            nvs_get_str(h,"token",r->token,&t)!=ESP_OK || !pl_token_format(r->token)) {
            explicit_bzero(r,sizeof *r);free(r);r=NULL;
        }
    }
    nvs_close(h);
    remote_changed();
}
bool remote_reset(void) {
    if (r) { close_session();end_pair();r->policy.enabled=false;explicit_bzero(r->token,sizeof r->token); }
    return storage(NULL,NULL);
}
static bool valid_alert(const Policy *p,const Alert *a) {
    if (a->event==0 || a->event>=sizeof events/sizeof *events-1) return false;
    if (a->event==21 || a->event==11 || a->event==12 || a->event==13 || a->event==14) return true;
    if (a->event==9 || a->event==10 || a->event==15 || a->event==16 || (a->event>=18 && a->event<=20)) {
        if (a->id>=pl_core.config.count) return false;
        const PlRule *rule=pl_core.config.rules+a->id;
        if(a->event>=18 && rule->tree[0].test!=CALENDAR && rule->tree[0].test!=INTERVAL)return false;
        for (int i=0;i<rule->nodes;i++) {
            const PlNode *n=rule->tree+i;
            if (n->test<=OR || n->test>=PHONE_CONNECTED) continue;
            if (n->pin>=PL_PINS) {
                unsigned index=n->pin-PL_PINS;
                if (index>=PL_SENSORS*PROPERTIES || !(p->grants[PL_PINS+index/PROPERTIES].mask&(1u<<(index%PROPERTIES)))) return false;
            } else if (!(p->grants[n->pin].mask&READ_STATE)) return false;
        }
        uint64_t pins=pl_targets(rule);
        for(int i=0;i<PL_PINS;i++)if ((pins&BIT64(i)) && !(p->grants[i].mask&READ_STATE))return false;
        return true;
    }
    if (a->id>=ENDPOINTS) return false;
    if ((a->event>=6 || a->event==1 || a->event==2) && a->id>=PL_PINS)return false;
    if (a->event>=6 && pl_core.config.pins[a->id].mode!=OUTPUT && pl_core.config.pins[a->id].mode!=PWM)return false;
    if ((a->event==1 || a->event==2) && pl_core.config.pins[a->id].mode!=INPUT)return false;
    return a->id>=PL_PINS ? a->prop<PROPERTIES && (p->grants[a->id].mask&(1u<<a->prop)):
        (p->grants[a->id].mask&READ_STATE)!=0;
}
static bool parse_policy(const cJSON *p,Policy *next) {
    int n;
    const cJSON *grants=pl_field(p,"grants"),*alerts=pl_field(p,"events");
    if (!cJSON_IsArray(grants) || !cJSON_IsArray(alerts) || cJSON_GetArraySize(alerts)>ALERTS ||
        cJSON_GetArraySize(grants)>ENDPOINTS) return false;
    memset(next->grants,0,sizeof next->grants);
    memset(next->events,0,sizeof next->events);
    const cJSON *row;
#define READ(obj,k,v,lo,hi,def) do {if (!pl_int(obj,k,lo,hi,def,&n)) return false;v=n;}while(0)
    uint64_t used=0;
    cJSON_ArrayForEach(row,grants) {
        int id;
        READ(row,"id",id,0,ENDPOINTS-1,-1);
        if (used&BIT64(id)) return false;
        used|=BIT64(id);
        Grant *g=next->grants+id;
        READ(row,"mask",g->mask,1,31,0);
        READ(row,"min",g->low,0,1000,0);
        READ(row,"max",g->high,0,1000,1);
        READ(row,"seconds",g->seconds,0,3600,0);
        READ(row,"maxOn",g->maxOn,0,3600,0);
        READ(row,"interval",g->interval,1,3600,1);
        if (!pl_grant_valid(&pl_core,id,*g))return false;
    }
    next->ruleReads=0;
    const cJSON *visible=pl_field(p,"ruleReads");
    if (visible && (!cJSON_IsArray(visible) || cJSON_GetArraySize(visible)>PL_RULES))return false;
    cJSON_ArrayForEach(row,visible) {
        if (!cJSON_IsNumber(row) || row->valuedouble!=row->valueint || row->valueint<0 ||
            row->valueint>=pl_core.config.count || !valid_alert(next,&(Alert){.event=9,.id=row->valueint}))return false;
        next->ruleReads|=UINT32_C(1)<<row->valueint;
    }
    if (!pl_bool(p,"alerts",false,&next->alerts)) return false;
    READ(p,"quietFrom",next->quietFrom,0,1439,0);
    READ(p,"quietTo",next->quietTo,0,1439,0);
    READ(p,"minimum",next->minimum,2,3600,10);
    unsigned index=0;
    cJSON_ArrayForEach(row,alerts) {
        Alert *a=next->events+index++;
        const char *text=pl_string(row,"message");
        if (!text || strlen(text)>=sizeof a->message) return false;
        strcpy(a->message,text);
        READ(row,"event",a->event,0,21,-1);
        if (!a->event)continue;
        READ(row,"id",a->id,0,ENDPOINTS-1,0);
        READ(row,"property",a->prop,0,PROPERTIES-1,0);
        READ(row,"threshold",a->threshold,-10000,200000,0);
        READ(row,"cooldown",a->cooldown,1,65535,60);
        READ(row,"hysteresis",a->hysteresis,0,65535,0);
        const char *title=pl_string(row,"title");
        if (title && strlen(title)>=sizeof a->title)return false;
        if (title)strcpy(a->title,title);
        READ(row,"seconds",a->duration,0,65535,0);
        READ(row,"severity",a->severity,0,2,0);
        READ(row,"origin",a->source,0,3,0);
        if (!valid_alert(next,a))return false;
    }
    return true;
#undef READ
}
static cJSON *report(void) {
    cJSON *o=cJSON_CreateObject();
    if (!o) return NULL;
    Policy *p=&r->policy;
#define N(k,v) cJSON_AddNumberToObject(o,k,v)
#define B(k,v) cJSON_AddBoolToObject(o,k,v)
    B("triggerGrants",true);
    N("revision",p->revision); N("configRevision",pl_version.revision);
    cJSON_AddStringToObject(o,"epoch",pl_version.epoch);
    cJSON_AddStringToObject(o,"status",r->status);
    cJSON_AddStringToObject(o,"bot",r->username);
    B("enabled",p->enabled); B("hasToken",r->token[0]!=0);B("alerts",p->alerts);
    N("user",p->user); N("candidate",r->candidate);N("candidateChat",r->chat);
    N("drops",r->drops);N("accepted",r->sent);N("failures",r->failures);
    N("quietFrom",p->quietFrom);N("quietTo",p->quietTo);N("minimum",p->minimum);
    N("lastAcceptedMs",r->lastSent);N("coalesced",r->coalesced);
    N("tlsStack",tg_stack());N("heapMinimum",tg_heap());
    N("applied",r->applied);N("rejected",r->rejected);
    N("lastCommandMs",r->lastCommand);N("lastEndpoint",r->lastEndpoint);
    cJSON_AddStringToObject(o,"lastResult",r->lastResult?r->lastResult:"None");
    cJSON *rules=cJSON_AddArrayToObject(o,"ruleReads");
    for (unsigned i=0;i<pl_core.config.count;i++)if(p->ruleReads&(UINT32_C(1)<<i))
        cJSON_AddItemToArray(rules,cJSON_CreateNumber(i));
    cJSON *list=cJSON_AddArrayToObject(o,"grants");
    for (unsigned i=0;i<ENDPOINTS;i++) {
        Grant *g=p->grants+i;
        if (!g->mask)continue;
        cJSON *j=cJSON_CreateObject();cJSON_AddItemToArray(list,j);
        cJSON_AddNumberToObject(j,"id",i);cJSON_AddNumberToObject(j,"mask",g->mask);
        cJSON_AddNumberToObject(j,"maxOn",g->maxOn);
        cJSON_AddNumberToObject(j,"min",g->low);cJSON_AddNumberToObject(j,"max",g->high);
        cJSON_AddNumberToObject(j,"seconds",g->seconds);cJSON_AddNumberToObject(j,"interval",g->interval);
    }
    list=cJSON_AddArrayToObject(o,"events");
    for (unsigned i=0;i<ALERTS;i++) {
        Alert *a=p->events+i;
        bool trailing=true;
        for(unsigned k=i;k<ALERTS;k++)if(p->events[k].event)trailing=false;
        if(trailing)break;
        cJSON *j=cJSON_CreateObject();cJSON_AddItemToArray(list,j);
        cJSON_AddStringToObject(j,"message",a->message);
        cJSON_AddStringToObject(j,"title",a->title);
        cJSON_AddNumberToObject(j,"seconds",a->duration);
        cJSON_AddNumberToObject(j,"severity",a->severity);
        cJSON_AddNumberToObject(j,"origin",a->source);
        cJSON_AddNumberToObject(j,"event",a->event);cJSON_AddNumberToObject(j,"id",a->id);
        cJSON_AddNumberToObject(j,"property",a->prop);cJSON_AddNumberToObject(j,"threshold",a->threshold);
        cJSON_AddNumberToObject(j,"hysteresis",a->hysteresis);cJSON_AddNumberToObject(j,"cooldown",a->cooldown);
    }
    return o;
#undef N
#undef B
}
const char *remote_command(const cJSON *p,cJSON **out,uint64_t now,uint32_t session) {
    if (!allocate()) return "RESOURCE_EXHAUSTED";
    const char *op=pl_string(p,"action");
    if (!op) return "INVALID_PAYLOAD";
    bool pair=false;
    if (strcmp(op,"status")) {
        int rev;
        const char *epoch=pl_string(p,"epoch");
        const cJSON *cv=pl_field(p,"configRevision");
        if (!epoch || strcmp(epoch,pl_version.epoch) || !cJSON_IsNumber(cv) ||
            cv->valuedouble!=pl_version.revision || !pl_int(p,"revision",0,INT32_MAX-1,-1,&rev) ||
            (uint32_t)rev!=r->policy.revision) return "REVISION_CONFLICT";
        if (!strcmp(op,"testBot")) {
            if (r->policy.enabled || r->checking || !r->token[0] || !pl_network_online() || !pl_core.clockValid)return "BUSY";
            close_session();
            r->net=pl_network_generation();r->linked=true;
            r->checking=now+45000;r->checkSession=session;r->after=0;r->tries=0;
            r->status="Testing bot";
        } else if (!strcmp(op,"pair")) {
            if (!r->policy.enabled || r->policy.user || r->step!=3 || !r->linked) return "BUSY";
            end_pair(); r->pairingSession=session;
            uint8_t random[8];esp_fill_random(random,sizeof random);pl_hex(r->code,random,sizeof random);
            r->expires=now+120000;pair=true;
        } else if (!strcmp(op,"testAlert")) {
            if (!r->policy.user || !r->policy.alerts || !r->linked || r->alert>=0) return "BUSY";
            r->alert=ALERTS;r->alertUntil=now+30000;
        } else {
            Policy *next=malloc(sizeof *next);
            if (!next)return "RESOURCE_EXHAUSTED";
            *next=r->policy;
            bool valid=true;
            const char *token=NULL;
            if (!strcmp(op,"token") || !strcmp(op,"forget")) {
                token=!strcmp(op,"forget")?"":pl_string(p,"token");
                valid=!strcmp(op,"forget") || pl_token_format(token);
                memset(next,0,sizeof *next);next->minimum=10;
            } else if (!strcmp(op,"confirm")) {
                const cJSON *u=pl_field(p,"user"),*chat=pl_field(p,"chat");
                valid=r->candidate && session==r->pairingSession && now<r->expires &&
                    cJSON_IsNumber(u) && cJSON_IsNumber(chat) &&
                    u->valuedouble==r->candidate && chat->valuedouble==r->chat;
                next->user=r->candidate;next->chat=r->chat;
            } else if (!strcmp(op,"enable")) {
                valid=pl_bool(p,"enabled",false,&next->enabled) && (!next->enabled || r->token[0]);
            } else if (!strcmp(op,"apply")) valid=next->user && parse_policy(p,next);
            else if (!strcmp(op,"deny") || !strcmp(op,"revoke")) {
                if (!strcmp(op,"revoke")) next->user=next->chat=0;
                memset(next->grants,0,sizeof next->grants);
                memset(next->events,0,sizeof next->events);
                next->ruleReads=0;next->alerts=false;
            } else valid=false;
            bool ok=valid && save(next);
            free(next);
            if (!valid) return "INVALID_PAYLOAD";
            if (!ok) return "STORAGE_ERROR";
            if (token) {
                explicit_bzero(r->token,sizeof r->token);r->username[0]=0;
                if (!storage(NULL,token)) return "STORAGE_ERROR";
                strcpy(r->token,token);
            }
        }
    }
    *out=report();
    if (!*out)return "RESOURCE_EXHAUSTED";
    if (pair)cJSON_AddStringToObject(*out,"code",r->code);
    return NULL;
}

static int64_t number(const cJSON *o,const char *k) {
    const cJSON *v=pl_field(o,k);
    if (!cJSON_IsNumber(v) || !(v->valuedouble>0 && v->valuedouble<=4503599627370495.0))return 0;
    int64_t i=v->valuedouble;
    return i==v->valuedouble?i:0;
}
static const char *label(int i) {
    return i>=PL_PINS ? pl_core.config.sensors[i-PL_PINS].name:pl_core.config.pins[i].label;
}
static bool reading(int id,int prop,int *v) {
    if (id>=PL_PINS) {
        PlReading *b=pl_core.readings+id-PL_PINS;
        *v=b->values[prop];
        return b->valid;
    }
    PlPin *p=pl_core.config.pins+id;
    if (p->mode==INPUT || p->mode==ADC) {
        *v=pl_core.samples[id].value;
        return pl_core.samples[id].valid;
    }
    *v=pl_core.outputs[id].value;
    return !pl_core.outputs[id].fault;
}
static unsigned generation_of(int i) {
    return i<PL_PINS?pl_core.outputs[i].generation:0;
}
static void button(cJSON *keys,const char *text,int i,int op,int value,int kind) {
    if (r->nhandles>=HANDLES) return;
    Handle *h=r->handles+r->nhandles++;
    *h=(Handle){.endpoint=i,.op=op,.value=value,.kind=kind,.generation=generation_of(i),.until=pl_now()+60000};
    uint8_t bytes[12];esp_fill_random(bytes,sizeof bytes);pl_hex(h->key,bytes,sizeof bytes);
    cJSON *row=cJSON_CreateArray(),*b=cJSON_CreateObject();
    if (!row || !b) {cJSON_Delete(row);cJSON_Delete(b);return;}
    cJSON_AddItemToArray(keys,row);cJSON_AddItemToArray(row,b);
    cJSON_AddStringToObject(b,"text",text);cJSON_AddStringToObject(b,"callback_data",h->key);
}
// Pack adjacent controls without changing their opaque callback handles.
static void pair_buttons(cJSON *keys) {
    int count=cJSON_GetArraySize(keys);
    if (count<2)return;
    cJSON *last=cJSON_DetachItemFromArray(keys,count-1);
    cJSON *b=cJSON_DetachItemFromArray(last,0);
    if (b)cJSON_AddItemToArray(cJSON_GetArrayItem(keys,count-2),b);
    cJSON_Delete(last);
}
static const char *control_name(int id) {
    if (*label(id))return label(id);
    if(id>=PL_PINS)return "Sensor";
    const PlPin *p=pl_core.config.pins+id;
    if(p->driver==SERVO_MODULE)return "Servo";
    switch(p->mode){
        case ADC:return "Analog";
        case INPUT:return "Input";
        case PWM:return "PWM";
        default:return "Switch";
    }
}
static void menu(int start,const char *note,const Handle *confirm) {
    r->nhandles=0;
    cJSON *o=cJSON_CreateObject();
    bool edit=r->edit && r->messageId>0;
    r->edit=false;
    if (edit)cJSON_AddNumberToObject(o,"message_id",r->messageId);
    cJSON_AddNumberToObject(o,"chat_id",r->policy.chat);
    cJSON *keys=cJSON_AddArrayToObject(cJSON_AddObjectToObject(o,"reply_markup"),"inline_keyboard");
    char text[512];
    int visible[ENDPOINTS],total=0;
    for(int k=0;k<ENDPOINTS;k++)if(r->policy.grants[k].mask)visible[total++]=k;
    int page=start<0?-start-1:0;
    bool picker=start<0 && total>1;
    if(start<0)start=0;
    int i=start>=ENDPOINTS?0:start;
    for(int n=0;n<ENDPOINTS && !r->policy.grants[i].mask;n++) i=(i+1)%ENDPOINTS;
    Grant g=r->policy.grants[i];
    snprintf(text,sizeof text,"%s\n%s",pl_device_name,note);
    if(picker) {
        int pages=(total+5)/6;
        page%=pages;
        snprintf(text,sizeof text,"🏠 %s  ·  Devices\nChoose a control  ·  %d / %d",pl_device_name,page+1,pages);
        for(int k=page*6;k<total && k<page*6+6;k++) {
            int id=visible[k];
            char title[96];
            snprintf(title,sizeof title,"%s %d · %s",id<PL_PINS?"GPIO":"Module",id,control_name(id));
            button(keys,title,id,0,0,NAV);
            if(k%2)pair_buttons(keys);
        }
        if(pages>1) {
            button(keys,"‹ Previous",(page+pages-1)%pages,0,0,PICKER);
            button(keys,"Next ›",(page+1)%pages,0,0,PICKER);
            pair_buttons(keys);
        }
    } else if(start>=ENDPOINTS && r->policy.ruleReads) {
        unsigned index=(start-ENDPOINTS)%PL_RULES;
        for(unsigned k=0;k<PL_RULES && !(r->policy.ruleReads&(UINT32_C(1)<<index));k++)index=(index+1)%PL_RULES;
        if(!valid_alert(&r->policy,&(Alert){.event=9,.id=index})){cJSON_Delete(o);return;}
        const PlRule *rule=pl_core.config.rules+index;
        const PlRuleState *state=pl_core.rules+index;
        snprintf(text,sizeof text,"%s\n%s\n%s",pl_device_name,rule->name,
            !rule->enabled?"Disabled":!state->initialized?"Waiting":state->healthy?"Active":"Inhibited");
        if (state->last)snprintf(text+strlen(text),sizeof text-strlen(text),"\nLast event %us ago",
            (unsigned)((pl_now()-state->last)/1000));
        if (rule->tree[0].test==CALENDAR)snprintf(text+strlen(text),sizeof text-strlen(text),
            "\nScheduled %02u:%02u local",rule->tree[0].low/60,rule->tree[0].low%60);
        for(unsigned k=0,shown=0;k<PL_HISTORY && k<pl_core.historySeq && shown<3;k++) {
            PlHistory *entry=pl_core.history+(pl_core.historySeq-k-1)%PL_HISTORY;
            if (entry->time<r->sharedAt || entry->rule!=rule->id || !entry->reason)continue;
            snprintf(text+strlen(text),sizeof text-strlen(text),"\n%us ago: %s",
                (unsigned)((pl_now()-entry->time)/1000),entry->reason);
            shown++;
        }
        button(keys,"Next rule",ENDPOINTS+(index+1)%PL_RULES,0,0,RULE_PAGE);
        button(keys,"🏠 Devices",0,0,0,PICKER);pair_buttons(keys);
    } else if (confirm) {
        snprintf(text,sizeof text,"%s\n%s (#%d) - %s %d%s?",pl_device_name,label(i),i,
            confirm->op==WRITE_TIMED?"ON for":confirm->op==CANCEL_TIMED?"Cancel timer, set OFF":"Set",
            confirm->value,confirm->op==WRITE_TIMED?" seconds":"");
        if (confirm->op==WRITE_STATE && pl_core.config.pins[i].mode==OUTPUT)
            snprintf(text,sizeof text,"%s\nGPIO %d · %s\nTurn %s?",pl_device_name,i,control_name(i),confirm->value?"ON":"OFF");
        if (g.mask&WRITE_TRIGGER) {snprintf(text+strlen(text),sizeof text-strlen(text),"\nRuns automation, including while Bluetooth is disconnected.");}
        button(keys,"Confirm",i,confirm->op,confirm->value,CONFIRM);
        button(keys,"Cancel",i,0,0,NAV);pair_buttons(keys);
    } else if (g.mask) {
#define LINE(...) snprintf(text+strlen(text),sizeof text-strlen(text),__VA_ARGS__)
        if (i<PL_PINS) {LINE("\nGPIO %d %s",i,control_name(i));}
        else {LINE("\n%s (#%d)",control_name(i),i);}
        if (i<PL_PINS && (g.mask&WRITE_TRIGGER)) {LINE("\nRuns automation");}
        if (i>=PL_PINS) {
            const char *units[]={"C","%","hPa","cm","lux"};
            for(int p=0;p<PROPERTIES;p++)if (g.mask&(1u<<p)) {
                int v;
                if (reading(i,p,&v)) {LINE("\n%s %.1f %s (%us ago)",pl_properties[p],v/(p==LUX?1.:10.),units[p],(unsigned)((pl_now()-pl_core.readings[i-PL_PINS].sampled)/1000));}
                else {LINE("\n%s unavailable",pl_properties[p]);}
            }
        } else {
            PlPin *p=pl_core.config.pins+i;
            const char *unit=p->driver==SERVO_MODULE?" degrees":p->mode==PWM?" / 1000":"";
            if (g.mask&READ_STATE) {
                int v;
                if (reading(i,0,&v)) {
                    if(p->mode==OUTPUT){LINE("\n%s",v?"🟢 ON":"⚪ OFF");}
                    else if(p->driver==SERVO_MODULE && v<0){LINE("\nSignal released");}
                    else {LINE("\nValue %d%s",v,unit);}
                }
                else {LINE("\nUnavailable");}
                if (p->mode==ADC || p->mode==INPUT) {
                    PlSample *s=pl_core.samples+i;
                    if (s->valid) {LINE(" (%us ago)",(unsigned)((pl_now()-s->sampled)/1000));}
                    if (p->mode==ADC && s->valid) {LINE("\nRaw %d",s->raw);}
                    if (p->driver==PIR_MODULE && s->motionAt) {LINE("\nMotion %us ago",(unsigned)((pl_now()-s->motionAt)/1000));}
                }
                uint64_t until=pl_core.outputs[i].pulseUntil,now=pl_now();
                if (until>now) {LINE("\nRemaining %u s",(unsigned)((until-now+999)/1000));}
            }
            if (g.mask&WRITE_STATE) {
                if (p->mode==OUTPUT) {
                    if (g.high)button(keys,"🟢 ON",i,WRITE_STATE,1,0);
                    if (!g.low)button(keys,"⚪ OFF",i,WRITE_STATE,0,0);
                    if(g.high && !g.low)pair_buttons(keys);
                } else {
                    char desc[60];snprintf(desc,sizeof desc,"Set %u to %u%s",g.low,g.high,unit);
                    button(keys,desc,i,WRITE_STATE,0,EDIT_VALUE);
                    unsigned presets[]={g.low,(g.low+g.high)/2,g.high};
                    for(unsigned j=0;j<3;j++) {
                        if(j && presets[j]==presets[j-1])continue;
                        snprintf(desc,sizeof desc,"%u%s",presets[j],unit);
                        button(keys,desc,i,WRITE_STATE,presets[j],0);
                    }
                }
            }
            if (g.mask&WRITE_TIMED) {
                button(keys,"ON for seconds",i,WRITE_TIMED,0,EDIT_VALUE);
                if (g.seconds>=10)button(keys,"ON for 10 s",i,WRITE_TIMED,10,0);
                if (g.seconds>=60)button(keys,"ON for 1 min",i,WRITE_TIMED,60,0);
            }
            if (g.mask&CANCEL_TIMED)button(keys,"Cancel remote timer",i,CANCEL_TIMED,0,0);
        }
        button(keys,"↻ Refresh",i,0,0,NAV);
        if(total>1){button(keys,"🏠 Devices",0,0,0,PICKER);pair_buttons(keys);}
    } else {LINE("\nNo shared controls");}
#undef LINE
    if (!confirm && start<ENDPOINTS && r->policy.ruleReads)button(keys,"Rule status",ENDPOINTS,0,0,RULE_PAGE);
    snprintf(text+strlen(text),sizeof text-strlen(text),"\n\n🕒 %02u:%02u UTC  ·  Valid for 60 s\n/menu to reopen",(unsigned)(pl_core.utcSeconds/3600%24),(unsigned)(pl_core.utcSeconds/60%60));
    cJSON_AddStringToObject(o,"text",text);
    free(r->pending);r->pending=cJSON_PrintUnformatted(o);r->method=edit?TG_EDIT:TG_SEND;
    cJSON_Delete(o);
}

static bool execute(Handle h,uint64_t now) {
    int i=h.endpoint;
    if (i>=PL_PINS || !bound() || !pl_fresh(now,h.until,generation_of(i),h.generation) ||
        !pl_remote_allowed(&pl_core,i,r->policy.grants[i],h.op,h.value,
            r->writeAt[i]?now-r->writeAt[i]:UINT64_MAX))return false;
    PlPin *p=pl_core.config.pins+i;
    PlOutput *o=pl_core.outputs+i;
    if (h.op==CANCEL_TIMED && (!o->timed || !r->owned[i] || r->owned[i]!=o->generation))return false;
    if (h.op==WRITE_TIMED && (o->value!=0 || o->timed || o->pulseUntil ||
        h.value*1000<p->minSwitchMs))return false;
    PlAction a={.type=p->mode==PWM?DUTY:SET,.angle=p->driver==SERVO_MODULE,
        .count=1,.pins={i},.values={h.op==WRITE_TIMED?1:h.value}};
    bool transition=o->value!=a.values[0] && (r->policy.grants[i].mask&WRITE_TRIGGER);
    if (pl_validate_action(&pl_core.config,&a)!=PL_OK || pl_execute(&pl_core,&a,now,false)!=PL_OK)return false;
    if (transition)pl_core.remoteEdges|=BIT64(i);
    unsigned maxOn=r->policy.grants[i].maxOn;
    if (maxOn && (a.angle || a.values[0])) {
        uint64_t deadline=now+maxOn*1000u;
        if (!o->offAt || deadline<o->offAt)o->offAt=deadline;
    }
    if (h.op==WRITE_TIMED) {
        o->restore=0;o->timed=true;o->timedValue=true;o->fromBle=false;
        o->pulseGeneration=o->generation;o->pulseUntil=now+h.value*1000;
    }
    o->origin=3;r->owned[i]=o->generation;r->writeAt[i]=now;
    return true;
}
static bool equal(const char *s,const char *b){return s && !strcmp(s,b);}
// Telegram timed ON uses whole seconds. Parse bounded sums of products
// in milliseconds before converting, without truncating a fractional second.
static int timed_seconds(const char *s) {
    enum { MAX_MS=3600000 };
    if(!s || strlen(s)>96)return 0;
    unsigned total=0;
    bool adjacent=false;
    do {
        unsigned product=1,scale=0;
        for(;;) {
            s+=strspn(s," ");
            if(*s<'0' || *s>'9')return 0;
            unsigned n=0;
            while(*s>='0' && *s<='9'){
                n=n*10+(*s++-'0');
                if(n>MAX_MS)return 0;
            }
            if(n && product>MAX_MS/n)return 0;
            product*=n;
            s+=strspn(s," ");
            unsigned unit=0;
            if(!strncmp(s,"ms",2)){unit=1;s+=2;}
            else if(!strncmp(s,"min",3)){unit=60000;s+=3;}
            else if(!strncmp(s,"hr",2)){unit=MAX_MS;s+=2;}
            else if(*s=='s'){unit=1000;s++;}
            else if(*s=='h'){unit=MAX_MS;s++;}
            if(unit && scale)return 0;
            if(unit)scale=unit;
            s+=strspn(s," ");
            if(*s!='*')break;
            s++;
        }
        if(adjacent && !scale)return 0;
        adjacent=*s && *s!='+';
        if(adjacent && !scale)return 0;
        if(!scale)scale=1000;
        if(product>(MAX_MS-total)/scale)return 0;
        total+=product*scale;
        if(!*s)break;
        if(*s=='+')s++;
    }while(true);
    return total%1000?0:(int)(total/1000);
}

static void update(const cJSON *u,uint64_t now) {
    const cJSON *q=pl_field(u,"callback_query"),*m=pl_field(q?q:u,"message");
    const cJSON *from=pl_field(q?q:m,"from"),*chat=pl_field(m,"chat");
    int64_t user=number(from,"id"),id=number(chat,"id");
    if (!user || id!=user || !equal(pl_string(chat,"type"),"private") ||
        !cJSON_IsFalse(pl_field(from,"is_bot")) || pl_field(m,"forward_origin") ||
        pl_field(m,"sender_chat") || pl_field(m,"via_bot") || (!q && pl_field(m,"edit_date"))) return;
    const char *s=pl_string(m,"text");
    if (!q) {
        int64_t date=number(m,"date");
        if (!date || date+30<pl_core.utcSeconds || date>pl_core.utcSeconds+5)return;
        if (s && !strncmp(s,"/pair ",6) && now<r->expires && !r->candidate && !r->policy.user) {
            if (!strcmp(s+6,r->code)) {r->candidate=user;r->chat=id;explicit_bzero(r->code,sizeof r->code);}
            else if (++r->attempts>=5)end_pair();
            return;
        }
    }
    if (!pl_private(user,id,r->policy.user,r->policy.chat) || now<r->lastMessage+(q?150:400))return;
    r->lastMessage=now;
    Handle h=r->input;r->input.until=0;
    if (q) {
        const char *key=pl_string(q,"data"),*cid=pl_string(q,"id");
        if (!cid || strlen(cid)>=sizeof r->ack)return;
        strcpy(r->ack,cid);
        unsigned j=0;
        while (j<r->nhandles && !equal(key,r->handles[j].key))j++;
        if (j==r->nhandles || !r->messageId || number(m,"message_id")!=r->messageId)return;
        h=r->handles[j];r->nhandles=0;
        if (now>=h.until)return;
        r->edit=true;
        if (h.kind==PICKER) {menu(-1-h.endpoint,"",NULL);return;}
        if (h.kind==NAV || h.kind==RULE_PAGE) {menu(h.endpoint,"Dashboard",NULL);return;}
    } else if (equal(s,"/rules") && r->policy.ruleReads) {menu(ENDPOINTS,"",NULL);return;
    } else if (equal(s,"/menu") || equal(s,"/start") || equal(s,"/status") ||
        equal(s,"/cancel") || equal(s,"/help")) {
        menu(-1,"Control panel",NULL);return;
    } else {
        if (!s || !h.until || !*s)return;
        h.kind=0;
        if(h.op==WRITE_TIMED) {
            int seconds=timed_seconds(s);
            if(!seconds){menu(h.endpoint,"Use whole seconds, e.g. 1min 5s.",NULL);return;}
            h.value=seconds;
        } else {
            if(strlen(s)>4 || strspn(s,"0123456789")!=strlen(s))return;
            h.value=atoi(s);
        }
    }
    int i=h.endpoint;
    if (!pl_fresh(now,h.until,generation_of(i),h.generation)) {menu(i,"Expired",NULL);return;}
    Grant g=r->policy.grants[i];
    if (h.kind==EDIT_VALUE) {
        char prompt[90];snprintf(prompt,sizeof prompt,"Reply with %d to %d%s within 60 seconds.",
            h.op==WRITE_TIMED?1:g.low,h.op==WRITE_TIMED?g.seconds:g.high,h.op==WRITE_TIMED?" seconds (e.g. 1min 5s or 2*10)":"");
        r->input=h;r->input.until=now+60000;menu(i,prompt,NULL);
    } else if (h.kind==CONFIRM) {
        bool ok=execute(h,now);
        if(ok)r->applied++;else r->rejected++;
        r->lastCommand=now;r->lastEndpoint=i;r->lastResult=ok?"Applied":"Rejected";
        menu(i,r->lastResult,NULL);
    }
    else if (pl_remote_allowed(&pl_core,i,g,h.op,h.value,UINT64_MAX))menu(i,"",&h);
    else menu(i,"Rejected",NULL);
}

static bool quiet(void) {
    int a=r->policy.quietFrom,b=r->policy.quietTo,m=pl_core.minute;
    return a<b?(m>=a && m<b):(m>=a || m<b) && a!=b;
}
static void detect(uint64_t now,bool recovered) {
    Policy *p=&r->policy;
    if (!p->alerts || !p->user)return;
    unsigned count=pl_core.historySeq-r->history;
    if (count>PL_HISTORY)count=PL_HISTORY;
    for (int i=0;i<ALERTS;i++) {
        Alert *a=p->events+i;
        if (!a->event || !valid_alert(p,a))continue;
        int value=0,old=r->previous[i];
        bool fire=false,seen=r->has[i];
        switch (a->event) {
            case 18: value=pl_core.clockValid;fire=seen && old && !value;break;
            case 21:
                value=(int)(now/(1000ULL*(a->cooldown<60?60:a->cooldown)));
                fire=seen && value!=old;
                break;
            case 8:case 17:
                fire=pl_core.outputs[a->id].timerEvent==(a->event==8?1:2);
                break;
            case 9: case 10: case 15: case 16: case 19: case 20:
                for (unsigned j=0;j<count;j++) {
                    PlHistory *h=pl_core.history+((pl_core.historySeq-j-1)%PL_HISTORY);
                    if (h->rule!=pl_core.config.rules[a->id].id)continue;
                    fire|=(a->event==19 && h->outcome==DONE) ||
                        (a->event==20 && (h->outcome==CANCELLED || h->outcome==SUPPRESSED)) ||
                        (a->event==9 && h->outcome==FIRED) || (a->event==10 && h->outcome==FAULT) ||
                        (a->event==15 && h->outcome==SUPPRESSED) || (a->event==16 && h->outcome==DONE &&
                         h->value==i && equal(h->reason,"notification"));
                }
                break;
            case 11: if (!r->linked)continue;fire=!seen;break;
            case 12: fire=seen && recovered;break;
            case 13: case 14:
                value=pl_core.clockValid;
                fire=seen && value!=old && (value==(a->event==14));break;
            default: {
                bool ok=reading(a->id,a->prop,&value);
                if (a->event==5)value=!ok;
                else if (!ok) {r->has[i]=false;r->since[i]=0;continue;}
                else if (a->event==3)value=value>a->threshold-(seen && old?a->hysteresis:0);
                else if (a->event==4)value=value<a->threshold+(seen && old?a->hysteresis:0);
                else if (a->event==2 || a->event==7)value=!value;
                if (!value)r->since[i]=0;
                if (seen && !old && value && (!(a->event==6 || a->event==7) ||
                    !a->source || a->source==pl_core.outputs[a->id].origin))r->since[i]=now;
                if (r->since[i] && now-r->since[i]>=1000ULL*a->duration) {fire=true;r->since[i]=0;}
            }
        }
        r->previous[i]=value;r->has[i]=true;
        if (!fire)continue;
        if (r->alert==i) {r->coalesced++;continue;}
        if (!r->linked || quiet() || r->alert>=0 ||
            (r->reported[i] && now-r->reported[i]<a->cooldown*1000u)) {r->drops++;continue;}
        r->alert=i;r->alertUntil=now+30000;r->reported[i]=now;
    }
    r->history=pl_core.historySeq;
}
static char *notification(void) {
    char body[320];
    snprintf(body,sizeof body,"%s - Test notification",pl_device_name);
    if (r->alert<ALERTS) {
        Alert *a=r->policy.events+r->alert;
        if (!valid_alert(&r->policy,a))return NULL;
        bool endpoint=a->event<=8 || a->event==17;
        const char *name=endpoint?label(a->id):a->event==9 || a->event==10 || (a->event>=15 && a->event<=20)?
            pl_core.config.rules[a->id].name:"Device";
        const char *severity[]={"Info","Warning","Urgent"};
        char value[24]="unavailable",utc[18];
        const char *unit="";
        int v;
        snprintf(utc,sizeof utc,"%lu",(unsigned long)pl_core.utcSeconds);
        if (endpoint && reading(a->id,a->prop,&v)) {
            if(a->id>=PL_PINS) {
                const char *units[]={"C","%","hPa","cm","lx"};
                unit=units[a->prop];
                snprintf(value,sizeof value,"%.1f",v/(a->prop==LUX?1.:10.));
            } else snprintf(value,sizeof value,"%d",v);
        }
        snprintf(body,sizeof body,"%s - %s\n%s %s %s\n",pl_device_name,name,severity[a->severity],events[a->event],a->title);
        const char *keys[]={"{value}","{unit}","{utc}","{name}","{drops}"};
        char drops[16];snprintf(drops,sizeof drops,"%lu",(unsigned long)r->drops);
        const char *values[]={value,unit,utc,name,drops};
        size_t n=strlen(body);
        for(const char *s=a->message;*s;) {
            unsigned k=0;
            while(k<5 && strncmp(s,keys[k],strlen(keys[k])))k++;
            size_t len=k==5?1:strlen(values[k]);
            if (n+len>=sizeof body)return NULL;
            memcpy(body+n,k==5?s:values[k],len);
            n+=len;s+=k==5?1:strlen(keys[k]);
        }
        body[n]=0;
    }
    cJSON *o=cJSON_CreateObject();
    cJSON_AddNumberToObject(o,"chat_id",r->policy.chat);
    cJSON_AddStringToObject(o,"text",body);
    char *s=cJSON_PrintUnformatted(o);cJSON_Delete(o);return s;
}
static void received(TgJob *j,uint64_t now) {
    const cJSON *result=pl_field(j->reply,"result");
    if (j->status!=200 || !cJSON_IsTrue(pl_field(j->reply,"ok")) || !result ||
        (j->method==TG_POLL && (!cJSON_IsArray(result) || cJSON_GetArraySize(result)>1))) {
        bool testing=r->checking!=0;
        int retry=0;
        pl_int(pl_field(j->reply,"parameters"),"retry_after",1,86400,1,&retry);
        r->failures++;
        if (j->method==TG_ACK || j->method==TG_SEND || j->method==TG_EDIT)r->drops++;
        if (j->method==TG_EDIT) {r->messageId=0;r->nhandles=0;r->input.until=0;}
        if (j->status==401 || j->status==403 || j->status==409) {
            close_session();end_pair();r->after=UINT64_MAX;
            r->status=j->status==409?"Polling conflict":"Bot access rejected";return;
        }
        if (testing || j->method==TG_POLL || j->status==429)close_session();
        if (r->tries<6)r->tries++;
        r->after=now+1000ULL*(retry>(1<<r->tries)?retry:1<<r->tries)+esp_random()%1000;
        r->status=j->status==-2?"Low memory":j->status==-3?"Oversize response":
            j->status==429?"Rate limited":"Request failed";
        return;
    }
    r->tries=0;r->after=now;
    if (j->method==TG_ID) {
        const char *name=pl_string(result,"username");
        if (!name || !*name || strlen(name)>=sizeof r->username || !cJSON_IsTrue(pl_field(result,"is_bot"))) {
            close_session();r->status="Invalid bot";r->after=UINT64_MAX;return;
        }
        strcpy(r->username,name);r->step=1;
    } else if (j->method==TG_WEBHOOK) {
        if (!equal(pl_string(result,"url"),"")) {close_session();r->status="Webhook conflict";r->after=UINT64_MAX;return;}
        r->step=2;
    } else if (j->method==TG_POLL && cJSON_IsArray(result)) {
        if (r->checking) {
            close_session();r->status="Bot verified · polling disabled";return;
        }
        const cJSON *u=cJSON_GetArrayItem(result,0);
        r->lastUpdate=now;
        if (!u) {r->drain=false;r->step=3;r->status="Polling";return;}
        int64_t id=number(u,"update_id");
        if (!id || id<r->offset) {close_session();r->after=now+3000;return;}
        r->lastIncoming=now;r->offset=id+1;
        if (!r->drain && r->step==3) update(u,now);
    } else if (j->method==TG_SEND || j->method==TG_EDIT) {
        if (j->notification) {r->lastSent=now;r->sent++;}
        else r->messageId=number(result,"message_id");
    }
}

void remote_tick(uint64_t now,bool authenticated,uint32_t session) {
    if (!r)return;
    if (r->expires && (!authenticated || session!=r->pairingSession || now>=r->expires))end_pair();
    if (r->checking && (!authenticated || session!=r->checkSession || now>=r->checking ||
        !pl_network_online() || !pl_core.clockValid || r->net!=pl_network_generation())) {
        close_session();r->status="Test interrupted";
    }
    bool active=(r->checking || r->policy.enabled) && r->token[0] && bound();
    bool linked=active && pl_network_online() && pl_core.clockValid;
    bool changed=linked!=r->linked || r->net!=pl_network_generation();
    if (changed) {
        close_session();end_pair();r->linked=linked;r->net=pl_network_generation();
        r->after=0;
    }
    TgJob *j=tg_result();
    if (j) {
        r->busy=false;
        if (linked && j->generation==tg_generation() && j->network==r->net && now<j->deadline)received(j,now);
        else if (linked && j->generation==tg_generation()) {close_session();r->after=now+5000;}
        cJSON_Delete(j->reply);free(j);
    }
    if (!active || (!r->checking && !r->policy.enabled))return;
    if (!r->checking)detect(now,changed && linked);
    if (!linked) {r->status=pl_network_online()?"Waiting for clock":"Waiting for Wi-Fi";return;}
    if (r->busy || now<r->after)return;
    if (r->lastIncoming && now-r->lastIncoming>6ULL*86400000) {
        r->lastIncoming=0;close_session();
    }
    if (r->lastUpdate && now-r->lastUpdate>60000)close_session();
    j=calloc(1,sizeof *j);
    if (!j) {r->after=now+5000;return;}
    j->generation=tg_generation();j->network=r->net;j->deadline=now+14000;
    if (r->step<2) {
        j->method=r->step?TG_WEBHOOK:TG_ID;j->body=strdup("{}");
    } else if (r->checking) {
        // A diagnostic poll never acknowledges or routes a pending update.
        j->method=TG_POLL;j->body=strdup("{\"limit\":1,\"timeout\":2}");
    } else if (*r->ack) {
        cJSON *o=cJSON_CreateObject();
        cJSON_AddStringToObject(o,"callback_query_id",r->ack);
        j->method=TG_ACK;j->body=cJSON_PrintUnformatted(o);cJSON_Delete(o);*r->ack=0;
    } else if (r->pending) {
        j->method=r->method;j->body=r->pending;r->pending=NULL;
    } else if (r->alert>=0 && r->step==3 && (!r->lastSent || now>=r->lastSent+r->policy.minimum*1000u)) {
        if (now<r->alertUntil && !quiet() && r->policy.alerts && r->policy.user)j->body=notification();
        j->method=TG_SEND;j->notification=true;r->alert=-1;
        if (!j->body){r->drops++;free(j);return;}
    } else {
        char body[160];
        snprintf(body,sizeof body,"{\"offset\":%" PRId64 ",\"limit\":1,\"timeout\":%d,\"allowed_updates\":[\"message\",\"callback_query\"]}",r->offset,r->drain?0:2);
        j->method=TG_POLL;j->body=strdup(body);
    }
    strcpy(j->token,r->token);
    if (j->body && tg_submit(j))r->busy=true;
    else {
        free(j->body);explicit_bzero(j,sizeof *j);free(j);
        r->status="Worker unavailable";r->after=now+5000;
    }
}
