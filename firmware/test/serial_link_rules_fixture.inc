/* Compiled into config.c only in the serial phone-rule fixture. */
int pl_fixture_install_phone_rules(void) {
    const int candidates[] = {18,21,22,25,26,32,33,4,13,14};
    int pin = -1;
    for (unsigned i = 0; i < sizeof candidates / sizeof candidates[0]; ++i) {
        const int candidate = candidates[i];
        if (!pl_core.config.pins[candidate].mode && pl_core.caps[candidate].output) {
            pin = candidate;
            break;
        }
    }
    if (pin < 0 || pl_core.config.count > PL_RULES-2) return -1;
    staging = pl_core.config;
    const unsigned last = staging.count ? staging.rules[staging.count-1].id : 0;
    if (last > UINT16_MAX-2) return -1;
    staging.pins[pin] = (PlPin){.mode=OUTPUT,.sample=100,.filter=1,.disconnect=AUTONOMOUS};
    staging.rules[staging.count++] = (PlRule){.id=last+1,.name="Bench phone connected",
        .enabled=true,.nodes=1,.thenCount=1,
        .tree={{.test=PHONE_CONNECTED,.end=1}},
        .actions={{.type=SET,.count=1,.pins={pin},.values={1}}}};
    staging.rules[staging.count++] = (PlRule){.id=last+2,.name="Bench phone disconnected",
        .enabled=true,.offline=true,.delay=400,.nodes=1,.thenCount=1,
        .tree={{.test=PHONE_DISCONNECTED,.end=1}},
        .actions={{.type=PULSE,.count=1,.pins={pin},.values={1},.width=2000}}};
    if (pl_validate(&staging,pl_core.caps) != PL_OK || !pl_install(&pl_core,&staging,true))
        return -1;
    return pin;
}
