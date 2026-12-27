#include "zephyr/kernel.h"
#include "zephyr/bluetooth/bluetooth.h"
#include "zephyr/bluetooth/conn.h"
#include "zephyr/bluetooth/services/nus.h"
#include "zephyr/drivers/uart.h"

#define CHUNK_MAX 244
#define RX_QUIET_US 1000

typedef struct {
    uint16_t len;
    uint8_t data[CHUNK_MAX];
} chunk_t;

K_MSGQ_DEFINE(to_uart, sizeof(chunk_t), 4, 2);
K_MSGQ_DEFINE(to_ble, sizeof(chunk_t), 4, 2);
K_SEM_DEFINE(tx_done, 0, 1);

static const struct device *uart = DEVICE_DT_GET(DT_NODELABEL(uart0));
static uint8_t rx_buf[2][CHUNK_MAX];
static int rx_next;

static const struct bt_data ad[] = {
    BT_DATA_BYTES(BT_DATA_FLAGS, BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR),
    BT_DATA(BT_DATA_NAME_COMPLETE, CONFIG_BT_DEVICE_NAME,
            sizeof(CONFIG_BT_DEVICE_NAME) - 1),
};

static const struct bt_data sd[] = {
    BT_DATA_BYTES(BT_DATA_UUID128_ALL, BT_UUID_NUS_SRV_VAL),
};

// Bluetooth -> queue
static void received(struct bt_conn *conn, const void *data,
                     uint16_t len, void *ctx) {
    static chunk_t chunk;
    if(len > CHUNK_MAX) return;

    chunk.len = len;
    memcpy(chunk.data, data, len);
    if(k_msgq_put(&to_uart, &chunk, K_NO_WAIT) != 0) {
        printk("uart queue full\n");
    }
}

static struct bt_nus_cb nordic_uart_callback = {
    .received = received,
};

static int start_rx(void) {
    rx_next = 1;
    return uart_rx_enable(uart, rx_buf[0], CHUNK_MAX, RX_QUIET_US);
}

// UART -> queue, runs in an interrupt
static void uart_event(const struct device *dev, struct uart_event *e,
                       void *ctx) {
    static chunk_t chunk;

    switch(e->type) {
        case UART_TX_DONE:
            k_sem_give(&tx_done);
            break;
        case UART_RX_RDY:
            chunk.len = e->data.rx.len;
            memcpy(chunk.data, e->data.rx.buf + e->data.rx.offset,
                   chunk.len);
            k_msgq_put(&to_ble, &chunk, K_NO_WAIT);
            break;
        case UART_RX_BUF_REQUEST:
            uart_rx_buf_rsp(dev, rx_buf[rx_next], CHUNK_MAX);
            rx_next ^= 1;
            break;
        case UART_RX_DISABLED:
            // reception stops after a line error
            start_rx();
            break;
        default:
            break;
    }
}

// queue -> UART
static void uart_tx_thread(void *a, void *b, void *c) {
    static chunk_t chunk; // static: the DMA reads from it

    while(1) {
        k_msgq_get(&to_uart, &chunk, K_FOREVER);
        int err = uart_tx(uart, chunk.data, chunk.len, SYS_FOREVER_US);
        if(err == 0) {
            k_sem_take(&tx_done, K_FOREVER);
            printk("uart sent %d\n", chunk.len);
        } else {
            printk("uart tx failed: %d\n", err);
        }
    }
}

// queue -> Bluetooth
static void ble_tx_thread(void *a, void *b, void *c) {
    static chunk_t chunk;

    while(1) {
        k_msgq_get(&to_ble, &chunk, K_FOREVER);
        printk("uart got %d\n", chunk.len);
        int err = bt_nus_send(NULL, chunk.data, chunk.len);
        if(err != 0) printk("ble send failed: %d\n", err);
    }
}

K_THREAD_DEFINE(uart_tx_id, 1024, uart_tx_thread, NULL, NULL, NULL, 5, 0, 0);
K_THREAD_DEFINE(ble_tx_id, 2048, ble_tx_thread, NULL, NULL, NULL, 5, 0, 0);

static void start_advertising(void) {
    int err = bt_le_adv_start(BT_LE_ADV_CONN_FAST_1, ad, ARRAY_SIZE(ad),
                              sd, ARRAY_SIZE(sd));
    printk("advertising: %d\n", err);
}

static void connected(struct bt_conn *conn, uint8_t err) {
    printk("connected: %d\n", err);
}

static void disconnected(struct bt_conn *conn, uint8_t reason) {
    printk("disconnected: %d\n", reason);
}

BT_CONN_CB_DEFINE(conn_callbacks) = {
    .connected = connected,
    .disconnected = disconnected,
    .recycled = start_advertising,
};

int main(void) {
    if(!device_is_ready(uart)) {
        printk("uart not ready\n");
        return -1;
    }

    int err = uart_callback_set(uart, uart_event, NULL);
    if(err != 0) {
        printk("uart callback failed: %d\n", err);
        return err;
    }

    err = start_rx();
    if(err != 0) {
        printk("uart rx failed: %d\n", err);
        return err;
    }

    err = bt_nus_cb_register(&nordic_uart_callback, NULL);
    if(err != 0) {
        printk("nus register failed: %d\n", err);
        return err;
    }

    err = bt_enable(NULL);
    if(err != 0) {
        printk("bt enable failed: %d\n", err);
        return err;
    }

    start_advertising();
    return 0;
}