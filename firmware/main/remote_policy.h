#pragma once
#include "core.h"
#include <string.h>

enum { READ_STATE=1, WRITE_STATE=2, WRITE_TIMED=4, CANCEL_TIMED=8, WRITE_TRIGGER=16 };
typedef struct {
    uint8_t mask;
    uint16_t low,high,seconds,interval,maxOn;
} Grant;
static inline bool pl_watch_output(const PlConfig *cfg,int pin) {
    for (unsigned i=0;i<cfg->count;i++) {
        const PlRule *r=cfg->rules+i;
        for (unsigned j=0;r->enabled && j<r->nodes;j++)
            if (r->tree[j].count==255 && r->tree[j].pin==pin) return true;
    }
    return false;
}
// A trigger grant delegates the configured one-hop actions only, never raw
// downstream writes, radio control or another trigger cascade.
static inline bool pl_trigger_eligible(const PlConfig *cfg,unsigned pin) {
    if(pin>=PL_PINS || cfg->pins[pin].mode!=OUTPUT)return false;
    bool found=false;
    for(unsigned i=0;i<cfg->count;i++){
        const PlRule *rule=cfg->rules+i;
        if(!rule->enabled)continue;
        bool uses=false;
        for(unsigned j=0;j<rule->nodes;j++)
            uses|=rule->tree[j].count==255 && rule->tree[j].pin==pin;
        if(!uses)continue;
        found=true;
        if(rule->tree[0].test>=INTERVAL)return false;
        for(unsigned k=0;k<rule->thenCount+rule->elseCount;k++){
            const PlAction *a=rule->actions+k;
            if(pl_ble_action(a->type))return false;
            for(unsigned n=0;n<a->count;n++)
                if(pl_watch_output(cfg,a->pins[n]))return false;
        }
    }
    return found;
}
static inline bool pl_grant_valid(const PlCore *core,unsigned id,Grant g) {
    if (id>=PL_PINS+PL_SENSORS || g.interval>3600 || g.low>g.high) return false;
    if (id>=PL_PINS) {
        unsigned type=core->config.sensors[id-PL_PINS].type;
        if (!type || g.mask>>PROPERTIES) return false;
        for (int i=0;i<PROPERTIES;i++)
            if ((g.mask&(1u<<i)) && !pl_property(type,i)) return false;
        return true;
    }
    const PlPin *p=core->config.pins+id;
    if (!p->mode || g.mask & ~(READ_STATE|WRITE_STATE|WRITE_TIMED|CANCEL_TIMED|WRITE_TRIGGER)) return false;
    if (g.mask&WRITE_TRIGGER) {
        if (!(g.mask&WRITE_STATE) || (g.mask&(WRITE_TIMED|CANCEL_TIMED)) ||
            !pl_trigger_eligible(&core->config,id))return false;
    } else if ((g.mask&(WRITE_STATE|WRITE_TIMED|CANCEL_TIMED)) && pl_watch_output(&core->config,id))return false;
    if (!(g.mask&(WRITE_STATE|WRITE_TIMED|CANCEL_TIMED))) return true;
    if (core->owned&(UINT64_C(1)<<id) || !g.interval) return false;
    if (g.maxOn && (g.maxOn>3600 || (p->maxOnSeconds && g.maxOn>p->maxOnSeconds) ||
        ((g.mask&WRITE_TIMED) && g.seconds>g.maxOn)))return false;
    if(p->driver==BUZZER_MODULE && (g.mask&WRITE_STATE) && !g.maxOn && !p->maxOnSeconds)return false;
    if (p->mode==PWM) return !(g.mask&(WRITE_TIMED|CANCEL_TIMED)) &&
        g.high<=(p->driver==SERVO_MODULE?p->travel:1000);
    if (p->mode!=OUTPUT || p->safe!=0 || g.high>1) return false;
    return !(g.mask&WRITE_TIMED) || (g.seconds && g.seconds<=3600 &&
        (!p->maxOnSeconds || g.seconds<=p->maxOnSeconds));
}
static inline bool pl_remote_allowed(const PlCore *core,unsigned pin,Grant g,
        unsigned operation,unsigned value,uint64_t elapsed) {
    if (pin>=PL_PINS || core->critical || !pl_grant_valid(core,pin,g) ||
        !(g.mask&operation) || core->outputs[pin].fault ||
        core->outputs[pin].overrideUntil || elapsed<g.interval*1000u) return false;
    if (operation==WRITE_STATE) return value>=g.low && value<=g.high;
    if (operation==WRITE_TIMED) return value && value<=g.seconds;
    return operation==CANCEL_TIMED;
}
static inline bool pl_private(int64_t user,int64_t chat,int64_t expectedUser,int64_t expectedChat) {
    return user>0 && chat>0 && user==expectedUser && chat==expectedChat;
}
static inline bool pl_fresh(uint64_t now,uint64_t expires,unsigned current,unsigned issued) {
    return expires && now<expires && current==issued;
}
static inline bool pl_token_format(const char *token) {
    if (!token || strlen(token)>=100) return false;
    unsigned i=0;
    while (token[i]>='0' && token[i]<='9') i++;
    if (i<4 || i>19 || token[i++]!=':' || strlen(token+i)<20) return false;
    for (;token[i];i++) {
        char c=token[i];
        if (!(c=='_' || c=='-' || (c>='0'&&c<='9') || (c>='A'&&c<='Z') || (c>='a'&&c<='z'))) return false;
    }
    return true;
}
