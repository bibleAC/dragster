#include "arduino_freertos.h"

#include "app.h"
#include "ov7725.h"
#include "ov7725_regs.h"
#include "sccb.h"

QueueHandle_t free_q;
QueueHandle_t log_q;
TaskHandle_t vision_task_handle;
EventGroupHandle_t run_events;

static DMAMEM log_buf_t pool[LOG_POOL] __attribute__((aligned(32)));

static StaticQueue_t free_q_buf, log_q_buf;
static StaticEventGroup_t run_events_buf;
static uint8_t free_q_storage[LOG_POOL * sizeof(log_buf_t *)];
static uint8_t log_q_storage[LOG_QUEUE_LEN * sizeof(log_msg_t)];

#define VISION_STACK 4096
#define LOG_STACK 2048
#define USB_STACK 1024
#define RADIO_STACK 1024
static StaticTask_t vision_tcb, log_tcb, usb_tcb, radio_tcb;
static StackType_t vision_stack[VISION_STACK];
static StackType_t log_stack[LOG_STACK];
static StackType_t usb_stack[USB_STACK];
static StackType_t radio_stack[RADIO_STACK];

sccb_dev_t camera_sccb;

static void fail(const char *why) {
    pinMode(STATUS_LED_PIN, PIN_OUT);
    for(;;) {
        Serial.printf("boot failed: %s\n", why);
        for(int i = 0; i < 10; i++) {
            digitalWriteFast(STATUS_LED_PIN, i & 1);
            delay(100);
        }
    }
}

static void camera_init(void) {
    analogWriteFrequency(XCLK_PIN, 25000000);
    analogWrite(XCLK_PIN, 128);
    delay(10);

    const sccb_err_t sccb_ret = sccb_init(
        &camera_sccb,
        &Wire2,
        OV7725_SCCB_ADDR,
        100000
    );
    if(sccb_ret != SCCB_OK) fail(sccb_strerror(sccb_ret));

    char why[96];
    if(ov7725_init(&camera_sccb, why, sizeof why) != OV7725_OK)
        fail(why);

    capture_init();
}

// Checks that uart is working on the teensy side
static void uart_loopback_test(void) {
    static uint8_t buf[1024];
    Serial1.addMemoryForRead(buf, sizeof(buf));
    Serial1.begin(115200);

    // Clear Buffer
    while(Serial1.available() > 0)
        Serial1.read();

    // Send 0 - 256 to Serial
    for(int i = 0; i <= 255; i++) {
        Serial1.write((char) i);
    }

    // Check all got received
    int got = 0, wrong = 0;
    const uint32_t t0 = millis();

    while(got < 256 && millis() - t0 < 100) {
        if(Serial1.available() > 0) {
            if(Serial1.read() != got) wrong++;
            got++;
        }
    }

    // Check all got received
    Serial.printf("Got: %d/256 | Wrong: %d/256\n", got, wrong);
    Serial.flush();
}
//

void setup(void) {
    Serial.begin(0);
    const uint32_t t0 = millis();
    while(!Serial.dtr() && millis() - t0 < 1500) {}
    if(CrashReport) Serial.print(CrashReport);

    // camera_init();
    const bool have_sd = log_init();
    Serial.printf(
        "camera ok, SD %s\n",
        have_sd ? "ok" : "missing (no logging)"
    );

    run_events = xEventGroupCreateStatic(&run_events_buf);
    free_q = xQueueCreateStatic(
        LOG_POOL,
        sizeof(log_buf_t *),
        free_q_storage,
        &free_q_buf
    );
    log_q = xQueueCreateStatic(
        LOG_QUEUE_LEN,
        sizeof(log_msg_t),
        log_q_storage,
        &log_q_buf
    );
    for(int i = 0; i < LOG_POOL; i++) {
        log_buf_t *b = &pool[i];
        xQueueSend(free_q, &b, 0);
    }

    vision_task_handle = xTaskCreateStatic(
        vision_task,
        "vision",
        VISION_STACK,
        NULL,
        4,
        vision_stack,
        &vision_tcb
    );
    xTaskCreateStatic(
        log_task,
        "log",
        LOG_STACK,
        NULL,
        2,
        log_stack,
        &log_tcb
    );
    xTaskCreateStatic(
        usb_task,
        "usb",
        USB_STACK,
        NULL,
        1,
        usb_stack,
        &usb_tcb
    );
    xTaskCreateStatic(
        radio_task,
        "Radio",
        RADIO_STACK,
        NULL,
        1,
        radio_stack,
        &radio_tcb
    );

    Serial.printf(
        "FreeRTOS %s, starting tasks\n",
        tskKERNEL_VERSION_NUMBER
    );
    Serial.flush();

    // Serial1 - Loopback test
    uart_loopback_test();

    vTaskStartScheduler(); /* does not return */
}

void loop(void) {}
