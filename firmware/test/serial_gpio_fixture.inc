/* Included only by the separately prepared fixture project. */
typedef struct {
    bool armed, pending;
    uint64_t due;
#ifdef PL_TEST_PHONE_RULES
    int linkPin;
#endif
} SerialGpioTest;

#ifdef PL_TEST_PHONE_RULES
int pl_fixture_install_phone_rules(void);
#endif

static void serial_gpio_arm(SerialGpioTest *test) {
    const PlConfig *c = &pl_core.config;
    const PlPin *in = &c->pins[19], *out = &c->pins[23];
    const PlRule *r = &c->rules[0];
    test->armed = pl_version.revision == 1 && !c->reconnect && c->count == 1 &&
        in->mode == INPUT && in->pull == PULL_DOWN && !in->invert &&
        out->mode == OUTPUT && out->disconnect == AUTONOMOUS && out->safe == 0 &&
        !out->invert && !out->startup && r->id == 1 && r->enabled && r->offline &&
        !r->startup && r->nodes == 1 && r->tree[0].pin == 19 && r->tree[0].test == HIGH &&
        r->thenCount == 1 && r->elseCount == 1;
    for (int pin = 0; pin < PL_PINS; ++pin)
        if (pin != 19 && pin != 23 && c->pins[pin].mode) test->armed = false;
    for (int i = 0; i < 2; ++i) {
        const PlAction *action = &r->actions[i];
        if (action->type != SET || action->count != 1 || action->pins[0] != 23 ||
            action->values[0] != (i == 0)) test->armed = false;
    }
    ESP_LOGI(tag,"SERIAL_GPIO revision=%u armed=%d",(unsigned)pl_version.revision,test->armed);
#ifdef PL_TEST_PHONE_RULES
    test->armed = false;
    test->linkPin = pl_fixture_install_phone_rules();
    ESP_LOGI(tag,"PHONE_RULE_TEST pin=%d",test->linkPin);
#endif
}

static bool serial_gpio_offline(void) {
    return !pl_ble_session() && !pl_core.connected && !strcmp(pl_ble_state(),"IDLE");
}

static void serial_gpio_command(SerialGpioTest *test,const char *command,uint64_t now) {
#ifdef PL_TEST_PHONE_RULES
    if (!strcmp(command,"LINK RULE STATUS")) {
        const int pin = test->linkPin;
        if (pin < 0 || gpio_input_enable(pin) != ESP_OK) {
            ESP_LOGW(tag,"PHONE_RULE_TEST unavailable");
            return;
        }
        const uint32_t seq = pl_core.historySeq;
        const PlHistory *last = seq ? &pl_core.history[(seq-1)%PL_HISTORY] : NULL;
        ESP_LOGI(tag,"PHONE_RULE_TEST pin=%d connected=%d pad=%d logical=%d history=%u applied=%d",
                 pin,pl_core.connected,gpio_get_level(pin),pl_core.outputs[pin].value,
                 (unsigned)seq,last && last->pin == pin && last->outcome == DONE);
        return;
    }
#endif
    if (!strcmp(command,"FORGET BLUETOOTH")) {
        if (!resetPending) reset_device(RESET_BLUETOOTH);
        return;
    }
    if (!strcmp(command,"SNAPSHOT")) {
        ESP_LOGI(tag,"TEST snapshot revision=%u hash=%s",
                 (unsigned)pl_version.revision,pl_version.hash);
        return;
    }
    if (!strcmp(command,"LED STATUS")) {
        gpio_io_config_t config;
        if (gpio_get_io_config(onboardLed,&config) == ESP_OK)
            ESP_LOGI(tag,"LED_TEST pin=%d input=%d output=%d level=%d",
                     onboardLed,config.ie,config.oe,gpio_get_level(onboardLed));
        return;
    }
    if (!strcmp(command,"PAIR")) {
        if (pl_ble_session() || pl_core.connected) {
            ESP_LOGW(tag,"SERIAL_GPIO ERR pairing unavailable");
            return;
        }
        pl_ble_window(true);
        ESP_LOGI(tag,"SERIAL_GPIO pairing requested");
        return;
    }
    if (!test->armed || !serial_gpio_offline() || test->pending || pl_core.critical) {
        ESP_LOGW(tag,"SERIAL_GPIO ERR unavailable");
        return;
    }
    if (strcmp(command,"READ")) {
        gpio_pull_mode_t pull;
        if (!strcmp(command,"HIGH")) pull = GPIO_PULLUP_ONLY;
        else if (!strcmp(command,"LOW")) pull = GPIO_PULLDOWN_ONLY;
        else {
            ESP_LOGW(tag,"SERIAL_GPIO ERR unknown command");
            return;
        }
        if (gpio_set_pull_mode(19,pull) != ESP_OK) {
            ESP_LOGW(tag,"SERIAL_GPIO ERR GPIO19 pull");
            return;
        }
    }
    test->due = now+150;
    test->pending = true;
}

static void serial_gpio_tick(SerialGpioTest *test,uint64_t now) {
    if (!test->pending || now < test->due) return;
    test->pending = false;
    if (!serial_gpio_offline() || pl_core.critical || gpio_input_enable(23) != ESP_OK) {
        ESP_LOGW(tag,"SERIAL_GPIO ERR readback unavailable");
        return;
    }
    const PlSample *input = &pl_core.samples[19];
    const uint32_t history = pl_core.historySeq;
    const PlHistory *last = history ? &pl_core.history[(history-1)%PL_HISTORY] : NULL;
    const bool applied = last && last->rule == 1 && last->outcome == DONE &&
                         last->pin == 23 && last->value == pl_core.outputs[23].value;
    ESP_LOGI(tag,"SERIAL_GPIO pad19=%d debounced=%d valid=%d pad23=%d commanded=%d history=%u applied=%d offline=1",
             gpio_get_level(19),input->value,input->valid,gpio_get_level(23),
             pl_core.outputs[23].value,(unsigned)history,applied);
}
