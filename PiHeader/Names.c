// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND BSD-3-Clause
//
//  Names.c
//
//  What the pins can do, and where they are on the header. The table of names is that of gpiochip_rp1.c in Raspberry Pi's utils/pinctrl, also where its
//  names look odd, so that our pinctrl prints the same. Its licence:
//
//  Copyright (c) 2023, Raspberry Pi Ltd.
//  All rights reserved.
//
//  Redistribution and use in source and binary forms, with or without
//  modification, are permitted provided that the following conditions are met:
//      * Redistributions of source code must retain the above copyright
//        notice, this list of conditions and the following disclaimer.
//      * Redistributions in binary form must reproduce the above copyright
//        notice, this list of conditions and the following disclaimer in the
//        documentation and/or other materials provided with the distribution.
//      * Neither the name of the copyright holder nor the
//        names of its contributors may be used to endorse or promote products
//        derived from this software without specific prior written permission.
//
//  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
//  ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
//  WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
//  DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY
//  DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
//  (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
//  LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
//  ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
//  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
//  SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//

#include "PiHeader.h"

static const char *const functions[kHeaderPins][9] = {
    { "SPI0_SIO3", "DPI_PCLK", "TXD1", "SDA0", NULL, "SYS_RIO00", "PROC_RIO00", "PIO0", "SPI2_CE0" },
    { "SPI0_SIO2", "DPI_DE", "RXD1", "SCL0", NULL, "SYS_RIO01", "PROC_RIO01", "PIO1", "SPI2_SIO1" },
    { "SPI0_CE3", "DPI_VSYNC", "CTS1", "SDA1", "IR_RX0", "SYS_RIO02", "PROC_RIO02", "PIO2", "SPI2_SIO0" },
    { "SPI0_CE2", "DPI_HSYNC", "RTS1", "SCL1", "IR_TX0", "SYS_RIO03", "PROC_RIO03", "PIO3", "SPI2_SCLK" },
    { "GPCLK0", "DPI_D0", "TXD2", "SDA2", "RI0", "SYS_RIO04", "PROC_RIO04", "PIO4", "SPI3_CE0" },
    { "GPCLK1", "DPI_D1", "RXD2", "SCL2", "DTR0", "SYS_RIO05", "PROC_RIO05", "PIO5", "SPI3_SIO1" },
    { "GPCLK2", "DPI_D2", "CTS2", "SDA3", "DCD0", "SYS_RIO06", "PROC_RIO06", "PIO6", "SPI3_SIO0" },
    { "SPI0_CE1", "DPI_D3", "RTS2", "SCL3", "DSR0", "SYS_RIO07", "PROC_RIO07", "PIO7", "SPI3_SCLK" },
    { "SPI0_CE0", "DPI_D4", "TXD3", "SDA0", NULL, "SYS_RIO08", "PROC_RIO08", "PIO8", "SPI4_CE0" },
    { "SPI0_MISO", "DPI_D5", "RXD3", "SCL0", NULL, "SYS_RIO09", "PROC_RIO09", "PIO9", "SPI4_SIO0" },
    { "SPI0_MOSI", "DPI_D6", "CTS3", "SDA1", NULL, "SYS_RIO010", "PROC_RIO010", "PIO10", "SPI4_SIO1" },
    { "SPI0_SCLK", "DPI_D7", "RTS3", "SCL1", NULL, "SYS_RIO011", "PROC_RIO011", "PIO11", "SPI4_SCLK" },
    { "PWM0_CHAN0", "DPI_D8", "TXD4", "SDA2", "AAUD_LEFT", "SYS_RIO012", "PROC_RIO012", "PIO12", "SPI5_CE0" },
    { "PWM0_CHAN1", "DPI_D9", "RXD4", "SCL2", "AAUD_RIGHT", "SYS_RIO013", "PROC_RIO013", "PIO13", "SPI5_SIO1" },
    { "PWM0_CHAN2", "DPI_D10", "CTS4", "SDA3", "TXD0", "SYS_RIO014", "PROC_RIO014", "PIO14", "SPI5_SIO0" },
    { "PWM0_CHAN3", "DPI_D11", "RTS4", "SCL3", "RXD0", "SYS_RIO015", "PROC_RIO015", "PIO15", "SPI5_SCLK" },
    { "SPI1_CE2", "DPI_D12", "DSI0_TE_EXT", NULL, "CTS0", "SYS_RIO016", "PROC_RIO016", "PIO16", NULL },
    { "SPI1_CE1", "DPI_D13", "DSI1_TE_EXT", NULL, "RTS0", "SYS_RIO017", "PROC_RIO017", "PIO17", NULL },
    { "SPI1_CE0", "DPI_D14", "I2S0_SCLK", "PWM0_CHAN2", "I2S1_SCLK", "SYS_RIO018", "PROC_RIO018", "PIO18", "GPCLK1" },
    { "SPI1_MISO", "DPI_D15", "I2S0_WS", "PWM0_CHAN3", "I2S1_WS", "SYS_RIO019", "PROC_RIO019", "PIO19", NULL },
    { "SPI1_MOSI", "DPI_D16", "I2S0_SDI0", "GPCLK0", "I2S1_SDI0", "SYS_RIO020", "PROC_RIO020", "PIO20", NULL },
    { "SPI1_SCLK", "DPI_D17", "I2S0_SDO0", "GPCLK1", "I2S1_SDO0", "SYS_RIO021", "PROC_RIO021", "PIO21", NULL },
    { "SD0_CLK", "DPI_D18", "I2S0_SDI1", "SDA3", "I2S1_SDI1", "SYS_RIO022", "PROC_RIO022", "PIO22", NULL },
    { "SD0_CMD", "DPI_D19", "I2S0_SDO1", "SCL3", "I2S1_SDO1", "SYS_RIO023", "PROC_RIO023", "PIO23", NULL },
    { "SD0_DAT0", "DPI_D20", "I2S0_SDI2", NULL, "I2S1_SDI2", "SYS_RIO024", "PROC_RIO024", "PIO24", "SPI2_CE1" },
    { "SD0_DAT1", "DPI_D21", "I2S0_SDO2", "MIC_CLK", "I2S1_SDO2", "SYS_RIO025", "PROC_RIO025", "PIO25", "SPI3_CE1" },
    { "SD0_DAT2", "DPI_D22", "I2S0_SDI3", "MIC_DAT0", "I2S1_SDI3", "SYS_RIO026", "PROC_RIO026", "PIO26", "SPI5_CE1" },
    { "SD0_DAT3", "DPI_D23", "I2S0_SDO3", "MIC_DAT1", "I2S1_SDO3", "SYS_RIO027", "PROC_RIO027", "PIO27", "SPI1_CE1" },
};

const char *ph_function_name(int pin, int function) {
    if (pin < 0 || pin >= kHeaderPins || function < 0 || function > 8) return NULL;
    return functions[pin][function];
}

int ph_pin_at_place(int place) {
    enum { G = PH_PLACE_GROUND, T = PH_PLACE_3V3, F = PH_PLACE_5V };
    static const signed char pins[PH_PLACES] = {
        T, F, 2, F, 3, G, 4, 14, G, 15, 17, 18, 27, G, 22, 23, T, 24, 10, G, 9, 25, 11, 8, G, 7, 0, 1, 5, G, 6, 12, 13, G, 19, 16, 26, 20, G, 21,
    };
    return place < 1 || place > PH_PLACES ? PH_BAD_ARGUMENT : pins[place - 1];
}
