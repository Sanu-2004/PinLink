#include "device.h"
#include "wire.h"
#include "esp_log.h"
#include "host/ble_att.h"
#include "host/ble_gap.h"
#include "host/ble_gatt.h"
#include "host/ble_hs.h"
#include "host/ble_store.h"
#include "host/ble_uuid.h"
#include "freertos/task.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define UUID(n) BLE_UUID128_INIT(0x1d,0x55,0x20,0x8b,0xe2,0x29,0x14,0xa2, \
                                0x5a,0x47,0xe9,0x4d,n,0x00,0xa5,0x7a)
#ifndef PL_PAIRING_SECONDS
#define PL_PAIRING_SECONDS 60
#endif
#ifndef PL_RECONNECT_SECONDS
#define PL_RECONNECT_SECONDS 25
#endif
static const ble_uuid128_t service = UUID(1), identity = UUID(2), commandUuid = UUID(3), events = UUID(4);
static const uint8_t marker[] = {0xfe,0xff,'P','L','1'};
static const char *tag = "PinLink BLE";
static uint16_t connection = BLE_HS_CONN_HANDLE_NONE, eventHandle;
static bool synchronized, indicating, subscribed, enrollment, advertising;
static uint64_t expire, connectionDeadline, txDeadline;
static uint32_t counter;
static PlReceiver receiver;
static PlMessage tx;
static uint16_t txLength, txIndex, txCapacity;
static QueueHandle_t replies, telemetry;
static struct ble_npl_callout poll;
static atomic_uint session, readyRequest, terminateRequest;
static atomic_uchar ruleRequest;
static atomic_bool touchRequest, automatic, clearRequest;
static atomic_int clearResult;
static atomic_int lifecycle = BOOT;
static portMUX_TYPE peerLock = portMUX_INITIALIZER_UNLOCKED;
static uint8_t peerAddress[7], ownerAddress[7];
static bool peerKnown, peerEnrollment, ownerKnown;
static bool ruleClosing, ruleReopen;
// Accessed only on the NimBLE host queue.
static bool reconnectSuppressed;
static uint64_t nextReconnect;

void ble_store_config_init(void);
static int gap_event(struct ble_gap_event *event, void *arg);
static void advertise(bool open, uint64_t deadline);

uint32_t pl_ble_session(void) { return atomic_load(&session); }
const char *pl_ble_state(void) {
    static const char *values[] = {"BOOT","IDLE","PAIRING_ADVERTISING","CONNECTING",
                                   "AUTHENTICATING","READY","DISCONNECTED","ERROR"};
    return values[atomic_load(&lifecycle)];
}
void pl_ble_policy(bool enabled) { atomic_store(&automatic,enabled); }
void pl_ble_owner(const uint8_t identity[7]) {
    portENTER_CRITICAL(&peerLock);
    memcpy(ownerAddress,identity,sizeof ownerAddress);
    ownerKnown = true;
    portEXIT_CRITICAL(&peerLock);
}
void pl_ble_window(bool open) { if (open) atomic_store(&touchRequest,true); }
void pl_ble_rule_action(uint8_t action) { atomic_store(&ruleRequest,action); }
void pl_ble_ready(uint32_t generation) { atomic_store(&readyRequest,generation); }
void pl_ble_disconnect(uint32_t generation) { atomic_store(&terminateRequest,generation); }
bool pl_ble_clear_bonds(void) {
    atomic_store(&clearResult,0);
    atomic_store(&clearRequest,true);
    for (unsigned i = 0; i < 150; ++i) {
        const int result = atomic_load(&clearResult);
        if (result) return result > 0;
        vTaskDelay(pdMS_TO_TICKS(10));
    }
    return false;
}
bool pl_ble_peer(uint32_t generation, uint8_t out[7], bool *open) {
    portENTER_CRITICAL(&peerLock);
    const bool ok = generation && generation == pl_ble_session() && peerKnown;
    if (ok) {
        memcpy(out,peerAddress,7);
        *open = peerEnrollment;
    }
    portEXIT_CRITICAL(&peerLock);
    return ok;
}
bool pl_ble_send(PlMessage message) {
    if (message.json && strlen(message.json) <= PL_MESSAGE && message.generation == pl_ble_session() &&
        xQueueSend(message.id ? replies : telemetry,&message,0) == pdTRUE) return true;
    free(message.json);
    return false;
}

static int gatt(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg) {
    (void)attr; (void)arg;
    if (conn != connection) return BLE_ATT_ERR_INSUFFICIENT_AUTHEN;
    struct ble_gap_conn_desc desc;
    if (!peerKnown || ble_gap_conn_find(conn,&desc) || !desc.sec_state.encrypted || !desc.sec_state.bonded)
        return BLE_ATT_ERR_INSUFFICIENT_ENC;
    if (!ble_uuid_cmp(ctxt->chr->uuid,&identity.u) && ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        static const char value[] = "{\"product\":\"PinLink\",\"v\":1}";
        return os_mbuf_append(ctxt->om,value,sizeof value-1) ? BLE_ATT_ERR_INSUFFICIENT_RES : 0;
    }
    if (ble_uuid_cmp(ctxt->chr->uuid,&commandUuid.u) || ctxt->op != BLE_GATT_ACCESS_OP_WRITE_CHR)
        return BLE_ATT_ERR_WRITE_NOT_PERMITTED;
    if (!subscribed) return BLE_ATT_ERR_UNLIKELY;
    uint8_t frame[PL_FRAME];
    uint16_t size;
    if (ble_hs_mbuf_to_flat(ctxt->om,frame,sizeof frame,&size)) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    PlWireStatus outcome = pl_receive(&receiver,frame,size,pl_now());
    if (outcome == WIRE_BAD) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    if (outcome == WIRE_COMPLETE) {
        if (!receiver.id) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
        PlMessage req = {pl_ble_session(),receiver.id,strdup((char *)receiver.data)};
        if (!req.json || xQueueSend(pl_requests,&req,0) != pdTRUE) {
            free(req.json);
            return BLE_ATT_ERR_INSUFFICIENT_RES;
        }
    }
    return 0;
}
static const struct ble_gatt_svc_def services[] = {
    {.type=BLE_GATT_SVC_TYPE_PRIMARY,.uuid=&service.u,
     .characteristics=(const struct ble_gatt_chr_def[]){
        {.uuid=&identity.u,.access_cb=gatt,.flags=BLE_GATT_CHR_F_READ|BLE_GATT_CHR_F_READ_ENC},
        {.uuid=&commandUuid.u,.access_cb=gatt,.flags=BLE_GATT_CHR_F_WRITE|BLE_GATT_CHR_F_WRITE_ENC},
        {.uuid=&events.u,.access_cb=gatt,.flags=BLE_GATT_CHR_F_INDICATE,.val_handle=&eventHandle},
        {0}}},
    {0}
};

static void release_tx(void) {
    free(tx.json);
    tx = (PlMessage){0};
    indicating = false;
    txIndex = 0;
}

static void cleanup(void) {
    portENTER_CRITICAL(&peerLock);
    peerKnown = false;
    atomic_store(&session,0);
    portEXIT_CRITICAL(&peerLock);
    connection = BLE_HS_CONN_HANDLE_NONE;
    subscribed = false;
    receiver.next = 0;
    release_tx();
    PlMessage stale;
    while (xQueueReceive(replies,&stale,0) == pdTRUE) free(stale.json);
    while (xQueueReceive(telemetry,&stale,0) == pdTRUE) free(stale.json);
}

static void advertise(bool open, uint64_t deadline) {
    if (!synchronized || connection != BLE_HS_CONN_HANDLE_NONE) return;
    const uint64_t now = pl_now();
    if (!deadline) deadline = now + (open ? PL_PAIRING_SECONDS : PL_RECONNECT_SECONDS)*1000;
    if (now >= deadline) {
        atomic_store(&lifecycle,IDLE);
        return;
    }
    if (advertising) (void)ble_gap_adv_stop();
    struct ble_hs_adv_fields fields = {0};
    fields.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    fields.uuids128 = (ble_uuid128_t *)&service;
    fields.num_uuids128 = 1;
    fields.uuids128_is_complete = 1;
    fields.svc_data_uuid16 = marker;
    fields.svc_data_uuid16_len = sizeof marker;
    struct ble_hs_adv_fields scan = {0};
    scan.name = (const uint8_t *)pl_device_name;
    scan.name_len = strlen(pl_device_name);
    scan.name_is_complete = 1;
    const int ms = (int)(deadline-now);
    struct ble_gap_adv_params args = {.conn_mode=BLE_GAP_CONN_MODE_UND,.disc_mode=BLE_GAP_DISC_MODE_GEN};
    const int rc = ble_gap_adv_set_fields(&fields) || ble_gap_adv_rsp_set_fields(&scan) ||
                   ble_gap_adv_start(BLE_OWN_ADDR_RANDOM,NULL,ms,&args,gap_event,NULL);
    advertising = !rc;
    enrollment = open && !rc;
    expire = deadline;
    atomic_store(&lifecycle,rc ? ERROR : PAIRING_ADVERTISING);
    if (rc) ESP_LOGW(tag,"Advertising could not start.");
}

static void rule_reconnect(uint64_t now) {
    reconnectSuppressed = false;
    portENTER_CRITICAL(&peerLock);
    const bool owned = ownerKnown;
    portEXIT_CRITICAL(&peerLock);
    if (!owned) return;
    if (ruleClosing) ruleReopen = true;
    else if (!advertising) advertise(false,now + PL_PAIRING_SECONDS*1000);
}

static void rule_disconnect(void) {
    reconnectSuppressed = true;
    expire = 0;
    enrollment = false;
    ruleReopen = false;
    if (advertising) {
        if (ble_gap_adv_stop()) return;
        advertising = false;
    }
    if (connection == BLE_HS_CONN_HANDLE_NONE) {
        atomic_store(&lifecycle,IDLE);
    } else {
        const int result = ble_gap_terminate(connection,BLE_ERR_REM_USER_CONN_TERM);
        ruleClosing = result == 0 || result == BLE_HS_EALREADY;
        if (!ruleClosing) ESP_LOGW(tag,"Rule could not disconnect Bluetooth (%d).",result);
    }
}

static void confirm_encryption(uint16_t handle) {
    struct ble_gap_conn_desc desc;
    const int rc = ble_gap_conn_find(handle,&desc);
    if (rc || !desc.sec_state.encrypted || !desc.sec_state.bonded || desc.sec_state.key_size != 16) {
        ESP_LOGW(tag,"Secure connection verification failed (%d).",rc);
        (void)ble_gap_terminate(handle,BLE_ERR_REM_USER_CONN_TERM);
        return;
    }
    const struct ble_store_key_sec key = {.peer_addr=desc.peer_id_addr};
    struct ble_store_value_sec bond = {0};
    const bool secureBond = !ble_store_read_our_sec(&key,&bond) && bond.sc &&
                            bond.ltk_present && bond.key_size == 16;
    explicit_bzero(&bond,sizeof bond);
    if (!secureBond) {
        ESP_LOGW(tag,"No 128-bit LE Secure Connections bond for this link.");
        (void)ble_gap_terminate(handle,BLE_ERR_REM_USER_CONN_TERM);
        return;
    }
    portENTER_CRITICAL(&peerLock);
    peerAddress[0] = desc.peer_id_addr.type & 1;
    memcpy(peerAddress+1,desc.peer_id_addr.val,6);
    peerKnown = true;
    peerEnrollment = enrollment;
    portEXIT_CRITICAL(&peerLock);
    atomic_store(&lifecycle,AUTHENTICATING);
}

static int repair_bond(const struct ble_gap_repeat_pairing *request) {
    if (!enrollment || pl_now() >= expire || request->conn_handle != connection ||
        atomic_load(&lifecycle) != CONNECTING || !request->new_bonding ||
        !request->new_sc || request->new_key_size != 16)
        return BLE_GAP_REPEAT_PAIRING_IGNORE;
    struct ble_gap_conn_desc desc;
    if (ble_gap_conn_find(request->conn_handle,&desc)) return BLE_GAP_REPEAT_PAIRING_IGNORE;
    const ble_addr_t *peer = &desc.peer_id_addr;
    portENTER_CRITICAL(&peerLock);
    const bool isOwner = ownerKnown && ownerAddress[0] == (peer->type & 1) &&
                         !memcmp(ownerAddress+1,peer->val,sizeof peer->val);
    portEXIT_CRITICAL(&peerLock);
    if (!isOwner || ble_store_util_delete_peer(peer)) return BLE_GAP_REPEAT_PAIRING_IGNORE;
    ESP_LOGI(tag,"Replacing the owner's stale BLE bond in the touch window.");
    return BLE_GAP_REPEAT_PAIRING_RETRY;
}

static int gap_event(struct ble_gap_event *ev, void *arg) {
    (void)arg;
    switch (ev->type) {
    case BLE_GAP_EVENT_CONNECT:
        advertising = false;
        if (ev->connect.status) {
            ESP_LOGW(tag,"Connection attempt failed (%d).",ev->connect.status);
            bool open = enrollment;
            if (pl_now() < expire) advertise(open,expire);
            else atomic_store(&lifecycle,IDLE);
            break;
        }
        connection = ev->connect.conn_handle;
        connectionDeadline = pl_now()+35000;
        if (++counter == 0) ++counter;
        atomic_store(&session,counter);
        atomic_store(&lifecycle,CONNECTING);
        // The central starts or restores link security when it reads identity.
        // This keeps Android's GATT discovery clear of an unsolicited bond prompt.
        break;
    case BLE_GAP_EVENT_ENC_CHANGE:
        if (ev->enc_change.status) {
            ESP_LOGW(tag,"Link security failed (%d).",ev->enc_change.status);
            if (ev->enc_change.status != BLE_HS_ENOTCONN)
                (void)ble_gap_terminate(ev->enc_change.conn_handle,BLE_ERR_REM_USER_CONN_TERM);
        }
        else confirm_encryption(ev->enc_change.conn_handle);
        break;
    case BLE_GAP_EVENT_REPEAT_PAIRING:
        return repair_bond(&ev->repeat_pairing);
    case BLE_GAP_EVENT_SUBSCRIBE:
        if (ev->subscribe.attr_handle == eventHandle) subscribed = ev->subscribe.cur_indicate;
        break;
    case BLE_GAP_EVENT_DISCONNECT: {
        const bool wasReady = atomic_load(&lifecycle) == READY;
        if (!wasReady) ESP_LOGI(tag,"Disconnected before authentication (%d).",ev->disconnect.reason);
        cleanup();
        atomic_store(&lifecycle,DISCONNECTED);
        if (ruleClosing) {
            ruleClosing = false;
            if (ruleReopen) rule_reconnect(pl_now());
            ruleReopen = false;
        } else if (wasReady && atomic_load(&automatic)) advertise(false,0);
        else if (!wasReady && pl_now() < expire) advertise(enrollment,expire);
        break;
    }
    case BLE_GAP_EVENT_ADV_COMPLETE:
        if (connection == BLE_HS_CONN_HANDLE_NONE) {
            advertising = false;
            enrollment = false;
            atomic_store(&lifecycle,IDLE);
        }
        break;
    case BLE_GAP_EVENT_NOTIFY_TX:
        if (ev->notify_tx.indication && indicating && ev->notify_tx.attr_handle == eventHandle &&
            ev->notify_tx.status != 0) {
            indicating = false;
            if (ev->notify_tx.status == BLE_HS_EDONE) txIndex++;
            else (void)ble_gap_terminate(connection,BLE_ERR_REM_USER_CONN_TERM);
        }
        break;
    default:
        break;
    }
    return 0;
}

static void check_tx(uint64_t now) {
    if (connection == BLE_HS_CONN_HANDLE_NONE || !subscribed || !peerKnown) return;
    if (indicating) {
        if (now >= txDeadline) (void)ble_gap_terminate(connection,BLE_ERR_REM_USER_CONN_TERM);
        return;
    }
    for (unsigned attempt = 0; attempt < 2; ++attempt) {
        if (!tx.json) {
            if (xQueueReceive(replies,&tx,0) != pdTRUE && xQueueReceive(telemetry,&tx,0) != pdTRUE) return;
            if (tx.generation != pl_ble_session()) { release_tx(); continue; }
            txLength = strlen(tx.json);
            uint16_t limit = ble_att_mtu(connection)-3;
            txCapacity = limit < PL_FRAME ? limit : PL_FRAME;
        }
        uint8_t frame[PL_FRAME];
        size_t length = pl_frame(frame,(uint8_t *)tx.json,txLength,tx.id,txIndex,txCapacity);
        if (!length) { release_tx(); continue; }
        struct os_mbuf *packet = ble_hs_mbuf_from_flat(frame,length);
        if (!packet) return;
        indicating = true;
        txDeadline = now+5000;
        if (ble_gatts_indicate_custom(connection,eventHandle,packet)) indicating = false;
        return;
    }
}

static void poll_ble(struct ble_npl_event *event) {
    (void)event;
    const uint64_t now = pl_now();
    if (atomic_exchange(&clearRequest,false))
        atomic_store(&clearResult,ble_store_clear() == 0 ? 1 : -1);
    switch (atomic_exchange(&ruleRequest,0)) {
    case BLE_RECONNECT: rule_reconnect(now); break;
    case BLE_DISCONNECT: rule_disconnect(); break;
    }
    if (atomic_exchange(&touchRequest,false) && connection == BLE_HS_CONN_HANDLE_NONE) {
        reconnectSuppressed = false;
        advertise(true,0);
    }
    portENTER_CRITICAL(&peerLock);
    const bool hasOwner = ownerKnown;
    portEXIT_CRITICAL(&peerLock);
    // A reboot or expired reconnect window must not strand the saved phone.
    // These windows never permit enrollment or bond replacement.
    if (hasOwner && atomic_load(&automatic) && !reconnectSuppressed &&
        connection == BLE_HS_CONN_HANDLE_NONE && !advertising &&
        now >= nextReconnect && now >= expire) {
        advertise(false,0);
        nextReconnect = now + 60000;
    }
    const uint32_t current = pl_ble_session(), ready = atomic_exchange(&readyRequest,0);
    if (current && ready == current) atomic_store(&lifecycle,READY);
    const uint32_t terminate = atomic_exchange(&terminateRequest,0);
    if (current && (terminate == current || (atomic_load(&lifecycle) != READY && now >= connectionDeadline)))
        (void)ble_gap_terminate(connection,BLE_ERR_REM_USER_CONN_TERM);
    check_tx(now);
    ble_npl_callout_reset(&poll,ble_npl_time_ms_to_ticks32(5));
}

static void sync_ble(void) {
    if (ble_hs_id_set_rnd(pl_radio_address) != 0) {
        atomic_store(&lifecycle,ERROR);
        return;
    }
    synchronized = true;
    atomic_store(&lifecycle,IDLE);
    ble_npl_callout_init(&poll,nimble_port_get_dflt_eventq(),poll_ble,NULL);
    ble_npl_callout_reset(&poll,ble_npl_time_ms_to_ticks32(5));
}

static void reset_ble(int reason) {
    (void)reason;
    synchronized = advertising = false;
    ruleClosing = ruleReopen = false;
    cleanup();
    atomic_store(&lifecycle,ERROR);
}

static void host(void *arg) {
    (void)arg;
    nimble_port_run();
    nimble_port_freertos_deinit();
}

bool pl_ble_init(void) {
    replies = xQueueCreate(2,sizeof(PlMessage));
    telemetry = xQueueCreate(1,sizeof(PlMessage));
    if (!replies || !telemetry || nimble_port_init() != ESP_OK) return false;
    ble_hs_cfg.sync_cb = sync_ble;
    ble_hs_cfg.reset_cb = reset_ble;
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_NO_INPUT_OUTPUT;
    ble_hs_cfg.sm_sc = 1;
    // NimBLE's SC-only mode requires MITM on encrypted ATT attributes.
    // Legacy SMP is disabled. The protected GATT session checks the SC bond
    // and uses a fresh seed for the application challenge.
    ble_hs_cfg.sm_sc_only = 0;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_mitm = 0;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_store_config_init();
    ble_svc_gap_init();
    ble_svc_gatt_init();
    if (ble_svc_gap_device_name_set(pl_device_name) ||
        ble_gatts_count_cfg(services) || ble_gatts_add_svcs(services)) return false;
    nimble_port_freertos_init(host);
    return true;
}
