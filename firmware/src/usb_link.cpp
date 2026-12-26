#include "app.h"
#include "arduino_freertos.h"
#include "ov7725_regs.h"

#define CMD_BYTE_TIMEOUT_MS 50 

static void put_u16(uint16_t v) {
    Serial.write((uint8_t) v);
    Serial.write((uint8_t) (v >> 8));
}

static void put_u32(uint32_t v) {
    put_u16((uint16_t) v);
    put_u16((uint16_t) (v >> 16));
}

static void send_frame(const uint8_t *y, uint16_t w, uint16_t h) {
    const uint32_t len = (uint32_t) w * h;
    Serial.write("FRM1", 4);
    put_u16(w);
    put_u16(h);
    put_u32(len);
    Serial.write(y, len);
    Serial.flush();
}

/* The registers the viewer may write. */
static bool reg_writable(uint8_t reg) {
    switch(reg) {
        case OV7725_REG_GAIN:
        case OV7725_REG_AECH:
        case OV7725_REG_AEC:
        case OV7725_REG_COM8:
        case OV7725_REG_COM9:
        case OV7725_REG_AEW:
        case OV7725_REG_AEB:
        case OV7725_REG_VPT:
        case OV7725_REG_BRIGHT:
        case OV7725_REG_CNTRST:
        case OV7725_REG_SDE:
        case OV7725_REG_SIGN:
        case OV7725_REG_COM3: /* flip / mirror; the viewer keeps its other bits as
                                 they are */
            return true;
        default:
            return false;
    }
}

/* Next byte of a command, or -1 if it doesn't come within CMD_BYTE_TIMEOUT_MS.
 */
static int read_byte(void) {
    const TickType_t t0 = xTaskGetTickCount();
    while(Serial.available() <= 0) {
        if(xTaskGetTickCount() - t0 >=
           pdMS_TO_TICKS(CMD_BYTE_TIMEOUT_MS))
            return -1;
        vTaskDelay(1);
    }
    return Serial.read();
}

static void send_reg(uint8_t reg, uint8_t val, bool ok) {
    const uint8_t rep[3] = {reg, val, (uint8_t) (ok ? 1 : 0)};
    Serial.write("REG1", 4);
    Serial.write(rep, sizeof rep);
    Serial.flush();
}

/* 'r' reg  or  'w' reg val: the command byte has been read already. */
static void reg_command(bool write) {
    const int reg = read_byte();
    const int val = write ? read_byte() : 0;
    if(reg < 0 || val < 0)
        return; /* incomplete: the viewer times out */

    bool ok = true;
    if(write)
        ok = reg_writable((uint8_t) reg) &&
            sccb_write(&camera_sccb, (uint8_t) reg, (uint8_t) val) ==
                SCCB_OK;
    uint8_t now = 0;
    if(sccb_read(&camera_sccb, (uint8_t) reg, &now) != SCCB_OK)
        ok = false;
    send_reg((uint8_t) reg, now, ok);
}

static void send_log_msg(uint8_t kind) {
    const log_msg_t msg = {
        .kind = kind,
        .row = {}
    }; /* START/STOP carry no data */
    xQueueSend(log_q, &msg, pdMS_TO_TICKS(100));
}

void usb_task(void *arg) {
    (void) arg;
    /* At boot, give the PC time to open the port before deciding. */
    const TickType_t boot = xTaskGetTickCount();
    while(!Serial.dtr() &&
          xTaskGetTickCount() - boot < pdMS_TO_TICKS(USB_SETTLE_MS))
        vTaskDelay(pdMS_TO_TICKS(20));

    bool host = Serial.dtr();
    bool seen = host;
    TickType_t seen_at = xTaskGetTickCount();
    if(!host) send_log_msg(LOG_MSG_START);

    for(;;) {
        /* Mode: switch only when the new state has held for a while. */
        const bool now = Serial.dtr();
        if(now != seen) {
            seen = now;
            seen_at = xTaskGetTickCount();
        } else if(
            now != host &&
            xTaskGetTickCount() - seen_at >=
                pdMS_TO_TICKS(USB_DEBOUNCE_MS)
        ) {
            host = now;
            send_log_msg(host ? LOG_MSG_STOP : LOG_MSG_START);
        }

        /* Requests from the viewer. */
        while(host && Serial.available() > 0) {
            const int cmd = Serial.read();
            if(cmd == 'r' || cmd == 'w') {
                reg_command(cmd == 'w');
                continue;
            }
            if(cmd != 'c') continue;
            log_buf_t *buf;
            if(xQueueReceive(free_q, &buf, pdMS_TO_TICKS(50)) !=
               pdTRUE)
                continue; /* both buffers still at the SD card: skip */
            if(capture_copy_latest(buf->pixels, sizeof buf->pixels) !=
               0)
                send_frame(buf->pixels, FRAME_WIDTH, FRAME_HEIGHT);
            xQueueSend(free_q, &buf, 0); /* back to the pool */
        }

        vTaskDelay(pdMS_TO_TICKS(2));
    }
}
