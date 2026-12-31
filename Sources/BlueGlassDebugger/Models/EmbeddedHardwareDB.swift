import Foundation

// MARK: - Verified STM32F401RET6 (RM0368 / DS10086) & STM32F407VGT6 (RM0090 / DS8626) Hardware Database

struct STM32PinOption: Codable, Equatable, Hashable, Identifiable {
    let id: String
    let txPort: String
    let txPin: Int
    let rxPort: String
    let rxPin: Int
    let afNumber: Int
    let afMacro: String
    let note: String

    var label: String { "TX \(txPort)\(txPin) / RX \(rxPort)\(rxPin) (AF\(afNumber))" }
    var txGPIO: String { "GPIO\(txPort.dropFirst())" }
    var rxGPIO: String { "GPIO\(rxPort.dropFirst())" }
    var txPinSource: String { "GPIO_PinSource\(txPin)" }
    var rxPinSource: String { "GPIO_PinSource\(rxPin)" }
    var txPinMask: String { "GPIO_Pin_\(txPin)" }
    var rxPinMask: String { "GPIO_Pin_\(rxPin)" }
    var txAHB1Clock: String { "RCC_AHB1Periph_GPIO\(txPort.dropFirst())" }
    var rxAHB1Clock: String { "RCC_AHB1Periph_GPIO\(rxPort.dropFirst())" }
}

struct STM32DMAMapping: Codable, Equatable, Hashable, Identifiable {
    let id: String
    let request: String
    let controller: String   // "DMA1" or "DMA2"
    let stream: Int          // 0...7
    let channel: Int         // 0...7
    let direction: String    // "TX" or "RX" or "ADC"
    let alternate: Bool

    var streamKey: String { "\(controller)_Stream\(stream)" }
    var channelMacro: String { "DMA_Channel_\(channel)" }
    var ahb1ClockMacro: String { "RCC_AHB1Periph_\(controller)" }
    var tcFlagMacro: String { "DMA_FLAG_TCIF\(stream)" }
    var teFlagMacro: String { "DMA_FLAG_TEIF\(stream)" }
    var dmeFlagMacro: String { "DMA_FLAG_DMEIF\(stream)" }
    var feFlagMacro: String { "DMA_FLAG_FEIF\(stream)" }
    var htFlagMacro: String { "DMA_FLAG_HTIF\(stream)" }
    var summary: String { "\(request): \(streamKey) · Ch\(channel)\(alternate ? " (备选)" : "")" }
}

struct STM32USARTDescriptor: Codable, Equatable, Identifiable {
    let id: String          // e.g. "USART1"
    let bus: String         // "APB1" or "APB2"
    let rccClockCmd: String // "RCC_APB1PeriphClockCmd" or "RCC_APB2PeriphClockCmd"
    let rccPeriph: String   // e.g. "RCC_APB2Periph_USART1"
    let irqName: String     // e.g. "USART1_IRQn"
    let maxBusMHz: Int
    let pinOptions: [STM32PinOption]
    let txDMA: [STM32DMAMapping]
    let rxDMA: [STM32DMAMapping]
}

struct STM32ClockTreeLimits: Codable, Equatable {
    let sysclkMaxMHz: Int
    let ahbMaxMHz: Int
    let apb1MaxMHz: Int
    let apb2MaxMHz: Int
    let packageName: String
    let dmaAccessibleSRAMKiB: Int
    let ccmKiB: Int
    let ccmRangeHex: String?
}

struct STM32DMAConflict: Equatable, Identifiable {
    var id: String { streamKey + ":" + requests.joined(separator: ",") }
    let streamKey: String
    let requests: [String]
    var description: String { "\(streamKey) 被多个请求共用：\(requests.joined(separator: " / "))，不能同时激活" }
}

enum STM32HardwareDB {
    static func clockLimits(for target: STM32Target) -> STM32ClockTreeLimits {
        switch target {
        case .f401re:
            return STM32ClockTreeLimits(
                sysclkMaxMHz: 84, ahbMaxMHz: 84, apb1MaxMHz: 42, apb2MaxMHz: 84,
                packageName: "LQFP64", dmaAccessibleSRAMKiB: 96, ccmKiB: 0, ccmRangeHex: nil
            )
        case .f407vg:
            return STM32ClockTreeLimits(
                sysclkMaxMHz: 168, ahbMaxMHz: 168, apb1MaxMHz: 42, apb2MaxMHz: 84,
                packageName: "LQFP100", dmaAccessibleSRAMKiB: 128, ccmKiB: 64, ccmRangeHex: "0x10000000–0x1000FFFF (DMA 不可访问)"
            )
        }
    }

    static func isDMABufferAddressAllowed(target: STM32Target, address: UInt32, length: UInt32) -> Bool {
        guard length > 0 else { return false }
        let end = UInt64(address) + UInt64(length)
        switch target {
        case .f401re:
            // SRAM 96 KiB: 0x2000_0000 ..< 0x2001_8000
            return UInt64(address) >= 0x2000_0000 && end <= 0x2001_8000
        case .f407vg:
            // SRAM1+SRAM2 128 KiB: 0x2000_0000 ..< 0x2002_0000. CCM (0x1000_0000..0x1000_FFFF) is strictly excluded!
            return UInt64(address) >= 0x2000_0000 && end <= 0x2002_0000
        }
    }

    static func usarts(for target: STM32Target) -> [STM32USARTDescriptor] {
        switch target {
        case .f401re:
            // Verified against ST RM0368 (Table 27/28) and DS10086 (LQFP64 pinout)
            return [
                STM32USARTDescriptor(
                    id: "USART1", bus: "APB2", rccClockCmd: "RCC_APB2PeriphClockCmd", rccPeriph: "RCC_APB2Periph_USART1", irqName: "USART1_IRQn", maxBusMHz: 84,
                    pinOptions: [
                        STM32PinOption(id: "PA9_PA10", txPort: "PA", txPin: 9, rxPort: "PA", rxPin: 10, afNumber: 7, afMacro: "GPIO_AF_USART1", note: "LQFP64 常用引脚；核对 USB VBUS 冲突"),
                        STM32PinOption(id: "PB6_PB7", txPort: "PB", txPin: 6, rxPort: "PB", rxPin: 7, afNumber: 7, afMacro: "GPIO_AF_USART1", note: "核对 I2C1 引脚复用")
                    ],
                    txDMA: [STM32DMAMapping(id: "U1_TX_D2S7C4", request: "USART1_TX", controller: "DMA2", stream: 7, channel: 4, direction: "TX", alternate: false)],
                    rxDMA: [
                        STM32DMAMapping(id: "U1_RX_D2S2C4", request: "USART1_RX", controller: "DMA2", stream: 2, channel: 4, direction: "RX", alternate: false),
                        STM32DMAMapping(id: "U1_RX_D2S5C4", request: "USART1_RX", controller: "DMA2", stream: 5, channel: 4, direction: "RX", alternate: true)
                    ]
                ),
                STM32USARTDescriptor(
                    id: "USART2", bus: "APB1", rccClockCmd: "RCC_APB1PeriphClockCmd", rccPeriph: "RCC_APB1Periph_USART2", irqName: "USART2_IRQn", maxBusMHz: 42,
                    pinOptions: [
                        STM32PinOption(id: "PA2_PA3", txPort: "PA", txPin: 2, rxPort: "PA", rxPin: 3, afNumber: 7, afMacro: "GPIO_AF_USART2", note: "Nucleo-F401RE 默认 ST-LINK VCP 引脚；LQFP64 无 PD5/PD6")
                    ],
                    txDMA: [STM32DMAMapping(id: "U2_TX_D1S6C4", request: "USART2_TX", controller: "DMA1", stream: 6, channel: 4, direction: "TX", alternate: false)],
                    rxDMA: [STM32DMAMapping(id: "U2_RX_D1S5C4", request: "USART2_RX", controller: "DMA1", stream: 5, channel: 4, direction: "RX", alternate: false)]
                ),
                STM32USARTDescriptor(
                    id: "USART6", bus: "APB2", rccClockCmd: "RCC_APB2PeriphClockCmd", rccPeriph: "RCC_APB2Periph_USART6", irqName: "USART6_IRQn", maxBusMHz: 84,
                    pinOptions: [
                        STM32PinOption(id: "PC6_PC7", txPort: "PC", txPin: 6, rxPort: "PC", rxPin: 7, afNumber: 8, afMacro: "GPIO_AF_USART6", note: "LQFP64 标准 USART6 引脚"),
                        STM32PinOption(id: "PA11_PA12", txPort: "PA", txPin: 11, rxPort: "PA", rxPin: 12, afNumber: 8, afMacro: "GPIO_AF_USART6", note: "与 USB OTG FS DM/DP 复用，核对原理图")
                    ],
                    txDMA: [
                        STM32DMAMapping(id: "U6_TX_D2S6C5", request: "USART6_TX", controller: "DMA2", stream: 6, channel: 5, direction: "TX", alternate: false),
                        STM32DMAMapping(id: "U6_TX_D2S7C5", request: "USART6_TX", controller: "DMA2", stream: 7, channel: 5, direction: "TX", alternate: true)
                    ],
                    rxDMA: [
                        STM32DMAMapping(id: "U6_RX_D2S1C5", request: "USART6_RX", controller: "DMA2", stream: 1, channel: 5, direction: "RX", alternate: false),
                        STM32DMAMapping(id: "U6_RX_D2S2C5", request: "USART6_RX", controller: "DMA2", stream: 2, channel: 5, direction: "RX", alternate: true)
                    ]
                )
            ]
        case .f407vg:
            // Verified against ST RM0090 (Table 42/43) and DS8626 (LQFP100 pinout)
            return [
                STM32USARTDescriptor(
                    id: "USART1", bus: "APB2", rccClockCmd: "RCC_APB2PeriphClockCmd", rccPeriph: "RCC_APB2Periph_USART1", irqName: "USART1_IRQn", maxBusMHz: 84,
                    pinOptions: [
                        STM32PinOption(id: "PA9_PA10", txPort: "PA", txPin: 9, rxPort: "PA", rxPin: 10, afNumber: 7, afMacro: "GPIO_AF_USART1", note: "LQFP100；注意 Discovery 板上 PA9 接 USB VBUS"),
                        STM32PinOption(id: "PB6_PB7", txPort: "PB", txPin: 6, rxPort: "PB", rxPin: 7, afNumber: 7, afMacro: "GPIO_AF_USART1", note: "核对 I2C1 复用")
                    ],
                    txDMA: [STM32DMAMapping(id: "U1_TX_D2S7C4", request: "USART1_TX", controller: "DMA2", stream: 7, channel: 4, direction: "TX", alternate: false)],
                    rxDMA: [
                        STM32DMAMapping(id: "U1_RX_D2S2C4", request: "USART1_RX", controller: "DMA2", stream: 2, channel: 4, direction: "RX", alternate: false),
                        STM32DMAMapping(id: "U1_RX_D2S5C4", request: "USART1_RX", controller: "DMA2", stream: 5, channel: 4, direction: "RX", alternate: true)
                    ]
                ),
                STM32USARTDescriptor(
                    id: "USART2", bus: "APB1", rccClockCmd: "RCC_APB1PeriphClockCmd", rccPeriph: "RCC_APB1Periph_USART2", irqName: "USART2_IRQn", maxBusMHz: 42,
                    pinOptions: [
                        STM32PinOption(id: "PA2_PA3", txPort: "PA", txPin: 2, rxPort: "PA", rxPin: 3, afNumber: 7, afMacro: "GPIO_AF_USART2", note: "标准 USART2 引脚"),
                        STM32PinOption(id: "PD5_PD6", txPort: "PD", txPin: 5, rxPort: "PD", rxPin: 6, afNumber: 7, afMacro: "GPIO_AF_USART2", note: "仅 LQFP100 及更大封装具备 PD5/PD6")
                    ],
                    txDMA: [STM32DMAMapping(id: "U2_TX_D1S6C4", request: "USART2_TX", controller: "DMA1", stream: 6, channel: 4, direction: "TX", alternate: false)],
                    rxDMA: [STM32DMAMapping(id: "U2_RX_D1S5C4", request: "USART2_RX", controller: "DMA1", stream: 5, channel: 4, direction: "RX", alternate: false)]
                ),
                STM32USARTDescriptor(
                    id: "USART3", bus: "APB1", rccClockCmd: "RCC_APB1PeriphClockCmd", rccPeriph: "RCC_APB1Periph_USART3", irqName: "USART3_IRQn", maxBusMHz: 42,
                    pinOptions: [
                        STM32PinOption(id: "PB10_PB11", txPort: "PB", txPin: 10, rxPort: "PB", rxPin: 11, afNumber: 7, afMacro: "GPIO_AF_USART3", note: "F407 专属外设（F401 无 USART3）"),
                        STM32PinOption(id: "PD8_PD9", txPort: "PD", txPin: 8, rxPort: "PD", rxPin: 9, afNumber: 7, afMacro: "GPIO_AF_USART3", note: "LQFP100 备选引脚"),
                        STM32PinOption(id: "PC10_PC11", txPort: "PC", txPin: 10, rxPort: "PC", rxPin: 11, afNumber: 7, afMacro: "GPIO_AF_USART3", note: "与 UART4/SPI3 复用，核对原理图")
                    ],
                    txDMA: [
                        STM32DMAMapping(id: "U3_TX_D1S3C4", request: "USART3_TX", controller: "DMA1", stream: 3, channel: 4, direction: "TX", alternate: false),
                        STM32DMAMapping(id: "U3_TX_D1S4C7", request: "USART3_TX", controller: "DMA1", stream: 4, channel: 7, direction: "TX", alternate: true)
                    ],
                    rxDMA: [STM32DMAMapping(id: "U3_RX_D1S1C4", request: "USART3_RX", controller: "DMA1", stream: 1, channel: 4, direction: "RX", alternate: false)]
                ),
                STM32USARTDescriptor(
                    id: "UART4", bus: "APB1", rccClockCmd: "RCC_APB1PeriphClockCmd", rccPeriph: "RCC_APB1Periph_UART4", irqName: "UART4_IRQn", maxBusMHz: 42,
                    pinOptions: [
                        STM32PinOption(id: "PA0_PA1", txPort: "PA", txPin: 0, rxPort: "PA", rxPin: 1, afNumber: 8, afMacro: "GPIO_AF_UART4", note: "F407 专属（F401 无 UART4）"),
                        STM32PinOption(id: "PC10_PC11", txPort: "PC", txPin: 10, rxPort: "PC", rxPin: 11, afNumber: 8, afMacro: "GPIO_AF_UART4", note: "与 USART3/SPI3 复用")
                    ],
                    txDMA: [STM32DMAMapping(id: "U4_TX_D1S4C4", request: "UART4_TX", controller: "DMA1", stream: 4, channel: 4, direction: "TX", alternate: false)],
                    rxDMA: [STM32DMAMapping(id: "U4_RX_D1S2C4", request: "UART4_RX", controller: "DMA1", stream: 2, channel: 4, direction: "RX", alternate: false)]
                ),
                STM32USARTDescriptor(
                    id: "UART5", bus: "APB1", rccClockCmd: "RCC_APB1PeriphClockCmd", rccPeriph: "RCC_APB1Periph_UART5", irqName: "UART5_IRQn", maxBusMHz: 42,
                    pinOptions: [
                        STM32PinOption(id: "PC12_PD2", txPort: "PC", txPin: 12, rxPort: "PD", rxPin: 2, afNumber: 8, afMacro: "GPIO_AF_UART5", note: "F407 专属（TX=PC12, RX=PD2 跨端口）")
                    ],
                    txDMA: [STM32DMAMapping(id: "U5_TX_D1S7C4", request: "UART5_TX", controller: "DMA1", stream: 7, channel: 4, direction: "TX", alternate: false)],
                    rxDMA: [STM32DMAMapping(id: "U5_RX_D1S0C4", request: "UART5_RX", controller: "DMA1", stream: 0, channel: 4, direction: "RX", alternate: false)]
                ),
                STM32USARTDescriptor(
                    id: "USART6", bus: "APB2", rccClockCmd: "RCC_APB2PeriphClockCmd", rccPeriph: "RCC_APB2Periph_USART6", irqName: "USART6_IRQn", maxBusMHz: 84,
                    pinOptions: [
                        STM32PinOption(id: "PC6_PC7", txPort: "PC", txPin: 6, rxPort: "PC", rxPin: 7, afNumber: 8, afMacro: "GPIO_AF_USART6", note: "LQFP100 标准 USART6 引脚（PG9/PG14 仅 144/176 封装）")
                    ],
                    txDMA: [
                        STM32DMAMapping(id: "U6_TX_D2S6C5", request: "USART6_TX", controller: "DMA2", stream: 6, channel: 5, direction: "TX", alternate: false),
                        STM32DMAMapping(id: "U6_TX_D2S7C5", request: "USART6_TX", controller: "DMA2", stream: 7, channel: 5, direction: "TX", alternate: true)
                    ],
                    rxDMA: [
                        STM32DMAMapping(id: "U6_RX_D2S1C5", request: "USART6_RX", controller: "DMA2", stream: 1, channel: 5, direction: "RX", alternate: false),
                        STM32DMAMapping(id: "U6_RX_D2S2C5", request: "USART6_RX", controller: "DMA2", stream: 2, channel: 5, direction: "RX", alternate: true)
                    ]
                )
            ]
        }
    }

    static func usartDescriptor(target: STM32Target, name: String) -> STM32USARTDescriptor? {
        usarts(for: target).first { $0.id == name }
    }

    static func spiAndADCDMAs(for target: STM32Target) -> [STM32DMAMapping] {
        var common: [STM32DMAMapping] = [
            STM32DMAMapping(id: "SPI1_RX_D2S0C3", request: "SPI1_RX", controller: "DMA2", stream: 0, channel: 3, direction: "RX", alternate: false),
            STM32DMAMapping(id: "SPI1_TX_D2S3C3", request: "SPI1_TX", controller: "DMA2", stream: 3, channel: 3, direction: "TX", alternate: false),
            STM32DMAMapping(id: "SPI2_RX_D1S3C0", request: "SPI2_RX", controller: "DMA1", stream: 3, channel: 0, direction: "RX", alternate: false),
            STM32DMAMapping(id: "SPI2_TX_D1S4C0", request: "SPI2_TX", controller: "DMA1", stream: 4, channel: 0, direction: "TX", alternate: false),
            STM32DMAMapping(id: "SPI3_RX_D1S0C0", request: "SPI3_RX", controller: "DMA1", stream: 0, channel: 0, direction: "RX", alternate: false),
            STM32DMAMapping(id: "SPI3_TX_D1S5C0", request: "SPI3_TX", controller: "DMA1", stream: 5, channel: 0, direction: "TX", alternate: false),
            STM32DMAMapping(id: "ADC1_D2S0C0", request: "ADC1", controller: "DMA2", stream: 0, channel: 0, direction: "ADC", alternate: false),
            STM32DMAMapping(id: "ADC1_D2S4C0", request: "ADC1", controller: "DMA2", stream: 4, channel: 0, direction: "ADC", alternate: true)
        ]
        if target == .f407vg {
            common += [
                STM32DMAMapping(id: "ADC2_D2S2C1", request: "ADC2", controller: "DMA2", stream: 2, channel: 1, direction: "ADC", alternate: false),
                STM32DMAMapping(id: "ADC3_D2S1C2", request: "ADC3", controller: "DMA2", stream: 1, channel: 2, direction: "ADC", alternate: false)
            ]
        }
        return common
    }

    static func allDMAMappings(for target: STM32Target) -> [STM32DMAMapping] {
        usarts(for: target).flatMap { $0.txDMA + $0.rxDMA } + spiAndADCDMAs(for: target)
    }

    static func detectDMAConflicts(_ active: [STM32DMAMapping]) -> [STM32DMAConflict] {
        let grouped = Dictionary(grouping: active, by: \.streamKey)
        return grouped.compactMap { key, items in
            let uniqueReqs = Array(Set(items.map(\.request))).sorted()
            return uniqueReqs.count > 1 ? STM32DMAConflict(streamKey: key, requests: uniqueReqs) : nil
        }.sorted { $0.streamKey < $1.streamKey }
    }
}

// MARK: - SPL USART, SPL DMA, and FreeRTOS Reference Code Generators (Tasks 10, 11, 12)

extension EmbeddedCode {
    static func usartSPLDriver(target: STM32Target, usart: String, pinOptionID: String? = nil, baud: Int = 115200) throws -> String {
        guard let desc = STM32HardwareDB.usartDescriptor(target: target, name: usart) else {
            throw EmbeddedError.invalid("目标芯片 \(target.rawValue) 不包含 \(usart)")
        }
        guard (1200...4_500_000).contains(baud) else {
            throw EmbeddedError.invalid("波特率超出范围 (1200..4500000)")
        }
        let pin = pinOptionID.flatMap { id in desc.pinOptions.first { $0.id == id } } ?? desc.pinOptions[0]
        let samePort = pin.txPort == pin.rxPort
        let rccGPIO: String = samePort
            ? "RCC_AHB1PeriphClockCmd(\(pin.txAHB1Clock), ENABLE);"
            : "RCC_AHB1PeriphClockCmd(\(pin.txAHB1Clock) | \(pin.rxAHB1Clock), ENABLE);"
        let gpioInitBlock: String = samePort
            ? """
                gpio.GPIO_Pin = \(pin.txPinMask) | \(pin.rxPinMask);
                gpio.GPIO_Mode = GPIO_Mode_AF;
                gpio.GPIO_Speed = GPIO_Speed_50MHz;
                gpio.GPIO_OType = GPIO_OType_PP;
                gpio.GPIO_PuPd = GPIO_PuPd_UP;
                GPIO_Init(\(pin.txGPIO), &gpio);
            """
            : """
                gpio.GPIO_Pin = \(pin.txPinMask);
                gpio.GPIO_Mode = GPIO_Mode_AF;
                gpio.GPIO_Speed = GPIO_Speed_50MHz;
                gpio.GPIO_OType = GPIO_OType_PP;
                gpio.GPIO_PuPd = GPIO_PuPd_UP;
                GPIO_Init(\(pin.txGPIO), &gpio);
                gpio.GPIO_Pin = \(pin.rxPinMask);
                GPIO_Init(\(pin.rxGPIO), &gpio);
            """
        return """
        /* ============================================================================
         * BlueGlass Debugger — STM32F4 SPL USART Reference Driver
         * Target : \(target.rawValue) (\(STM32HardwareDB.clockLimits(for: target).packageName), \(target.reference))
         * Periph : \(desc.id) on \(desc.bus) (max \(desc.maxBusMHz) MHz), Baud \(baud)
         * Pins   : \(pin.label) — \(pin.note)
         * NOTICE : Verify HSE crystal, SystemCoreClock, and board schematic before use.
         *          Blocking TX uses a bounded timeout and MUST NOT be called from ISR.
         * ============================================================================ */
        #ifndef BG_USART_SPL_REF_H
        #define BG_USART_SPL_REF_H
        #include <stdint.h>
        #include <stddef.h>
        #include "stm32f4xx.h"
        #include "stm32f4xx_rcc.h"
        #include "stm32f4xx_gpio.h"
        #include "stm32f4xx_usart.h"
        #include "bg_embedded.h"

        #define BG_USART_INSTANCE       \(desc.id)
        #define BG_USART_BAUDRATE       \(baud)u
        #define BG_USART_TX_TIMEOUT     200000u

        static inline void bg_usart_spl_init(void) {
            GPIO_InitTypeDef gpio;
            USART_InitTypeDef usart;

            \(rccGPIO)
            \(desc.rccClockCmd)(\(desc.rccPeriph), ENABLE);

            GPIO_PinAFConfig(\(pin.txGPIO), \(pin.txPinSource), \(pin.afMacro));
            GPIO_PinAFConfig(\(pin.rxGPIO), \(pin.rxPinSource), \(pin.afMacro));

        \(gpioInitBlock)

            USART_StructInit(&usart);
            usart.USART_BaudRate = BG_USART_BAUDRATE;
            usart.USART_WordLength = USART_WordLength_8b;
            usart.USART_StopBits = USART_StopBits_1;
            usart.USART_Parity = USART_Parity_No;
            usart.USART_HardwareFlowControl = USART_HardwareFlowControl_None;
            usart.USART_Mode = USART_Mode_Rx | USART_Mode_Tx;
            USART_Init(BG_USART_INSTANCE, &usart);
            USART_Cmd(BG_USART_INSTANCE, ENABLE);
        }

        /* Clear ORE/FE/NE/PE flags safely (RM0368 / RM0090: read SR then DR). */
        static inline void bg_usart_spl_clear_errors(void) {
            if (USART_GetFlagStatus(BG_USART_INSTANCE, USART_FLAG_ORE) != RESET ||
                USART_GetFlagStatus(BG_USART_INSTANCE, USART_FLAG_FE) != RESET ||
                USART_GetFlagStatus(BG_USART_INSTANCE, USART_FLAG_NE) != RESET ||
                USART_GetFlagStatus(BG_USART_INSTANCE, USART_FLAG_PE) != RESET) {
                volatile uint16_t sr = BG_USART_INSTANCE->SR;
                volatile uint16_t dr = BG_USART_INSTANCE->DR;
                (void)sr; (void)dr;
            }
        }

        /* Bounded polling transmit conforming to bg_submit_fn. Returns 1 on success, 0 on timeout. */
        static inline int bg_usart_spl_submit(void *ctx, const uint8_t *bytes, size_t count) {
            (void)ctx;
            if (!bytes || !count) return 0;
            for (size_t i = 0; i < count; i++) {
                uint32_t guard = BG_USART_TX_TIMEOUT;
                while (USART_GetFlagStatus(BG_USART_INSTANCE, USART_FLAG_TXE) == RESET) {
                    if (--guard == 0u) return 0;
                }
                USART_SendData(BG_USART_INSTANCE, (uint16_t)bytes[i]);
            }
            uint32_t tc_guard = BG_USART_TX_TIMEOUT;
            while (USART_GetFlagStatus(BG_USART_INSTANCE, USART_FLAG_TC) == RESET) {
                if (--tc_guard == 0u) return 0;
            }
            return 1;
        }
        #endif
        """
    }

    static func dmaSPLDriver(target: STM32Target, usart: String) throws -> String {
        guard let desc = STM32HardwareDB.usartDescriptor(target: target, name: usart),
              let txDMA = desc.txDMA.first,
              let rxDMA = desc.rxDMA.first else {
            throw EmbeddedError.invalid("目标芯片 \(target.rawValue) 缺少 \(usart) DMA 映射")
        }
        let ccmGuard = target == .f407vg
            ? """
            /* STM32F407 CCM (0x10000000..0x1000FFFF) is NOT connected to the DMA bus matrix! */
            static inline int bg_dma_addr_valid(const void *ptr) {
                uintptr_t a = (uintptr_t)ptr;
                return !(a >= (uintptr_t)0x10000000u && a < (uintptr_t)0x10010000u);
            }
            """
            : """
            /* STM32F401RE has no CCM; SRAM buffers reside in 0x20000000..0x20017FFF. */
            static inline int bg_dma_addr_valid(const void *ptr) { return ptr != NULL; }
            """
        return """
        /* ============================================================================
         * BlueGlass Debugger — STM32F4 SPL DMA TX/RX Reference Driver
         * Target : \(target.rawValue) (\(target.reference))
         * Periph : \(desc.id)
         * TX DMA : \(txDMA.summary)
         * RX DMA : \(rxDMA.summary)
         * NOTICE : Verify no other active peripheral shares \(txDMA.streamKey) or \(rxDMA.streamKey).
         *          DMA TC does NOT equal USART TC; wait for USART_FLAG_TC before sleep/disable.
         * ============================================================================ */
        #ifndef BG_DMA_SPL_REF_H
        #define BG_DMA_SPL_REF_H
        #include <stdint.h>
        #include <stddef.h>
        #include <string.h>
        #include "stm32f4xx.h"
        #include "stm32f4xx_rcc.h"
        #include "stm32f4xx_dma.h"
        #include "stm32f4xx_usart.h"

        #define BG_DMA_USART            \(desc.id)
        #define BG_DMA_TX_STREAM        \(txDMA.streamKey)
        #define BG_DMA_TX_CHANNEL       \(txDMA.channelMacro)
        #define BG_DMA_TX_TC_FLAG       \(txDMA.tcFlagMacro)
        #define BG_DMA_TX_ERR_FLAGS     (\(txDMA.teFlagMacro) | \(txDMA.dmeFlagMacro) | \(txDMA.feFlagMacro))
        #define BG_DMA_RX_STREAM        \(rxDMA.streamKey)
        #define BG_DMA_RX_CHANNEL       \(rxDMA.channelMacro)
        #define BG_DMA_RX_BUF_SIZE      512u
        #define BG_DMA_TX_BUF_SIZE      512u
        #define BG_DMA_EN_WAIT_LIMIT    100000u

        \(ccmGuard)

        typedef struct {
            uint8_t rx_ring[BG_DMA_RX_BUF_SIZE];
            uint8_t tx_buf[BG_DMA_TX_BUF_SIZE];
            uint16_t rx_tail;
            volatile uint8_t tx_busy;
            volatile uint32_t tx_errors;
            volatile uint32_t rx_overruns;
        } bg_dma_usart_ctx_t;

        static inline int bg_dma_disable_stream_wait(DMA_Stream_TypeDef *stream) {
            uint32_t guard = BG_DMA_EN_WAIT_LIMIT;
            DMA_Cmd(stream, DISABLE);
            while (DMA_GetCmdStatus(stream) != DISABLE) {
                if (--guard == 0u) return 0;
            }
            return 1;
        }

        static inline int bg_dma_usart_init(bg_dma_usart_ctx_t *ctx) {
            DMA_InitTypeDef dma;
            if (!ctx || !bg_dma_addr_valid(ctx->rx_ring) || !bg_dma_addr_valid(ctx->tx_buf)) return 0;
            memset(ctx, 0, sizeof(*ctx));
            RCC_AHB1PeriphClockCmd(\(txDMA.ahb1ClockMacro) | \(rxDMA.ahb1ClockMacro), ENABLE);

            if (!bg_dma_disable_stream_wait(BG_DMA_RX_STREAM)) return 0;
            DMA_DeInit(BG_DMA_RX_STREAM);
            DMA_StructInit(&dma);
            dma.DMA_Channel = BG_DMA_RX_CHANNEL;
            dma.DMA_PeripheralBaseAddr = (uint32_t)(uintptr_t)&BG_DMA_USART->DR;
            dma.DMA_Memory0BaseAddr = (uint32_t)(uintptr_t)ctx->rx_ring;
            dma.DMA_DIR = DMA_DIR_PeripheralToMemory;
            dma.DMA_BufferSize = BG_DMA_RX_BUF_SIZE;
            dma.DMA_PeripheralInc = DMA_PeripheralInc_Disable;
            dma.DMA_MemoryInc = DMA_MemoryInc_Enable;
            dma.DMA_PeripheralDataSize = DMA_PeripheralDataSize_Byte;
            dma.DMA_MemoryDataSize = DMA_MemoryDataSize_Byte;
            dma.DMA_Mode = DMA_Mode_Circular;
            dma.DMA_Priority = DMA_Priority_High;
            dma.DMA_FIFOMode = DMA_FIFOMode_Disable;
            DMA_Init(BG_DMA_RX_STREAM, &dma);
            DMA_Cmd(BG_DMA_RX_STREAM, ENABLE);
            USART_DMACmd(BG_DMA_USART, USART_DMAReq_Rx | USART_DMAReq_Tx, ENABLE);
            return 1;
        }

        /* Non-blocking DMA TX start: copies payload into owned SRAM buffer before enabling stream. */
        static inline int bg_dma_usart_tx_start(bg_dma_usart_ctx_t *ctx, const uint8_t *bytes, size_t count) {
            DMA_InitTypeDef dma;
            if (!ctx || !bytes || !count || count > BG_DMA_TX_BUF_SIZE || ctx->tx_busy) return 0;
            if (!bg_dma_addr_valid(ctx->tx_buf)) return 0;
            if (!bg_dma_disable_stream_wait(BG_DMA_TX_STREAM)) return 0;
            DMA_ClearFlag(BG_DMA_TX_STREAM, BG_DMA_TX_TC_FLAG | BG_DMA_TX_ERR_FLAGS);
            memcpy(ctx->tx_buf, bytes, count);
            ctx->tx_busy = 1u;

            DMA_StructInit(&dma);
            dma.DMA_Channel = BG_DMA_TX_CHANNEL;
            dma.DMA_PeripheralBaseAddr = (uint32_t)(uintptr_t)&BG_DMA_USART->DR;
            dma.DMA_Memory0BaseAddr = (uint32_t)(uintptr_t)ctx->tx_buf;
            dma.DMA_DIR = DMA_DIR_MemoryToPeripheral;
            dma.DMA_BufferSize = (uint16_t)count;
            dma.DMA_PeripheralInc = DMA_PeripheralInc_Disable;
            dma.DMA_MemoryInc = DMA_MemoryInc_Enable;
            dma.DMA_PeripheralDataSize = DMA_PeripheralDataSize_Byte;
            dma.DMA_MemoryDataSize = DMA_MemoryDataSize_Byte;
            dma.DMA_Mode = DMA_Mode_Normal;
            dma.DMA_Priority = DMA_Priority_Medium;
            dma.DMA_FIFOMode = DMA_FIFOMode_Disable;
            DMA_Init(BG_DMA_TX_STREAM, &dma);
            DMA_Cmd(BG_DMA_TX_STREAM, ENABLE);
            return 1;
        }

        /* Poll/ISR helper for TX completion & errors. */
        static inline void bg_dma_usart_tx_poll_or_isr(bg_dma_usart_ctx_t *ctx) {
            if (!ctx || !ctx->tx_busy) return;
            if (DMA_GetFlagStatus(BG_DMA_TX_STREAM, BG_DMA_TX_ERR_FLAGS) != RESET) {
                DMA_ClearFlag(BG_DMA_TX_STREAM, BG_DMA_TX_ERR_FLAGS);
                (void)bg_dma_disable_stream_wait(BG_DMA_TX_STREAM);
                ctx->tx_errors++;
                ctx->tx_busy = 0u;
                return;
            }
            if (DMA_GetFlagStatus(BG_DMA_TX_STREAM, BG_DMA_TX_TC_FLAG) != RESET) {
                DMA_ClearFlag(BG_DMA_TX_STREAM, BG_DMA_TX_TC_FLAG);
                ctx->tx_busy = 0u;
            }
        }

        /* Drain circular RX ring buffer safely into consumer buffer. */
        static inline size_t bg_dma_usart_rx_read(bg_dma_usart_ctx_t *ctx, uint8_t *out, size_t max_out) {
            if (!ctx || !out || !max_out) return 0;
            uint16_t remaining = DMA_GetCurrDataCounter(BG_DMA_RX_STREAM);
            if (remaining > BG_DMA_RX_BUF_SIZE) { ctx->rx_overruns++; return 0; }
            uint16_t head = (uint16_t)((BG_DMA_RX_BUF_SIZE - remaining) % BG_DMA_RX_BUF_SIZE);
            size_t n = 0;
            while (ctx->rx_tail != head && n < max_out) {
                out[n++] = ctx->rx_ring[ctx->rx_tail];
                ctx->rx_tail = (uint16_t)((ctx->rx_tail + 1u) % BG_DMA_RX_BUF_SIZE);
            }
            return n;
        }
        #endif
        """
    }

    static func freeRTOSCommTemplate(target: STM32Target, usart: String) throws -> String {
        guard target.usarts.contains(usart) else {
            throw EmbeddedError.invalid("目标芯片 \(target.rawValue) 不包含 \(usart)")
        }
        return """
        /* ============================================================================
         * BlueGlass Debugger — FreeRTOS Communication Task Reference Template
         * Target : \(target.rawValue) / \(usart) (\(target.reference))
         * Design : Single transport owner task, bounded copied-message TX queue,
         *          finite waits, and FromISR wakeup notification.
         * NOTICE : Configure NVIC interrupt priorities <= configLIBRARY_MAX_SYSCALL_INTERRUPT_PRIORITY
         *          and verify stack watermark in your actual FreeRTOSConfig.h.
         * ============================================================================ */
        #ifndef BG_FREERTOS_COMM_REF_H
        #define BG_FREERTOS_COMM_REF_H
        #include <stdint.h>
        #include <stddef.h>
        #include <string.h>
        #include "FreeRTOS.h"
        #include "task.h"
        #include "queue.h"
        #include "bg_embedded.h"

        #define BG_RTOS_TX_QUEUE_LEN    8u
        #define BG_RTOS_MAX_MSG_BYTES   256u
        #define BG_RTOS_TX_WAIT_MS      50u
        #define BG_RTOS_TASK_STACK      512u
        #define BG_RTOS_NOTIFY_RX_BIT   (1u << 0)
        #define BG_RTOS_NOTIFY_TX_BIT   (1u << 1)

        typedef struct {
            uint16_t length;
            uint8_t payload[BG_RTOS_MAX_MSG_BYTES];
        } bg_rtos_tx_msg_t;

        typedef struct {
            QueueHandle_t tx_queue;
            TaskHandle_t owner_task;
            bg_submit_fn hw_submit;
            void *hw_ctx;
            void (*on_rx_poll)(void *hw_ctx);
            volatile uint32_t dropped_tx;
        } bg_rtos_comm_t;

        /* Thread-safe enqueue conforming to bg_submit_fn (do NOT call from ISR). */
        static inline int bg_rtos_submit(void *ctx, const uint8_t *bytes, size_t count) {
            bg_rtos_comm_t *c = (bg_rtos_comm_t *)ctx;
            bg_rtos_tx_msg_t msg;
            if (!c || !c->tx_queue || !bytes || !count || count > BG_RTOS_MAX_MSG_BYTES) return 0;
            msg.length = (uint16_t)count;
            memcpy(msg.payload, bytes, count);
            if (xQueueSend(c->tx_queue, &msg, pdMS_TO_TICKS(BG_RTOS_TX_WAIT_MS)) != pdPASS) {
                c->dropped_tx++;
                return 0;
            }
            if (c->owner_task) {
                (void)xTaskNotify(c->owner_task, BG_RTOS_NOTIFY_TX_BIT, eSetBits);
            }
            return 1;
        }

        /* Call from USART IDLE / DMA RX or TX ISR to wake the communication owner task. */
        static inline void bg_rtos_notify_from_isr(bg_rtos_comm_t *c, uint32_t bits) {
            BaseType_t woken = pdFALSE;
            if (c && c->owner_task) {
                (void)xTaskNotifyFromISR(c->owner_task, bits, eSetBits, &woken);
                portYIELD_FROM_ISR(woken);
            }
        }

        /* Single transport owner task loop. */
        static inline void bg_rtos_comm_task(void *arg) {
            bg_rtos_comm_t *c = (bg_rtos_comm_t *)arg;
            bg_rtos_tx_msg_t msg;
            uint32_t notified = 0u;
            for (;;) {
                (void)xTaskNotifyWait(0u, 0xFFFFFFFFu, &notified, pdMS_TO_TICKS(20u));
                if (c && c->on_rx_poll) {
                    c->on_rx_poll(c->hw_ctx);
                }
                while (c && c->tx_queue && xQueueReceive(c->tx_queue, &msg, 0u) == pdPASS) {
                    if (c->hw_submit) {
                        (void)c->hw_submit(c->hw_ctx, msg.payload, (size_t)msg.length);
                    }
                }
            }
        }
        #endif
        """
    }
}
