/*
 * OV7725 capture through the i.MX RT1062 CSI (parallel camera interface).
 *
 * The CSI receives YUYV frames on its own and writes them by DMA into two
 * frame buffers, alternating fb[0], fb[1], fb[0], ... An interrupt after each
 * frame records which buffer just finished and calls the frame callback.
 * capture_copy_latest() copies the Y bytes of the newest finished frame out.
 *
 * Register sequence follows NXP's fsl_csi driver (CSI_Reset / CSI_Init /
 * CSI_TransferStart) and the CSI chapter of the RT1060 Reference Manual.
 */
#include <imxrt.h>
#include "core_pins.h"                  /* CORE_PINn_CONFIG, attachInterruptVector() */
#include "avr/pgmspace.h"               /* DMAMEM */
#include "capture.h"

/* -------------------------------------------------------------------------
 * Frame buffers
 *
 * DMAMEM puts them in OCRAM, which the CSI can write (it cannot reach DTCM).
 * 32-byte alignment = one cache line, so cache maintenance on one buffer
 * never touches anything else. The CPU only ever reads these.
 * ---------------------------------------------------------------------- */
static DMAMEM uint8_t fb[2][FRAME_BYTES] __attribute__((aligned(32)));

/* Written by the interrupt, read by capture_copy_latest(). */
static volatile uint32_t frames_done;   /* frames completed since start   */
static volatile uint8_t  latest_fb;     /* index of the newest full buffer */

static volatile bool     running;
static capture_callback_t frame_cb;
static void              *frame_cb_ctx;

/* -------------------------------------------------------------------------
 * Pin mux
 * ---------------------------------------------------------------------- */
#define CSI_ALT 4   /* ALT4 = CSI function on all GPIO_AD_B1 pads used here */

static void mux_pins(void)
{
    /* Signal pads -> CSI. */
    CORE_PIN40_CONFIG = CSI_ALT;    /* PCLK  AD_B1_04 */
    CORE_PIN17_CONFIG = CSI_ALT;    /* VSYNC AD_B1_06 */
    CORE_PIN16_CONFIG = CSI_ALT;    /* HREF  AD_B1_07 */
    CORE_PIN22_CONFIG = CSI_ALT;    /* D9    AD_B1_08 */
    CORE_PIN23_CONFIG = CSI_ALT;    /* D8    AD_B1_09 */
    CORE_PIN20_CONFIG = CSI_ALT;    /* D7    AD_B1_10 */
    CORE_PIN21_CONFIG = CSI_ALT;    /* D6    AD_B1_11 */
    CORE_PIN38_CONFIG = CSI_ALT;    /* D5    AD_B1_12 */
    CORE_PIN39_CONFIG = CSI_ALT;    /* D4    AD_B1_13 */
    CORE_PIN26_CONFIG = CSI_ALT;    /* D3    AD_B1_14 */
    CORE_PIN27_CONFIG = CSI_ALT;    /* D2    AD_B1_15 */

    /* Plain inputs with hysteresis (Schmitt trigger): no pull, no keeper.
     * Hysteresis matters most on PCLK, where a noisy edge = a shifted line. */
    const uint32_t pad = IOMUXC_PAD_HYS;
    CORE_PIN40_PADCONFIG = pad;
    CORE_PIN17_PADCONFIG = pad;
    CORE_PIN16_PADCONFIG = pad;
    CORE_PIN22_PADCONFIG = pad;
    CORE_PIN23_PADCONFIG = pad;
    CORE_PIN20_PADCONFIG = pad;
    CORE_PIN21_PADCONFIG = pad;
    CORE_PIN38_PADCONFIG = pad;
    CORE_PIN39_PADCONFIG = pad;
    CORE_PIN26_PADCONFIG = pad;
    CORE_PIN27_PADCONFIG = pad;

    /* Input select ("daisy"): which pad feeds each CSI input.
     * Values from NXP's RT1062 pin table (fsl_iomuxc.h). */
    IOMUXC_CSI_PIXCLK_SELECT_INPUT = 0;     /* AD_B1_04 */
    IOMUXC_CSI_VSYNC_SELECT_INPUT  = 1;     /* AD_B1_06 */
    IOMUXC_CSI_HSYNC_SELECT_INPUT  = 1;     /* AD_B1_07 */
    IOMUXC_CSI_DATA02_SELECT_INPUT = 0;     /* AD_B1_15 */
    IOMUXC_CSI_DATA03_SELECT_INPUT = 0;     /* AD_B1_14 */
    IOMUXC_CSI_DATA04_SELECT_INPUT = 0;     /* AD_B1_13 */
    IOMUXC_CSI_DATA05_SELECT_INPUT = 0;     /* AD_B1_12 */
    IOMUXC_CSI_DATA06_SELECT_INPUT = 0;     /* AD_B1_11 */
    IOMUXC_CSI_DATA07_SELECT_INPUT = 0;     /* AD_B1_10 */
    IOMUXC_CSI_DATA08_SELECT_INPUT = 0;     /* AD_B1_09 */
    IOMUXC_CSI_DATA09_SELECT_INPUT = 0;     /* AD_B1_08 */
}

/* -------------------------------------------------------------------------
 * Low-level CSI helpers (the "self-clearing bit, wait for it" operations)
 * ---------------------------------------------------------------------- */

/* Stop receiving: disable the CSI and its RX FIFO DMA requests. */
static void csi_disable(void)
{
    CSI_CSICR18 &= ~CSI_CSICR18_CSI_ENABLE;
    CSI_CSICR3  &= ~CSI_CSICR3_DMA_REQ_EN_RFF;
}

/* Restart the RX DMA: the next frame goes to FB1 again. */
static void csi_reflash_rx_dma(void)
{
    CSI_CSICR3 |= CSI_CSICR3_DMA_REFLASH_RFF;
    while (CSI_CSICR3 & CSI_CSICR3_DMA_REFLASH_RFF) {}
}

/* Empty both FIFOs. Only possible while FCC = 0. */
static void csi_clear_fifos(void)
{
    const uint32_t cr1 = CSI_CSICR1;
    const uint32_t clr = CSI_CSICR1_CLR_RXFIFO | CSI_CSICR1_CLR_STATFIFO;

    CSI_CSICR1 = cr1 & ~CSI_CSICR1_FCC;
    CSI_CSICR1 = (cr1 & ~CSI_CSICR1_FCC) | clr;
    while (CSI_CSICR1 & clr) {}
    CSI_CSICR1 = cr1;
}

/* Back to a known state (NXP CSI_Reset). */
static void csi_reset(void)
{
    csi_disable();

    CSI_CSICR3 = 0;
    CSI_CSICR3 |= CSI_CSICR3_FRMCNT_RST;
    while (CSI_CSICR3 & CSI_CSICR3_FRMCNT_RST) {}

    csi_clear_fifos();

    CSI_CSICR3 |= CSI_CSICR3_DMA_REFLASH_RFF | CSI_CSICR3_DMA_REFLASH_SFF;
    while (CSI_CSICR3 & (CSI_CSICR3_DMA_REFLASH_RFF | CSI_CSICR3_DMA_REFLASH_SFF)) {}

    CSI_CSISR = CSI_CSISR;                  /* status flags are write-1-to-clear */

    CSI_CSICR1      = CSI_CSICR1_HSYNC_POL | CSI_CSICR1_EXT_VSYNC;
    CSI_CSICR2      = 0;
    CSI_CSICR3      = 0;
    CSI_CSICR18     = CSI_CSICR18_AHB_HPROT(0x0D);
    CSI_CSIFBUF_PARA = 0;
    CSI_CSIIMAG_PARA = 0;
}

/* -------------------------------------------------------------------------
 * Interrupt: one per finished frame
 * ---------------------------------------------------------------------- */
static void csi_isr(void)
{
    const uint32_t sr = CSI_CSISR;
    CSI_CSISR = sr;                         /* clear everything we saw */

    const bool fb1 = sr & CSI_CSISR_DMA_TSF_DONE_FB1;
    const bool fb2 = sr & CSI_CSISR_DMA_TSF_DONE_FB2;

    if (fb1 != fb2) {                       /* both set = ambiguous, skip */
        latest_fb = fb1 ? 0 : 1;
        frames_done++;
        if (frame_cb != NULL) frame_cb(frame_cb_ctx);
    }

    /* Make sure the flag clear has reached the CSI before returning,
     * otherwise the interrupt fires a second time. */
    asm volatile("dsb");
}

/* -------------------------------------------------------------------------
 * API
 * ---------------------------------------------------------------------- */
void capture_init(void)
{
    CCM_CCGR2 |= CCM_CCGR2_CSI(CCM_CCGR_ON);

    mux_pins();
    csi_reset();

    /* Gated clock mode: data is valid while HREF (HSYNC) is high.
     * HREF active high, data latched on the PCLK rising edge,
     * VSYNC used as the external frame sync (active high = default SOF_POL). */
    CSI_CSICR1 = CSI_CSICR1_GCLK_MODE | CSI_CSICR1_HSYNC_POL | CSI_CSICR1_REDGE |
                 CSI_CSICR1_FCC | CSI_CSICR1_EXT_VSYNC;

    /* Width is counted in bus cycles: 320 px * 2 bytes on an 8-bit bus. */
    CSI_CSIIMAG_PARA = CSI_CSIIMAG_PARA_IMAGE_WIDTH(BYTES_PER_LINE) |
                       CSI_CSIIMAG_PARA_IMAGE_HEIGHT(FRAME_HEIGHT);
    CSI_CSIFBUF_PARA = 0;                   /* lines packed, no stride padding */

    CSI_CSICR3 |= CSI_CSICR3_ECC_AUTO_EN;

    /* 640 bytes/line is a multiple of 128: use 16 x 8-byte DMA bursts
     * with the matching RX FIFO level. */
    CSI_CSICR2 = CSI_CSICR2_DMA_BURST_TYPE_RFF(3);
    CSI_CSICR3 = (CSI_CSICR3 & ~CSI_CSICR3_RxFF_LEVEL(7)) | CSI_CSICR3_RxFF_LEVEL(2);

    csi_reflash_rx_dma();

    attachInterruptVector(IRQ_CSI, csi_isr);
    NVIC_SET_PRIORITY(IRQ_CSI, CAPTURE_IRQ_PRIORITY);
    NVIC_ENABLE_IRQ(IRQ_CSI);

    running = false;
}

void capture_start(void)
{
    capture_stop();

    frames_done = 0;
    latest_fb   = 0;

    /* Switch buffers at the first data of each frame, so a broken frame
     * is recovered at the next one. */
    CSI_CSICR18 = (CSI_CSICR18 & ~CSI_CSICR18_MASK_OPTION(3)) | CSI_CSICR18_MASK_OPTION(0) |
                  CSI_CSICR18_BASEADDR_SWITCH_SEL | CSI_CSICR18_BASEADDR_SWITCH_EN;

    CSI_CSIDMASA_FB1 = (uint32_t)fb[0];
    CSI_CSIDMASA_FB2 = (uint32_t)fb[1];

    csi_clear_fifos();
    csi_reflash_rx_dma();
    CSI_CSISR = CSI_CSISR;

    CSI_CSICR1 |= CSI_CSICR1_FB1_DMA_DONE_INTEN | CSI_CSICR1_FB2_DMA_DONE_INTEN;
    CSI_CSICR3 |= CSI_CSICR3_DMA_REQ_EN_RFF;
    CSI_CSICR18 |= CSI_CSICR18_CSI_ENABLE;

    running = true;
}

void capture_stop(void)
{
    csi_disable();
    CSI_CSICR1 &= ~(CSI_CSICR1_FB1_DMA_DONE_INTEN | CSI_CSICR1_FB2_DMA_DONE_INTEN);
    running = false;
}

void capture_set_frame_callback(capture_callback_t cb, void *ctx)
{
    __disable_irq();                        /* the pair must change together */
    frame_cb     = cb;
    frame_cb_ctx = ctx;
    __enable_irq();
}

uint32_t capture_copy_latest(uint8_t *y, size_t len)
{
    if (y == NULL || len < Y_FRAME_BYTES || !running) return 0;

    /* A copy takes well under a frame time, so a retry or two always wins. */
    for (int attempt = 0; attempt < 3; attempt++) {
        /* Read the counter and the buffer index together. */
        __disable_irq();
        const uint32_t n   = frames_done;
        const uint8_t  idx = latest_fb;
        __enable_irq();
        if (n == 0) return 0;

        const uint8_t *src = fb[idx];

        /* The CSI wrote this buffer behind the cache's back: drop any
         * stale cached copy so the reads below come from memory. */
        arm_dcache_delete((void *)src, FRAME_BYTES);

        /* Y U Y V ...: pixel i's Y is byte 2*i. */
        for (size_t i = 0; i < Y_FRAME_BYTES; i++) {
            y[i] = src[2 * i];
        }

        /* Buffer idx is rewritten from frame n + 2, which starts right after
         * frame n + 1 completes. If another frame finished while copying,
         * the copy may be torn: try again with the newer one. */
        if (frames_done == n) return n;
    }
    return 0;
}

uint32_t capture_frame_count(void)
{
    return frames_done;
}
