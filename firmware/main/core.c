#include "core.h"
#include <limits.h>
#include <string.h>

PlCapability pl_capability(int pin, bool calibrated) {
    if (pin == PL_TOUCH_GPIO) return (PlCapability){.reason = "Touch electrode"};
    if (pin == PL_STATUS_GPIO) return (PlCapability){.reason = "Configured status LED"};
    switch (pin) {
    case 4: case 13: case 14: case 18: case 19: case 21: case 22: case 23: case 25: case 26:
#if PL_ENABLE_WROOM_GPIO16_17
    case 16: case 17:
#endif
        return (PlCapability){true, true, true, false, false, NULL};
    case 32: case 33:
        return (PlCapability){true, true, true, true, calibrated, NULL};
    case 34: case 35: case 36: case 39:
        return (PlCapability){true, false, false, true, calibrated, NULL};
    case 6: case 7: case 8: case 9: case 10: case 11:
        return (PlCapability){.reason = "SPI flash"};
    case 0: case 2: case 5: case 12: case 15:
        return (PlCapability){.reason = "Boot strapping"};
    case 1: case 3: return (PlCapability){.reason = "USB serial"};
#if !PL_ENABLE_WROOM_GPIO16_17
    case 16: case 17: return (PlCapability){.reason = "Board variant dependent"};
#endif
    default: return (PlCapability){.reason = "Outside supported board manifest"};
    }
}

const char *pl_error(PlError error) {
    static const char *names[] = {"OK", "INVALID_PIN", "INVALID_MODE", "INVALID_PAYLOAD",
        "RESOURCE_EXHAUSTED", "BUSY", "STORAGE_ERROR", "REVISION_CONFLICT", "HARDWARE_ERROR"};
    return names[error];
}

PlError pl_validate(const PlConfig *config, const PlCapability *caps) {
    unsigned pwm = 0;
    for (int i = 0; i < PL_PINS; ++i) {
        const PlPin *p = &config->pins[i];
        if (!p->mode) continue;
        const PlCapability *cap = &caps[i];
        if (cap->reason || (!cap->input && !cap->output && !cap->adc)) return PL_INVALID_PIN;
        if (p->mode > PWM || (p->mode == ADC && !cap->adc) ||
            (p->mode == INPUT && (!cap->input || (p->pull && !cap->pull))) ||
            ((p->mode == OUTPUT || p->mode == PWM) && !cap->output)) return PL_INVALID_MODE;
        if (p->pull > PULL_DOWN || p->disconnect > AUTONOMOUS || p->debounce > 5000 ||
            p->sample < 10 || p->sample > 5000 || p->filter < 1 || p->filter > 16 ||
            (p->mode != INPUT && p->pull)) return PL_INVALID_PAYLOAD;
        if (p->maxOnSeconds && (p->maxOnSeconds > 3600 || p->safe != 0 ||
            (p->mode != OUTPUT && p->mode != PWM))) return PL_INVALID_PAYLOAD;
        if (p->safe < -1 || (p->mode == OUTPUT && p->safe > 1) ||
            (p->mode == PWM && p->safe > 1000) ||
            ((p->mode == INPUT || p->mode == ADC) && (p->startup || p->disconnect))) return PL_INVALID_PAYLOAD;
        if (p->mode == PWM) {
            if (++pwm > 4) return PL_RESOURCE_EXHAUSTED;
            if (p->frequency < 5 || p->frequency > 40000 || p->resolution < 1 ||
                p->resolution > 14)
                return PL_INVALID_PAYLOAD;
            const uint32_t timerRate = p->frequency << p->resolution;
            const uint64_t divider = (UINT64_C(80000000) * 256 + timerRate / 2) / timerRate;
            if (timerRate > 40000000u || divider > 0x3ffffu) return PL_INVALID_PAYLOAD;
        }
    }
    return pl_validate_rules(config, caps);
}

static bool output_mode(uint8_t mode) { return mode == OUTPUT || mode == PWM; }

static bool drive(PlCore *core, int pin, int value, uint64_t now) {
    PlOutput *out = &core->outputs[pin];
    if (!core->io.write(core->io.ctx, pin, &core->config.pins[pin], value)) {
        out->fault = true;
        return false;
    }
    const unsigned limit = core->config.pins[pin].maxOnSeconds;
    if (value <= 0) out->offAt = 0;
    else if (limit && !out->offAt) out->offAt = now + limit * 1000u;
    out->value = value;
    return true;
}

void pl_safe(PlCore *core, int pin) {
    PlOutput *out = &core->outputs[pin];
    out->generation++;
    out->pulseUntil = 0;
    if (output_mode(core->config.pins[pin].mode))
        (void)drive(core, pin, core->config.pins[pin].safe, 0);
}

void pl_critical(PlCore *core) {
    core->critical = true;
    memset(core->timers, 0, sizeof core->timers);
    for (int pin = 0; pin < PL_PINS; ++pin) pl_safe(core, pin);
}

bool pl_install(PlCore *core, const PlConfig *next, bool boot) {
    for (int pin = 0; pin < PL_PINS; ++pin) {
        if (core->config.pins[pin].mode && !core->io.configure(core->io.ctx, pin, &(PlPin){0}))
            goto rollback;
    }
    for (int pin = 0; pin < PL_PINS; ++pin) {
        const PlPin *p = &next->pins[pin];
        if (!p->mode) continue;
        if (!core->io.configure(core->io.ctx, pin, p)) goto rollback;
        if (output_mode(p->mode) &&
            !core->io.write(core->io.ctx, pin, p, boot && !p->startup && p->safe > 0 ? -1 : p->safe))
            goto rollback;
    }
    core->config = *next;
    core->critical = false;
    memset(core->samples, 0, sizeof core->samples);
    memset(core->outputs, 0, sizeof core->outputs);
    for (int pin = 0; pin < PL_PINS; ++pin) {
        const PlPin *p = &next->pins[pin];
        core->outputs[pin].value = boot && !p->startup && p->safe > 0 ? -1 : p->safe;
    }
    pl_automation_reset(core);
    return true;

rollback:
    for (int pin = 0; pin < PL_PINS; ++pin) {
        if (core->config.pins[pin].mode || next->pins[pin].mode)
            (void)core->io.configure(core->io.ctx, pin, &(PlPin){0});
    }
    for (int pin = 0; pin < PL_PINS; ++pin) {
        if (core->config.pins[pin].mode &&
            !core->io.configure(core->io.ctx, pin, &core->config.pins[pin]))
            core->outputs[pin].fault = true;
    }
    pl_critical(core);
    return false;
}

PlError pl_validate_action(const PlConfig *config, const PlAction *a) {
    if (a->type > BLE_DISCONNECT || a->delay > PL_WAIT_MAX) return PL_INVALID_PAYLOAD;
    if (a->type == CANCEL) return a->name ? PL_OK : PL_INVALID_PAYLOAD;
    if (pl_ble_action(a->type)) return a->count || a->width ? PL_INVALID_PAYLOAD : PL_OK;
    if (!a->count || a->count > PL_GROUP || (a->type != GROUP && a->count != 1) ||
        (a->type == PULSE && (!a->width || a->width > PL_PULSE_MAX))) return PL_INVALID_PAYLOAD;
    uint64_t seen = 0;
    bool modesValid = true;
    for (unsigned i = 0; i < a->count; ++i) {
        const unsigned pin = a->pins[i];
        if (pin >= PL_PINS || (seen & (UINT64_C(1) << pin))) return PL_INVALID_PIN;
        seen |= UINT64_C(1) << pin;
        const PlPin *p = &config->pins[pin];
        if (a->values[i] > (a->type == DUTY ? 1000 : 1)) return PL_INVALID_PAYLOAD;
        if (p->mode != (a->type == DUTY ? PWM : OUTPUT)) modesValid = false;
    }
    return modesValid ? PL_OK : PL_INVALID_MODE;
}

PlError pl_execute(PlCore *core, const PlAction *a, uint64_t now, bool fromBle) {
    for (unsigned i = 0; i < a->count; ++i)
    {
        const int pin = a->pins[i];
        const uint64_t deadline = core->outputs[pin].offAt;
        if (deadline && now >= deadline) {
            pl_safe(core, pin);
            return PL_BUSY;
        }
        if (core->inhibited & (UINT64_C(1) << pin)) return PL_BUSY;
    }
    for (unsigned i = 0; i < a->count; ++i) {
        int pin = a->pins[i];
        PlOutput *out = &core->outputs[pin];
        const int value = a->type == TOGGLE ? out->value != 1 : a->values[i];
        const int restore = out->pulseUntil ? out->restore : out->value;
        out->generation++;
        out->pulseUntil = 0;
        if (!drive(core, pin, value, now)) {
            pl_critical(core);
            return PL_HARDWARE_ERROR;
        }
        if (a->type == PULSE) {
            out->restore = restore;
            out->pulseUntil = now + a->width;
            out->pulseGeneration = out->generation;
            out->fromBle = fromBle;
        }
    }
    return PL_OK;
}

bool pl_action_targets(const PlAction *action, int pin) {
    for (unsigned i = 0; i < action->count; ++i)
        if (action->pins[i] == pin) return true;
    return false;
}

PlError pl_manual(PlCore *core, const PlAction *a, uint64_t now) {
    if (core->critical) return PL_HARDWARE_ERROR;
    if (!core->connected) return PL_BUSY;
    if (a->type == CANCEL || a->type == TOGGLE || pl_ble_action(a->type))
        return PL_INVALID_PAYLOAD;
    PlError error = pl_validate_action(&core->config, a);
    if (error != PL_OK) return error;
    for (unsigned i = 0; i < a->count; ++i) {
        int pin = a->pins[i];
        if ((core->owned & (UINT64_C(1) << pin)) && core->outputs[pin].overrideUntil <= now)
            return PL_BUSY;
    }
    return pl_execute(core, a, now, true);
}

PlError pl_override(PlCore *core, int pin, uint32_t ms, uint64_t now) {
    if (!core->connected || core->critical) return PL_BUSY;
    if (pin < 0 || pin >= PL_PINS || !(core->owned & (UINT64_C(1) << pin))) return PL_INVALID_PIN;
    if (ms && (core->inhibited & (UINT64_C(1) << pin))) return PL_BUSY;
    if (ms > PL_WAIT_MAX) return PL_INVALID_PAYLOAD;
    pl_safe(core, pin);
    if (core->outputs[pin].fault) {
        pl_critical(core);
        return PL_HARDWARE_ERROR;
    }
    core->outputs[pin].overrideUntil = ms ? now + ms : 0;
    for (unsigned i = 0; i < PL_TIMERS; ++i) {
        if (core->timers[i].used) core->timers[i].excluded |= UINT64_C(1) << pin;
    }
    return PL_OK;
}

void pl_connect(PlCore *core, bool connected, uint64_t now) {
    (void)now;
    if (core->connected == connected) return;
    core->linkEvent = connected ? PHONE_CONNECTED : PHONE_DISCONNECTED;
    core->connected = connected;
    if (connected) return;
    memset(core->timers, 0, sizeof core->timers);
    for (int pin = 0; pin < PL_PINS; ++pin) {
        PlOutput *out = &core->outputs[pin];
        const bool wasOverridden = out->overrideUntil != 0;
        out->overrideUntil = 0;
        if (core->config.pins[pin].disconnect != HOLD || wasOverridden ||
            (out->pulseUntil && out->fromBle)) pl_safe(core, pin);
    }
}

static void sample_pin(PlCore *core, int pin, uint64_t now) {
    const PlPin *p = &core->config.pins[pin];
    PlSample *s = &core->samples[pin];
    if ((p->mode != INPUT && p->mode != ADC) || now < s->readAfter) return;
    s->readAfter = now + (p->mode == INPUT ? 10 : p->sample);
    int raw = 0, mv = -1;
    if (!core->io.read(core->io.ctx, pin, p, &raw, &mv)) {
        s->valid = s->candidateValid = false;
        return;
    }
    if (p->mode == INPUT) {
        raw = (raw != 0) != p->invert;
        if (!s->candidateValid || raw != s->candidate) {
            s->candidateValid = true;
            s->candidate = raw;
            s->candidateSince = now;
        }
        if (now - s->candidateSince >= p->debounce) {
            s->value = raw;
            s->valid = true;
        }
    } else {
        s->raw = s->valid ? (s->raw * (p->filter - 1) + raw + p->filter / 2) / p->filter : raw;
        s->mv = mv < 0 ? -1 : s->valid && s->mv >= 0
            ? (s->mv * (p->filter - 1) + mv + p->filter / 2) / p->filter : mv;
        s->value = s->raw;
        s->valid = true;
    }
    s->sampled = now;
}

void pl_tick(PlCore *core, uint64_t now) {
    for (int pin = 0; pin < PL_PINS; ++pin) {
        PlOutput *out = &core->outputs[pin];
        if (out->offAt && now >= out->offAt) pl_safe(core, pin);
        if (out->overrideUntil && now >= out->overrideUntil) {
            out->overrideUntil = 0;
            pl_safe(core, pin);
        }
        if (out->pulseUntil && now >= out->pulseUntil) {
            out->pulseUntil = 0;
            if (out->pulseGeneration == out->generation) (void)drive(core, pin, out->restore, now);
        }
        sample_pin(core, pin, now);
        if (out->fault && !core->critical) pl_critical(core);
    }
    if (!core->critical) pl_automation_tick(core, now);
    core->linkEvent = 0;
}
