#pragma once
#include "config.h"
void pl_network_start(void);
bool pl_network_clear(void);
bool pl_network_online(void);
uint32_t pl_network_generation(void);
uint64_t pl_network_sample(void);
const char *pl_network_command(const cJSON *request, cJSON **out);
