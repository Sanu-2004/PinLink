#include "core.h"
#include <string.h>

#define BIT(pin) (UINT64_C(1) << (pin))
#define LEAF(index) (UINT32_C(1) << (index))

static bool event_test(unsigned test) {
    return test == RISING || test == FALLING || test == CROSS_ABOVE || test == CROSS_BELOW ||
           test == PHONE_CONNECTED || test == PHONE_DISCONNECTED;
}

static bool validate_node(const PlConfig *cfg, const PlCapability *caps, const PlRule *r,
                          unsigned *index, unsigned depth, unsigned *leaves,
                          bool guard, bool dependencies) {
    if (*index >= r->nodes || depth > 4) return false;
    unsigned start = (*index)++;
    const PlNode *n = &r->tree[start];
    if (n->test <= OR) {
        if (n->count < 2 || n->count > 16) return false;
        for (unsigned i = 0; i < n->count; ++i)
            if (!validate_node(cfg, caps, r, index, depth + 1, leaves, guard, dependencies))
                return false;
        return n->end == *index;
    }
    if (++*leaves > 16 || n->end != *index || n->test > PHONE_DISCONNECTED ||
        (guard && event_test(n->test))) return false;
    if (n->test >= PHONE_CONNECTED)
        return !n->pin && !n->mv && !n->low && !n->high && !n->hysteresis &&
               (!dependencies || n->test != PHONE_DISCONNECTED || r->offline);
    if (n->pin >= PL_PINS) return false;
    if (dependencies && cfg->pins[n->pin].mode != (n->test <= FALLING ? INPUT : ADC)) return false;
    if (n->test <= FALLING) return !n->mv && !n->low && !n->high && !n->hysteresis;
    if (n->mv && dependencies && !caps[n->pin].mv) return false;
    const unsigned max = n->mv ? 3300 : 4095;
    if (n->low > max || n->high > max || n->hysteresis > max) return false;
    return n->test < INSIDE || (n->high > n->low && n->hysteresis * 2u < (unsigned)(n->high - n->low));
}

static uint64_t action_targets(const PlAction *action) {
    uint64_t pins = 0;
    for (unsigned i = 0; i < action->count; ++i) pins |= BIT(action->pins[i]);
    return pins;
}

uint64_t pl_targets(const PlRule *r) {
    uint64_t pins = 0;
    for (unsigned i = 0; i < r->thenCount + r->elseCount; ++i)
        pins |= action_targets(&r->actions[i]);
    return pins;
}

PlError pl_validate_rule(const PlConfig *cfg, const PlCapability *caps, const PlRule *r) {
    if (!r->id || !r->name[0] ||
        !r->nodes || r->nodes > PL_NODES || !r->thenCount ||
        r->thenCount + r->elseCount > PL_ACTIONS ||
        r->duration > PL_WAIT_MAX || r->delay > PL_WAIT_MAX || r->cooldown > PL_WAIT_MAX)
        return PL_INVALID_PAYLOAD;
    unsigned node = 0, leaves = 0;
    if (!validate_node(cfg, caps, r, &node, 1, &leaves, false, r->enabled))
        return PL_INVALID_PAYLOAD;
    if (r->guard) {
        leaves = 0;
        if (r->guard != node || !validate_node(cfg, caps, r, &node, 1, &leaves, true, r->enabled))
            return PL_INVALID_PAYLOAD;
    }
    if (node != r->nodes) return PL_INVALID_PAYLOAD;
    for (unsigned j = 0; j < r->thenCount + r->elseCount; ++j) {
        const PlAction *a = &r->actions[j];
        PlError result = pl_validate_action(cfg, a);
        if (result != PL_OK && (r->enabled || result != PL_INVALID_MODE)) return result;
        if (r->enabled && a->type == BLE_RECONNECT && !r->offline) return PL_INVALID_PAYLOAD;
        if (r->enabled && r->offline)
            for (unsigned k = 0; k < a->count; ++k)
                if (cfg->pins[a->pins[k]].disconnect != AUTONOMOUS) return PL_INVALID_MODE;
    }
    return PL_OK;
}

PlError pl_validate_rules(const PlConfig *cfg, const PlCapability *caps) {
    if (cfg->count > PL_RULES) return PL_RESOURCE_EXHAUSTED;
    for (unsigned i = 0; i < cfg->count; ++i) {
        const PlRule *r = &cfg->rules[i];
        if (i && r->id <= cfg->rules[i-1].id) return PL_INVALID_PAYLOAD;
        PlError result = pl_validate_rule(cfg,caps,r);
        if (result != PL_OK) return result;
    }
    return PL_OK;
}

void pl_automation_reset(PlCore *core) {
    memset(core->rules, 0, sizeof core->rules);
    memset(core->timers, 0, sizeof core->timers);
    core->owned = 0;
    core->inhibited = 0;
    core->linkEvent = 0;
    core->linkAction = 0;
    for (unsigned i = 0; i < core->config.count; ++i)
        if (core->config.rules[i].enabled) core->owned |= pl_targets(&core->config.rules[i]);
}

static bool eval(const PlNode *tree, unsigned i, uint32_t levels, uint32_t events) {
    const PlNode *node = &tree[i];
    if (node->test > OR) return ((event_test(node->test) ? events : levels) & LEAF(i)) != 0;
    for (unsigned child = i + 1; child < node->end; child = tree[child].end) {
        if (eval(tree, child, levels, events) == (node->test == OR)) return node->test == OR;
    }
    return node->test == AND;
}

static bool calculate(const PlRule *rule, const PlSample *samples, uint32_t prior,
                      bool initialized, bool connected, uint8_t linkEvent,
                      uint32_t *levels, uint32_t *events) {
    *levels = *events = 0;
    for (unsigned i = 0; i < rule->nodes; ++i) {
        const PlNode *node = &rule->tree[i];
        unsigned test = node->test;
        if (test <= OR) continue;
        if (test >= PHONE_CONNECTED) {
            if (test == linkEvent) *events |= LEAF(i);
            if (connected == (test == PHONE_CONNECTED)) *levels |= LEAF(i);
            continue;
        }
        const PlSample *sample = &samples[node->pin];
        const int value = node->mv ? sample->mv : sample->value;
        if (!sample->valid || value < 0) return false;
        const bool was = (prior & LEAF(i)) != 0;
        int h = node->hysteresis;
        bool level;
        switch (test) {
        case LOW: level = value == 0; break;
        case HIGH: case RISING: case FALLING: level = value != 0; break;
        case ABOVE: case CROSS_ABOVE: level = value >= node->low - (was ? h : 0); break;
        case BELOW: case CROSS_BELOW: level = value <= node->low + (was ? h : 0); break;
        case INSIDE:
            level = value >= node->low - (was ? h : 0) && value <= node->high + (was ? h : 0);
            break;
        case OUTSIDE:
            level = value < node->low + (was ? h : 0) || value > node->high - (was ? h : 0);
            break;
        default: return false;
        }
        if (level) *levels |= LEAF(i);
        if (initialized && event_test(test) && level != was && (test == FALLING ? !level : level))
            *events |= LEAF(i);
    }
    return true;
}

bool pl_simulate(const PlRule *rule, const PlSample *previous, const PlSample samples[PL_PINS],
                 bool *valid, bool *edge) {
    uint32_t levels = 0, events = 0, prior = 0;
    *edge = false;
    *valid = (!previous || calculate(rule,previous,0,false,false,0,&prior,&events)) &&
             calculate(rule,samples,prior,previous != NULL,false,0,&levels,&events);
    if (*valid) *edge = !eval(rule->tree,0,levels,0) && eval(rule->tree,0,levels,events);
    return *valid && eval(rule->tree, 0, levels, events);
}

static void record(PlCore *core, unsigned i, uint64_t now, PlOutcome outcome, int pin,
                   int value, const char *reason) {
    const PlRule *rule = &core->config.rules[i];
    uint32_t seq = ++core->historySeq;
    PlHistory *entry = &core->history[(seq-1) % PL_HISTORY];
    *entry = (PlHistory){.sequence=seq, .time=now, .rule=rule->id, .pin=pin,
                         .value=value, .outcome=outcome, .reason=reason};
    for (unsigned j = 0; j < rule->nodes; ++j) {
        if (rule->tree[j].test <= OR || rule->tree[j].test >= PHONE_CONNECTED) continue;
        unsigned source = rule->tree[j].pin;
        const PlSample *sample = &core->samples[source];
        if (sample->valid) {
            entry->sampledPins |= BIT(source);
            entry->input[source] = sample->value;
        }
    }
}

static const PlAction *action_for(const PlRule *r, const PlTimer *timer) {
    return &r->actions[timer->index + (timer->otherwise ? r->thenCount : 0)];
}

static void queue(PlCore *core, unsigned i, uint64_t now, bool otherwise, bool latched) {
    const PlRule *r = &core->config.rules[i];
    if (!(otherwise ? r->elseCount : r->thenCount)) return;
    if (now < core->rules[i].coolUntil || (!core->connected && !r->offline)) {
        record(core, i, now, SUPPRESSED, -1, 0, now < core->rules[i].coolUntil ? "cooldown" : "offline");
        return;
    }
    for (unsigned t = 0; t < PL_TIMERS; ++t) {
        if (core->timers[t].used) continue;
        const PlAction *first = &r->actions[otherwise ? r->thenCount : 0];
        core->timers[t] = (PlTimer){.due=now+r->delay+first->delay, .rule=i, .used=true,
                                  .otherwise=otherwise, .latched=latched};
        core->rules[i].coolUntil = now + r->cooldown;
        core->rules[i].last = now;
        record(core, i, now, FIRED, -1, 0, otherwise ? "else" : "then");
        return;
    }
    record(core, i, now, OVERFLOW, -1, 0, "timer capacity");
    pl_critical(core);
}

static uint64_t evaluate_rule(PlCore *core, unsigned i, uint64_t now) {
    const PlRule *r = &core->config.rules[i];
    PlRuleState *s = &core->rules[i];
    if (!r->enabled) return 0;
    bool stale = false;
    for (unsigned j = 0; j < r->nodes; ++j) {
        if (r->tree[j].test <= OR || r->tree[j].test >= PHONE_CONNECTED) continue;
        const int pin = r->tree[j].pin;
        const PlPin *p = &core->config.pins[pin];
        const uint64_t deadline = (p->mode == INPUT ? 10u : p->sample) * 3u + 50u;
        if (now - core->samples[pin].sampled > deadline) stale = true;
    }
    uint32_t levels, events;
    if (stale || !calculate(r,core->samples,s->leaves,s->initialized,core->connected,
                            core->linkEvent,&levels,&events)) {
        if (s->healthy) {
            record(core, i, now, FAULT, -1, 0, "invalid or stale input");
            for (int pin = 0; pin < PL_PINS; ++pin)
                if (pl_targets(r) & BIT(pin)) pl_safe(core,pin);
        }
        s->healthy = s->initialized = s->timing = s->matured = false;
        s->leaves = s->edgeLatch = 0;
        for (unsigned j = 0; j < PL_TIMERS; ++j)
            if (core->timers[j].rule == i) core->timers[j].used = false;
        return pl_targets(r);
    }
    s->leaves = levels;
    s->healthy = true;
    const bool level = eval(r->tree, 0, levels, 0);
    if (!s->initialized) {
        s->initialized = true;
        s->level = level;
        s->matured = level && !r->startup;
        s->timing = level && r->startup;
        s->since = now;
    } else {
        if (s->level && !level) {
            if (s->matured) queue(core, i, now, true, false);
            s->matured = s->timing = false;
        }
        if (!s->level && level) {
            s->timing = true;
            s->since = now;
            s->edgeLatch = 0;
        }
        s->level = level;
    }
    if (!level && events && eval(r->tree,0,levels,events) && !s->edgeLatch) {
        s->edgeLatch = events;
        s->since = now;
    }
    if (s->edgeLatch && r->duration) {
        for (unsigned j = 0; j < r->nodes; ++j) {
            const bool levelHeld = ((levels & LEAF(j)) != 0) == (r->tree[j].test != FALLING);
            if ((s->edgeLatch & LEAF(j)) && !levelHeld) {
                s->edgeLatch &= ~LEAF(j);
            }
        }
    }
    if (s->edgeLatch && !eval(r->tree, 0, levels, s->edgeLatch)) s->edgeLatch = 0;
    if ((s->timing || s->edgeLatch) && now - s->since >= r->duration) {
        queue(core, i, now, false, s->edgeLatch != 0);
        s->matured = s->timing;
        s->timing = false;
        s->edgeLatch = 0;
    }
    return 0;
}

static void dispatch(PlCore *core, unsigned index, uint64_t now, uint64_t *claimed,
                     uint64_t faulty) {
    PlTimer *timer = &core->timers[index];
    if (!timer->used) return;
    const unsigned i = timer->rule;
    const PlRule *r = &core->config.rules[i];
    const PlRuleState *s = &core->rules[i];
    if (!s->healthy || (!core->connected && !r->offline) ||
        (timer->latched ? (r->guard && !eval(r->tree, r->guard, s->leaves, 0))
                        : (s->level == timer->otherwise))) {
        timer->used = false;
        record(core, i, now, CANCELLED, -1, 0, "condition no longer holds");
        return;
    }
    const PlAction *a = action_for(r, timer);
    const uint64_t pins = action_targets(a);
    const uint64_t blocked = *claimed | faulty | timer->excluded;
    bool override = false;
    for (unsigned j = 0; j < a->count; ++j)
        if (core->outputs[a->pins[j]].overrideUntil > now) override = true;
    if (override || (pins & blocked)) {
        record(core, i, now, SUPPRESSED, a->pins[0], 0, override || (pins & timer->excluded)
               ? "manual override" : pins & faulty ? "input fault" : "higher priority action");
    } else if (pl_ble_action(a->type)) {
        if (core->linkAction)
            record(core,i,now,SUPPRESSED,-1,0,"higher priority Bluetooth action");
        else {
            core->linkAction = a->type;
            record(core,i,now,DONE,-1,0,a->type == BLE_RECONNECT
                   ? "Bluetooth reconnect requested" : "Bluetooth disconnect requested");
        }
    } else if (a->type == CANCEL) {
        for (unsigned j = 0; j < PL_TIMERS; ++j) {
            PlTimer *other = &core->timers[j];
            if (j == index || !other->used || other->rule != i) continue;
            if (action_for(r, other)->name == a->name) {
                other->used = false;
                record(core, i, now, CANCELLED, -1, 0, "named cancellation");
            }
        }
        record(core, i, now, DONE, -1, 0, "cancellation processed");
    } else {
        *claimed |= pins;
        if (pl_execute(core, a, now, false) != PL_OK) {
            record(core, i, now, FAULT, a->pins[0], 0, "GPIO write failed");
            return;
        }
        for (unsigned j = 0; j < a->count; ++j)
            record(core, i, now, DONE, a->pins[j], core->outputs[a->pins[j]].value, "applied");
    }
    if (++timer->index >= (timer->otherwise ? r->elseCount : r->thenCount))
        timer->used = false;
    else timer->due = now + action_for(r, timer)->delay;
}

void pl_automation_tick(PlCore *core, uint64_t now) {
    core->linkAction = 0;
    uint64_t faulty = 0;
    for (unsigned i = 0; i < core->config.count && !core->critical; ++i)
        faulty |= evaluate_rule(core, i, now);
    if (core->critical) return;
    core->inhibited = faulty;
    for (unsigned i = 0; i < PL_TIMERS; ++i) {
        PlTimer *timer = &core->timers[i];
        if (!timer->used) continue;
        const PlRule *rule = &core->config.rules[timer->rule];
        const PlRuleState *state = &core->rules[timer->rule];
        const bool holds = timer->latched ? (!rule->guard || eval(rule->tree,rule->guard,state->leaves,0))
                                         : (state->level != timer->otherwise);
        if (!holds) {
            timer->used = false;
            record(core,timer->rule,now,CANCELLED,-1,0,"condition no longer holds");
        }
    }
    uint64_t claimed = 0;
    uint32_t visited = 0;
    for (unsigned pass = 0; pass < PL_TIMERS && !core->critical; ++pass) {
        int best = -1;
        for (unsigned j = 0; j < PL_TIMERS; ++j) {
            const PlTimer *t = &core->timers[j];
            if (!t->used || t->due > now || (visited & LEAF(j))) continue;
            const PlRule *r = &core->config.rules[t->rule];
            if (best >= 0) {
                const PlRule *current = &core->config.rules[core->timers[best].rule];
                if (r->priority < current->priority ||
                    (r->priority == current->priority && r->id >= current->id)) continue;
            }
            best = (int)j;
        }
        if (best < 0) break;
        visited |= LEAF(best);
        dispatch(core, best, now, &claimed, faulty);
    }
}
