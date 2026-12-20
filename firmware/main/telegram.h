#pragma once
#include "config.h"
typedef enum {TG_ID,TG_WEBHOOK,TG_POLL,TG_SEND,TG_EDIT,TG_ACK,TG_COMMANDS} TgMethod;
typedef struct {
    TgMethod method;
    unsigned generation,network;
    char token[100];
    char *body;
    cJSON *reply;
    bool notification;
    int status;
    uint64_t deadline;
} TgJob;
bool tg_submit(TgJob *job);
TgJob *tg_result(void);
void tg_invalidate(void);
unsigned tg_generation(void);
unsigned tg_stack(void);
unsigned tg_heap(void);
