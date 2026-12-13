#ifndef PINLINK_DEVICE_H
#define PINLINK_DEVICE_H
#include "config.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"

typedef enum { BOOT, IDLE, PAIRING_ADVERTISING, CONNECTING, AUTHENTICATING, READY,
               DISCONNECTED, ERROR } PlLifecycle;
typedef struct {
    uint32_t generation;
    uint16_t id;
    char *json;
} PlMessage;

extern QueueHandle_t pl_requests;
extern char pl_device_id[33], pl_device_name[13], pl_boot_id[17];
extern uint8_t pl_radio_address[6];
extern uint64_t pl_now(void);
bool pl_ble_init(void);
void pl_ble_window(bool enrollment);
void pl_ble_rule_action(uint8_t action);
void pl_ble_policy(bool automatic);
void pl_ble_owner(const uint8_t identity[7]);
void pl_ble_ready(uint32_t generation);
void pl_ble_disconnect(uint32_t generation);
bool pl_ble_clear_bonds(void);
uint32_t pl_ble_session(void);
bool pl_ble_peer(uint32_t generation, uint8_t out[7], bool *enrollment);
bool pl_ble_send(PlMessage message);
const char *pl_ble_state(void);
#endif
