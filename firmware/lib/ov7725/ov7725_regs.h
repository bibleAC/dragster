/*
 * OV7725 register map.
 *
 * Addresses and bit fields from the OV7725 datasheet register table,
 * cross-checked against the OpenMV (drivers/sensors/ov7725.h) and Linux
 * (drivers/media/i2c/ov772x.c) drivers. Where those sources disagree, it is
 * marked "VERIFY" and should be checked on hardware.
 *
 * Naming:
 *   OV7725_REG_<NAME>          register address
 *   OV7725_<REG>_<FIELD>       single-bit flag
 *   OV7725_<REG>_<FIELD>_MASK  multi-bit field mask, with values next to it
 *
 * Everything is prefixed because short names like RED, GAIN or HREF clash
 * easily with other headers (Arduino core, pin names, ...).
 *
 * Bits not listed here are reserved: always change registers with
 * read-modify-write (sccb_update_bits) so their reset values are preserved.
 */
#ifndef OV7725_REGS_H
#define OV7725_REGS_H

/* -------------------------------------------------------------------------
 * Bus address and identification
 * ---------------------------------------------------------------------- */

#define OV7725_SCCB_ADDR        0x21    /* 7-bit address (0x42 write / 0x43 read) */

#define OV7725_PID_VAL          0x77
#define OV7725_VER_VAL          0x21
#define OV7725_MIDH_VAL         0x7F
#define OV7725_MIDL_VAL         0xA2

/* -------------------------------------------------------------------------
 * Register addresses
 * ---------------------------------------------------------------------- */

enum {
    OV7725_REG_GAIN       = 0x00, /* AGC gain                                   */
    OV7725_REG_BLUE       = 0x01, /* AWB blue channel gain                      */
    OV7725_REG_RED        = 0x02, /* AWB red channel gain                       */
    OV7725_REG_GREEN      = 0x03, /* AWB green channel gain                     */
    OV7725_REG_BAVG       = 0x05, /* U/B average level                          */
    OV7725_REG_GAVG       = 0x06, /* Y/Gb average level                         */
    OV7725_REG_RAVG       = 0x07, /* V/R average level                          */
    OV7725_REG_AECH       = 0x08, /* Exposure value, MSBs (AEC[15:8])           */
    OV7725_REG_COM2       = 0x09, /* Common control 2                           */
    OV7725_REG_PID        = 0x0A, /* Product ID MSB (0x77)                      */
    OV7725_REG_VER        = 0x0B, /* Product ID LSB (0x21)                      */
    OV7725_REG_COM3       = 0x0C, /* Common control 3                           */
    OV7725_REG_COM4       = 0x0D, /* Common control 4 (PLL, AEC window)         */
    OV7725_REG_COM5       = 0x0E, /* Common control 5 (auto frame rate)         */
    OV7725_REG_COM6       = 0x0F, /* Common control 6                           */
    OV7725_REG_AEC        = 0x10, /* Exposure value, LSBs (AEC[7:0])            */
    OV7725_REG_CLKRC      = 0x11, /* Internal clock pre-scaler                  */
    OV7725_REG_COM7       = 0x12, /* Common control 7 (reset, size, format)     */
    OV7725_REG_COM8       = 0x13, /* Common control 8 (AGC/AEC/AWB enables)     */
    OV7725_REG_COM9       = 0x14, /* Common control 9 (gain ceiling)            */
    OV7725_REG_COM10      = 0x15, /* Common control 10 (sync/clock polarity)    */
    OV7725_REG_REG16      = 0x16, /* Register 16                                */
    OV7725_REG_HSTART     = 0x17, /* Horizontal window start, 8 MSBs            */
    OV7725_REG_HSIZE      = 0x18, /* Horizontal sensor size, 8 MSBs             */
    OV7725_REG_VSTART     = 0x19, /* Vertical window start, 8 MSBs              */
    OV7725_REG_VSIZE      = 0x1A, /* Vertical sensor size, 8 MSBs               */
    OV7725_REG_PSHFT      = 0x1B, /* Pixel delay select                         */
    OV7725_REG_MIDH       = 0x1C, /* Manufacturer ID high (0x7F)                */
    OV7725_REG_MIDL       = 0x1D, /* Manufacturer ID low (0xA2)                 */
    OV7725_REG_LAEC       = 0x1F, /* Fine AEC (exposure below one row)          */
    OV7725_REG_COM11      = 0x20, /* Common control 11 (single frame)           */
    OV7725_REG_BDBASE     = 0x22, /* Banding filter minimum AEC value           */
    OV7725_REG_BDSTEP     = 0x23, /* Banding filter maximum step                */
    OV7725_REG_AEW        = 0x24, /* AGC/AEC stable region, upper limit         */
    OV7725_REG_AEB        = 0x25, /* AGC/AEC stable region, lower limit         */
    OV7725_REG_VPT        = 0x26, /* AGC/AEC fast mode region                   */
    OV7725_REG_REG28      = 0x28, /* Dummy row count selection                  */
    OV7725_REG_HOUTSIZE   = 0x29, /* Horizontal output size, 8 MSBs             */
    OV7725_REG_EXHCH      = 0x2A, /* Dummy pixels MSB + output size LSBs        */
    OV7725_REG_EXHCL      = 0x2B, /* Dummy pixels LSB                           */
    OV7725_REG_VOUTSIZE   = 0x2C, /* Vertical output size, 8 MSBs               */
    OV7725_REG_ADVFL      = 0x2D, /* Dummy rows in vertical sync, LSB           */
    OV7725_REG_ADVFH      = 0x2E, /* Dummy rows in vertical sync, MSB           */
    OV7725_REG_YAVE       = 0x2F, /* Y/G channel average                        */
    OV7725_REG_LUMHTH     = 0x30, /* Histogram AEC/AGC high threshold           */
    OV7725_REG_LUMLTH     = 0x31, /* Histogram AEC/AGC low threshold            */
    OV7725_REG_HREF       = 0x32, /* Window start/size LSBs                     */
    OV7725_REG_DM_LNL     = 0x33, /* Dummy rows, low 8 bits                     */
    OV7725_REG_DM_LNH     = 0x34, /* Dummy rows, high 8 bits                    */
    OV7725_REG_ADOFF_B    = 0x35, /* AD offset compensation, B                  */
    OV7725_REG_ADOFF_R    = 0x36, /* AD offset compensation, R                  */
    OV7725_REG_ADOFF_GB   = 0x37, /* AD offset compensation, Gb                 */
    OV7725_REG_ADOFF_GR   = 0x38, /* AD offset compensation, Gr                 */
    OV7725_REG_OFF_B      = 0x39, /* Analog offset, B                           */
    OV7725_REG_OFF_R      = 0x3A, /* Analog offset, R                           */
    OV7725_REG_OFF_GB     = 0x3B, /* Analog offset, Gb                          */
    OV7725_REG_OFF_GR     = 0x3C, /* Analog offset, Gr                          */
    OV7725_REG_COM12      = 0x3D, /* Common control 12 (DC offset)              */
    OV7725_REG_COM13      = 0x3E, /* Common control 13 (BLC)                    */
    OV7725_REG_COM14      = 0x3F, /* Common control 14                          */
    OV7725_REG_COM15      = 0x40, /* Common control 15                          */
    OV7725_REG_COM16      = 0x41, /* Common control 16                          */
    OV7725_REG_TGT_B      = 0x42, /* BLC target, B                              */
    OV7725_REG_TGT_R      = 0x43, /* BLC target, R                              */
    OV7725_REG_TGT_GB     = 0x44, /* BLC target, Gb                             */
    OV7725_REG_TGT_GR     = 0x45, /* BLC target, Gr                             */
    OV7725_REG_LC_CTR     = 0x46, /* Lens correction control                    */
    OV7725_REG_LC_XC      = 0x47, /* Lens correction centre X                   */
    OV7725_REG_LC_YC      = 0x48, /* Lens correction centre Y                   */
    OV7725_REG_LC_COEF    = 0x49, /* Lens correction coefficient                */
    OV7725_REG_LC_RADI    = 0x4A, /* Lens correction radius                     */
    OV7725_REG_LC_COEFB   = 0x4B, /* Lens correction coefficient, B             */
    OV7725_REG_LC_COEFR   = 0x4C, /* Lens correction coefficient, R             */
    OV7725_REG_FIXGAIN    = 0x4D, /* Analog fixed gain amplifier                */
    OV7725_REG_AREF0      = 0x4E, /* Sensor reference control                   */
    OV7725_REG_AREF1      = 0x4F, /* Sensor reference current control           */
    OV7725_REG_AREF2      = 0x50, /* Analog reference control                   */
    OV7725_REG_AREF3      = 0x51, /* ADC reference control                      */
    OV7725_REG_AREF4      = 0x52, /* ADC reference control                      */
    OV7725_REG_AREF5      = 0x53, /* ADC reference control                      */
    OV7725_REG_AREF6      = 0x54, /* Analog reference control                   */
    OV7725_REG_AREF7      = 0x55, /* Analog reference control                   */
    OV7725_REG_UFIX       = 0x60, /* U fixed output value                       */
    OV7725_REG_VFIX       = 0x61, /* V fixed output value                       */
    OV7725_REG_AWBB_BLK   = 0x62, /* Advanced AWB option                        */
    OV7725_REG_AWB_CTRL0  = 0x63, /* AWB control 0                              */
    OV7725_REG_DSP_CTRL1  = 0x64, /* DSP control 1                              */
    OV7725_REG_DSP_CTRL2  = 0x65, /* DSP control 2 (scaling enables)            */
    OV7725_REG_DSP_CTRL3  = 0x66, /* DSP control 3                              */
    OV7725_REG_DSP_CTRL4  = 0x67, /* DSP control 4 (output selection)           */
    OV7725_REG_AWB_BIAS   = 0x68, /* AWB BLC level clip                         */
    OV7725_REG_AWB_CTRL1  = 0x69, /* AWB control 1                              */
    OV7725_REG_AWB_CTRL2  = 0x6A, /* AWB control 2                              */
    OV7725_REG_AWB_CTRL3  = 0x6B, /* AWB control 3 (simple/advanced)            */
    OV7725_REG_AWB_CTRL4  = 0x6C, /* AWB control 4..21: tuning, see datasheet   */
    OV7725_REG_AWB_CTRL5  = 0x6D,
    OV7725_REG_AWB_CTRL6  = 0x6E,
    OV7725_REG_AWB_CTRL7  = 0x6F,
    OV7725_REG_AWB_CTRL8  = 0x70,
    OV7725_REG_AWB_CTRL9  = 0x71,
    OV7725_REG_AWB_CTRL10 = 0x72,
    OV7725_REG_AWB_CTRL11 = 0x73,
    OV7725_REG_AWB_CTRL12 = 0x74,
    OV7725_REG_AWB_CTRL13 = 0x75,
    OV7725_REG_AWB_CTRL14 = 0x76,
    OV7725_REG_AWB_CTRL15 = 0x77,
    OV7725_REG_AWB_CTRL16 = 0x78,
    OV7725_REG_AWB_CTRL17 = 0x79,
    OV7725_REG_AWB_CTRL18 = 0x7A,
    OV7725_REG_AWB_CTRL19 = 0x7B,
    OV7725_REG_AWB_CTRL20 = 0x7C,
    OV7725_REG_AWB_CTRL21 = 0x7D,
    OV7725_REG_GAM1       = 0x7E, /* Gamma curve points 1..15                   */
    OV7725_REG_GAM2       = 0x7F,
    OV7725_REG_GAM3       = 0x80,
    OV7725_REG_GAM4       = 0x81,
    OV7725_REG_GAM5       = 0x82,
    OV7725_REG_GAM6       = 0x83,
    OV7725_REG_GAM7       = 0x84,
    OV7725_REG_GAM8       = 0x85,
    OV7725_REG_GAM9       = 0x86,
    OV7725_REG_GAM10      = 0x87,
    OV7725_REG_GAM11      = 0x88,
    OV7725_REG_GAM12      = 0x89,
    OV7725_REG_GAM13      = 0x8A,
    OV7725_REG_GAM14      = 0x8B,
    OV7725_REG_GAM15      = 0x8C,
    OV7725_REG_SLOP       = 0x8D, /* Gamma highest segment slope                */
    OV7725_REG_DNSTH      = 0x8E, /* De-noise threshold                         */
    OV7725_REG_EDGE0      = 0x8F, /* Edge enhancement strength (manual)         */
    OV7725_REG_EDGE1      = 0x90, /* Edge enhancement threshold (manual)        */
    OV7725_REG_DNSOFF     = 0x91, /* Auto de-noise threshold                    */
    OV7725_REG_EDGE2      = 0x92, /* Edge strength upper limit (auto)           */
    OV7725_REG_EDGE3      = 0x93, /* Edge strength lower limit (auto)           */
    OV7725_REG_MTX1       = 0x94, /* Colour matrix coefficients 1..6            */
    OV7725_REG_MTX2       = 0x95,
    OV7725_REG_MTX3       = 0x96,
    OV7725_REG_MTX4       = 0x97,
    OV7725_REG_MTX5       = 0x98,
    OV7725_REG_MTX6       = 0x99,
    OV7725_REG_MTX_CTRL   = 0x9A, /* Colour matrix control                      */
    OV7725_REG_BRIGHT     = 0x9B, /* Brightness                                 */
    OV7725_REG_CNTRST     = 0x9C, /* Contrast gain                              */
    OV7725_REG_CNTRST_CTR = 0x9D, /* Contrast centre                            */
    OV7725_REG_UVADJ0     = 0x9E, /* Auto UV adjust 0                           */
    OV7725_REG_UVADJ1     = 0x9F, /* Auto UV adjust 1                           */
    OV7725_REG_SCAL0      = 0xA0, /* DCW ratio control                          */
    OV7725_REG_SCAL1      = 0xA1, /* Horizontal zoom out                        */
    OV7725_REG_SCAL2      = 0xA2, /* Vertical zoom out                          */
    OV7725_REG_FIFODLYM   = 0xA3, /* FIFO manual mode delay                     */
    OV7725_REG_FIFODLYA   = 0xA4, /* FIFO auto mode delay                       */
    OV7725_REG_SDE        = 0xA6, /* Special digital effects                    */
    OV7725_REG_USAT       = 0xA7, /* U saturation gain                          */
    OV7725_REG_VSAT       = 0xA8, /* V saturation gain                          */
    OV7725_REG_HUECOS     = 0xA9, /* Hue cosine x 0x80                          */
    OV7725_REG_HUESIN     = 0xAA, /* Hue sine x 0x80                            */
    OV7725_REG_SIGN       = 0xAB, /* Sign bits for hue and brightness           */
    OV7725_REG_DSPAUTO    = 0xAC, /* DSP auto function enables                  */
};

/* -------------------------------------------------------------------------
 * COM2 (0x09)
 * ---------------------------------------------------------------------- */
#define OV7725_COM2_SOFT_SLEEP          0x10
#define OV7725_COM2_DRIVE_MASK          0x03    /* output drive strength */
#define OV7725_COM2_DRIVE_1X            0x00
#define OV7725_COM2_DRIVE_2X            0x01
#define OV7725_COM2_DRIVE_3X            0x02
#define OV7725_COM2_DRIVE_4X            0x03

/* -------------------------------------------------------------------------
 * COM3 (0x0C)
 * ---------------------------------------------------------------------- */
#define OV7725_COM3_VFLIP               0x80
#define OV7725_COM3_MIRROR              0x40
#define OV7725_COM3_SWAP_BR             0x20    /* RGB modes: swap B/R order        */
#define OV7725_COM3_SWAP_YUV            0x10    /* YUV mode: YUYV <-> UYVY order    */
#define OV7725_COM3_SWAP_MSB_LSB        0x08    /* swap output byte order           */
#define OV7725_COM3_NO_TRISTATE_CLK     0x04    /* power-down: 0 = PCLK tri-stated  */
#define OV7725_COM3_NO_TRISTATE_DATA    0x02    /* power-down: 0 = data tri-stated  */
#define OV7725_COM3_COLOR_BAR           0x01    /* sensor colour bar test pattern   */

/* -------------------------------------------------------------------------
 * COM4 (0x0D)  -- bit 0 is reserved and set at reset: use update_bits
 * ---------------------------------------------------------------------- */
#define OV7725_COM4_PLL_MASK            0xC0    /* PLL multiplier for XCLK */
#define OV7725_COM4_PLL_BYPASS          0x00
#define OV7725_COM4_PLL_4X              0x40
#define OV7725_COM4_PLL_6X              0x80
#define OV7725_COM4_PLL_8X              0xC0
#define OV7725_COM4_AEC_WIN_MASK        0x30    /* window used for AEC */
#define OV7725_COM4_AEC_WIN_FULL        0x00
#define OV7725_COM4_AEC_WIN_1_2         0x10
#define OV7725_COM4_AEC_WIN_1_4         0x20
#define OV7725_COM4_AEC_WIN_LOW_2_3     0x30

/* -------------------------------------------------------------------------
 * COM5 (0x0E)
 * ---------------------------------------------------------------------- */
#define OV7725_COM5_AFR_EN              0x80    /* auto frame rate (night mode) */
#define OV7725_COM5_AFR_FAST            0x40
#define OV7725_COM5_AFR_MAX_MASK        0x30    /* max frame rate reduction */
#define OV7725_COM5_AFR_MAX_NONE        0x00
#define OV7725_COM5_AFR_MAX_1_2         0x10
#define OV7725_COM5_AFR_MAX_1_4         0x20
#define OV7725_COM5_AFR_MAX_1_8         0x30
#define OV7725_COM5_AFR_GAIN_MASK       0x0C    /* insert frames when AGC reaches */
#define OV7725_COM5_AFR_GAIN_2X         0x00
#define OV7725_COM5_AFR_GAIN_4X         0x04
#define OV7725_COM5_AFR_GAIN_8X         0x08
#define OV7725_COM5_AFR_GAIN_16X        0x0C
#define OV7725_COM5_AEC_NO_LIMIT        0x01

/* -------------------------------------------------------------------------
 * COM6 (0x0F)
 * ---------------------------------------------------------------------- */
#define OV7725_COM6_AUTO_WINDOW         0x01    /* auto window when format changes */

/* -------------------------------------------------------------------------
 * CLKRC (0x11)
 *   internal clock = XCLK * PLL / ((PRESCALE + 1) * 2)     (datasheet)
 *   or XCLK * PLL when DIRECT is set.
 * VERIFY: the Linux driver computes XCLK * PLL / (PRESCALE + 1), without the
 * factor 2, and sets bit 7 instead of bit 6. Measure PCLK once to confirm.
 * ---------------------------------------------------------------------- */
#define OV7725_CLKRC_DIRECT             0x40    /* use XCLK directly, no prescaler */
#define OV7725_CLKRC_PRESCALE_MASK      0x3F

/* -------------------------------------------------------------------------
 * COM7 (0x12)
 * ---------------------------------------------------------------------- */
#define OV7725_COM7_RESET               0x80    /* reset all registers, self-clearing */
#define OV7725_COM7_RES_MASK            0x40
#define OV7725_COM7_RES_VGA             0x00    /* 640 x 480 */
#define OV7725_COM7_RES_QVGA            0x40    /* 320 x 240 */
#define OV7725_COM7_BT656               0x20
#define OV7725_COM7_SENSOR_RAW          0x10
#define OV7725_COM7_RGB_MASK            0x0C    /* RGB sub-format, when OFMT = RGB */
#define OV7725_COM7_RGB_GBR422          0x00
#define OV7725_COM7_RGB_565             0x04
#define OV7725_COM7_RGB_555             0x08
#define OV7725_COM7_RGB_444             0x0C
#define OV7725_COM7_OFMT_MASK           0x03    /* output format */
#define OV7725_COM7_OFMT_YUV            0x00
#define OV7725_COM7_OFMT_PROC_BAYER     0x01
#define OV7725_COM7_OFMT_RGB            0x02
#define OV7725_COM7_OFMT_RAW_BAYER      0x03

/* -------------------------------------------------------------------------
 * COM8 (0x13)
 * ---------------------------------------------------------------------- */
#define OV7725_COM8_FAST_AGC_AEC        0x80
#define OV7725_COM8_AEC_STEP_UNLIMITED  0x40
#define OV7725_COM8_BANDING_FILTER      0x20
#define OV7725_COM8_AEC_BELOW_BANDING   0x10
#define OV7725_COM8_FINE_AEC            0x08
#define OV7725_COM8_AGC_EN              0x04
#define OV7725_COM8_AWB_EN              0x02
#define OV7725_COM8_AEC_EN              0x01

/* -------------------------------------------------------------------------
 * COM9 (0x14)
 * ---------------------------------------------------------------------- */
#define OV7725_COM9_HISTOGRAM_AEC       0x80    /* 1 = histogram, 0 = average based */
#define OV7725_COM9_GAIN_CEIL_MASK      0x70    /* automatic gain ceiling */
#define OV7725_COM9_GAIN_CEIL_2X        0x00
#define OV7725_COM9_GAIN_CEIL_4X        0x10
#define OV7725_COM9_GAIN_CEIL_8X        0x20
#define OV7725_COM9_GAIN_CEIL_16X       0x30
#define OV7725_COM9_GAIN_CEIL_32X       0x40
#define OV7725_COM9_GAIN_CEIL_64X       0x50
#define OV7725_COM9_GAIN_CEIL_128X      0x60
#define OV7725_COM9_DROP_VSYNC          0x04    /* drop VSYNC of corrupt frames */
#define OV7725_COM9_DROP_HREF           0x02    /* drop HREF of corrupt frames  */

/* -------------------------------------------------------------------------
 * COM10 (0x15) -- output signal options, important for FlexIO capture
 * ---------------------------------------------------------------------- */
#define OV7725_COM10_NEGATIVE           0x80    /* invert output data                    */
#define OV7725_COM10_HSYNC              0x40    /* HREF pin outputs HSYNC instead        */
#define OV7725_COM10_PCLK_GATED         0x20    /* PCLK stops during horizontal blanking */
#define OV7725_COM10_PCLK_INVERT        0x10
#define OV7725_COM10_HREF_INVERT        0x08
#define OV7725_COM10_VSYNC_ON_RISING    0x04    /* VSYNC changes on PCLK rising edge     */
#define OV7725_COM10_VSYNC_INVERT       0x02    /* VSYNC active low                      */
#define OV7725_COM10_DATA_RANGE         0x01    /* VERIFY: full range 00-FF vs 10-F0;
                                                   sources disagree on the polarity     */

/* -------------------------------------------------------------------------
 * Window geometry
 *
 * Sensor window (input):  HSTART/HSIZE count in units of 4 pixels in their 8
 *   MSBs, VSTART/VSIZE in units of 2 rows; the LSBs live in HREF (0x32).
 * Output size: HOUTSIZE (width >> 2) and VOUTSIZE (height >> 1); the LSBs
 *   live in EXHCH (0x2A).
 * ---------------------------------------------------------------------- */
/* HREF (0x32) */
#define OV7725_HREF_VSTART_LSB_SHIFT    6       /* 1 bit  */
#define OV7725_HREF_HSTART_LSB_SHIFT    4       /* 2 bits */
#define OV7725_HREF_VSIZE_LSB_SHIFT     2       /* 1 bit  */
#define OV7725_HREF_HSIZE_LSB_SHIFT     0       /* 2 bits */

/* EXHCH (0x2A) */
#define OV7725_EXHCH_DUMMY_MSB_MASK     0xF0    /* dummy pixel count, 4 MSBs */
#define OV7725_EXHCH_VOUT_LSB_SHIFT     2       /* 1 bit  */
#define OV7725_EXHCH_HOUT_LSB_SHIFT     0       /* 2 bits */

/* -------------------------------------------------------------------------
 * COM11 (0x20)
 * ---------------------------------------------------------------------- */
#define OV7725_COM11_SINGLE_FRAME       0x02
#define OV7725_COM11_SINGLE_TRIGGER     0x01

/* -------------------------------------------------------------------------
 * DSP_CTRL1 (0x64)
 * ---------------------------------------------------------------------- */
#define OV7725_DSP1_FIFO_EN             0x80
#define OV7725_DSP1_UV_ADJ_EN           0x40
#define OV7725_DSP1_YUV444_TO_422       0x20    /* VERIFY: OpenMV names this bit "SDE enable" */
#define OV7725_DSP1_COLOR_MATRIX_EN     0x10
#define OV7725_DSP1_INTERPOLATION_EN    0x08
#define OV7725_DSP1_GAMMA_EN            0x04
#define OV7725_DSP1_BLACK_DEFECT_EN     0x02
#define OV7725_DSP1_WHITE_DEFECT_EN     0x01

/* -------------------------------------------------------------------------
 * DSP_CTRL2 (0x65)
 * ---------------------------------------------------------------------- */
#define OV7725_DSP2_VDCW_EN             0x08    /* vertical down-sampling   */
#define OV7725_DSP2_HDCW_EN             0x04    /* horizontal down-sampling */
#define OV7725_DSP2_VZOOM_EN            0x02    /* vertical zoom out        */
#define OV7725_DSP2_HZOOM_EN            0x01    /* horizontal zoom out      */

/* -------------------------------------------------------------------------
 * DSP_CTRL3 (0x66)
 * ---------------------------------------------------------------------- */
#define OV7725_DSP3_UV_SWAP             0x80    /* UV output order */
#define OV7725_DSP3_COLOR_BAR           0x20    /* DSP colour bar test pattern */
#define OV7725_DSP3_FIFO_PWDN           0x08
#define OV7725_DSP3_SCALE1_PWDN         0x04
#define OV7725_DSP3_SCALE2_PWDN         0x02
#define OV7725_DSP3_INTERP_PWDN         0x01

/* -------------------------------------------------------------------------
 * DSP_CTRL4 (0x67)
 * ---------------------------------------------------------------------- */
#define OV7725_DSP4_OUT_MASK            0x03
#define OV7725_DSP4_OUT_YUV_RGB         0x00
#define OV7725_DSP4_OUT_RAW8            0x02
#define OV7725_DSP4_OUT_RAW10           0x03

/* -------------------------------------------------------------------------
 * AWB_CTRL3 (0x6B)
 * ---------------------------------------------------------------------- */
#define OV7725_AWB3_ADVANCED            0x80    /* 0 = simple AWB */

/* -------------------------------------------------------------------------
 * SDE (0xA6) -- special digital effects
 * GRAYSCALE forces U = V = 0x80 but the output stays YUYV (2 bytes/pixel):
 * the OV7725 has no Y-only output mode.
 * ---------------------------------------------------------------------- */
#define OV7725_SDE_NEGATIVE             0x40
#define OV7725_SDE_GRAYSCALE            0x20
#define OV7725_SDE_V_FIXED              0x10    /* V = VFIX */
#define OV7725_SDE_U_FIXED              0x08    /* U = UFIX */
#define OV7725_SDE_CONTRAST_BRIGHT      0x04
#define OV7725_SDE_SATURATION           0x02
#define OV7725_SDE_HUE                  0x01

/* -------------------------------------------------------------------------
 * DSPAUTO (0xAC)
 * ---------------------------------------------------------------------- */
#define OV7725_DSPAUTO_AWB              0x80
#define OV7725_DSPAUTO_DENOISE          0x40
#define OV7725_DSPAUTO_EDGE             0x20
#define OV7725_DSPAUTO_UV               0x10
#define OV7725_DSPAUTO_SCAL0            0x08
#define OV7725_DSPAUTO_SCAL1_2          0x04

#endif /* OV7725_REGS_H */
