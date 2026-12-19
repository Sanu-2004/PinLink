#ifndef PINLINK_CORE_H
#define PINLINK_CORE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define PL_PINS 40
#define PL_RULES 32
#define PL_NODES 31
#define PL_ACTIONS 8
#define PL_GROUP 9
#define PL_TIMERS 32
#define PL_HISTORY 32
#define PL_CONFIG_BYTES 14000
#define PL_PULSE_MAX 60000
#define PL_WAIT_MAX 3600000
#ifndef PL_TOUCH_GPIO
#define PL_TOUCH_GPIO 27
#endif
#ifndef PL_STATUS_GPIO
#define PL_STATUS_GPIO -1
#endif
#ifndef PL_ENABLE_WROOM_GPIO16_17
#define PL_ENABLE_WROOM_GPIO16_17 0
#endif

typedef enum { PL_OK, PL_INVALID_PIN, PL_INVALID_MODE, PL_INVALID_PAYLOAD, PL_RESOURCE_EXHAUSTED,
               PL_BUSY, PL_STORAGE_ERROR, PL_REVISION_CONFLICT, PL_HARDWARE_ERROR } PlError;
typedef enum { UNUSED, INPUT, OUTPUT, ADC, PWM } PlMode;
typedef enum { FLOATING, PULL_UP, PULL_DOWN } PlPull;
typedef enum { SAFE, HOLD, AUTONOMOUS } PlDisconnect;
typedef enum { AND, OR, LOW, HIGH, RISING, FALLING, ABOVE, BELOW, CROSS_ABOVE, CROSS_BELOW,
               INSIDE, OUTSIDE, PHONE_CONNECTED, PHONE_DISCONNECTED } PlTest;
typedef enum { SET, TOGGLE, PULSE, DUTY, GROUP, CANCEL, BLE_RECONNECT, BLE_DISCONNECT } PlActionType;
static inline bool pl_ble_action(unsigned type) {
    return type == BLE_RECONNECT || type == BLE_DISCONNECT;
}
typedef enum { FIRED, DONE, SUPPRESSED, CANCELLED, FAULT, OVERFLOW, RESTORED } PlOutcome;

typedef struct {
    bool input, output, pull, adc, mv;
    const char *reason;
} PlCapability;
typedef struct {
    char label[33];
    uint8_t mode, pull, disconnect, resolution, filter;
    bool invert, startup;
    int16_t safe;
    uint16_t debounce, sample, maxOnSeconds;
    uint32_t frequency;
} PlPin;
typedef struct {
    uint8_t test, pin, count, end;
    uint16_t low, high, hysteresis;
    bool mv;
} PlNode;
typedef struct {
    uint8_t type, count;
    uint8_t pins[PL_GROUP];
    uint16_t values[PL_GROUP], name;
    uint32_t delay, width;
} PlAction;
typedef struct {
    uint16_t id;
    char name[33];
    bool enabled, startup, offline;
    uint8_t nodes, guard, thenCount, elseCount;
    int16_t priority;
    uint32_t duration, delay, cooldown;
    PlNode tree[PL_NODES];
    PlAction actions[PL_ACTIONS];
} PlRule;
typedef struct {
    PlPin pins[PL_PINS];
    PlRule rules[PL_RULES];
    uint8_t count;
    bool reconnect;
} PlConfig;
typedef struct {
    bool valid, candidateValid;
    int value, raw, mv, candidate;
    uint64_t sampled, candidateSince, readAfter;
} PlSample;
typedef struct {
    bool initialized, level, matured, timing, healthy;
    uint32_t leaves, edgeLatch;
    uint64_t since, coolUntil, last;
} PlRuleState;
typedef struct {
    uint32_t sequence;
    uint64_t time;
    uint16_t rule;
    int16_t pin, value;
    uint8_t outcome;
    const char *reason;
    uint64_t sampledPins;
    int16_t input[PL_PINS];
} PlHistory;
typedef struct {
    uint64_t due;
    uint64_t excluded;
    uint8_t rule, index;
    bool used, otherwise, latched;
} PlTimer;
typedef struct {
    uint32_t generation, pulseGeneration;
    uint64_t pulseUntil, overrideUntil, offAt;
    int16_t value, restore; // -1 (floating) through 1000 (full duty)
    bool fromBle, fault;
} PlOutput;
typedef struct {
    bool (*configure)(void *, int, const PlPin *);
    bool (*write)(void *, int, const PlPin *, int);
    bool (*read)(void *, int, const PlPin *, int *, int *);
    void *ctx;
} PlIo;
typedef struct {
    PlConfig config;
    PlIo io;
    PlCapability caps[PL_PINS];
    PlSample samples[PL_PINS];
    PlOutput outputs[PL_PINS];
    PlRuleState rules[PL_RULES];
    PlTimer timers[PL_TIMERS];
    PlHistory history[PL_HISTORY];
    uint32_t historySeq;
    uint64_t owned, inhibited;
    bool connected, critical;
    uint8_t linkEvent, linkAction;
} PlCore;

PlCapability pl_capability(int pin, bool calibrated);
PlError pl_validate(const PlConfig *config, const PlCapability *caps);
const char *pl_error(PlError error);
bool pl_install(PlCore *core, const PlConfig *config, bool boot);
void pl_tick(PlCore *core, uint64_t now);
void pl_connect(PlCore *core, bool connected, uint64_t now);
PlError pl_manual(PlCore *core, const PlAction *action, uint64_t now);
PlError pl_override(PlCore *core, int pin, uint32_t ms, uint64_t now);
bool pl_action_targets(const PlAction *action, int pin);
bool pl_simulate(const PlRule *rule, const PlSample *previous,
                 const PlSample samples[PL_PINS], bool *valid, bool *edge);
void pl_automation_tick(PlCore *core, uint64_t now);
void pl_automation_reset(PlCore *core);
uint64_t pl_targets(const PlRule *rule);
PlError pl_validate_rules(const PlConfig *config, const PlCapability *caps);
PlError pl_validate_rule(const PlConfig *config, const PlCapability *caps, const PlRule *rule);
PlError pl_validate_action(const PlConfig *config, const PlAction *action);
PlError pl_execute(PlCore *core, const PlAction *action, uint64_t now, bool fromBle);
void pl_safe(PlCore *core, int pin);
void pl_critical(PlCore *core);
#endif
