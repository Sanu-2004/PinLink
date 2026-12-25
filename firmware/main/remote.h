#pragma once
#include "config.h"
unsigned remote_mask(unsigned id);
void remote_start(void);
void remote_tick(uint64_t now,bool authenticated,uint32_t session);
void remote_changed(void);
void remote_reconnect_changed(uint64_t previousRevision);
bool remote_reset(void);
const char *remote_command(const cJSON *p,cJSON **out,uint64_t now,uint32_t session);
