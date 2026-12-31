#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc -parse-as-library \
  "$s/ProtocolModels.swift" \
  "$s/WorkspaceModels.swift" \
  "$s/AutomationModels.swift" \
  "$s/AnalysisModels.swift" \
  "$s/AnalysisProtocol.swift" \
  "$s/EmbeddedModels.swift" \
  "$s/EmbeddedAnalysis.swift" \
  "$s/EmbeddedCode.swift" \
  "$s/StreamingPlayback.swift" \
  "$s/EmbeddedHardwareDB.swift" \
  "$s/EmbeddedStudioWorkspace.swift" \
  "$s/SafetyAndMigration.swift" \
  Tests/RC1PortableChecks.swift -o "$tmp/check"
"$tmp/check" "$tmp"

# Compile-check generated SPL USART, SPL DMA, and FreeRTOS C99 templates against minimal stub headers
mkdir -p "$tmp/stubs"
cat > "$tmp/stubs/stm32f4xx.h" << 'EOF'
#ifndef STM32F4XX_H
#define STM32F4XX_H
#include <stdint.h>
typedef enum { RESET = 0, SET = !RESET } FlagStatus, ITStatus;
typedef enum { DISABLE = 0, ENABLE = !DISABLE } FunctionalState;
typedef struct { volatile uint16_t SR; volatile uint16_t DR; } USART_TypeDef;
typedef struct { volatile uint32_t MODER; } GPIO_TypeDef;
typedef struct { volatile uint32_t CR; volatile uint32_t NDTR; } DMA_Stream_TypeDef;
static USART_TypeDef mock_usart = { 0x00C0, 0 };
static GPIO_TypeDef mock_gpio = { 0 };
static DMA_Stream_TypeDef mock_dma_tx = { 0, 0 }, mock_dma_rx = { 0, 512 };
#define USART1 (&mock_usart)
#define USART2 (&mock_usart)
#define USART3 (&mock_usart)
#define UART4 (&mock_usart)
#define UART5 (&mock_usart)
#define USART6 (&mock_usart)
#define GPIOA (&mock_gpio)
#define GPIOB (&mock_gpio)
#define GPIOC (&mock_gpio)
#define GPIOD (&mock_gpio)
#define DMA1_Stream0 (&mock_dma_rx)
#define DMA1_Stream1 (&mock_dma_rx)
#define DMA1_Stream2 (&mock_dma_rx)
#define DMA1_Stream3 (&mock_dma_tx)
#define DMA1_Stream4 (&mock_dma_tx)
#define DMA1_Stream5 (&mock_dma_rx)
#define DMA1_Stream6 (&mock_dma_tx)
#define DMA1_Stream7 (&mock_dma_tx)
#define DMA2_Stream1 (&mock_dma_rx)
#define DMA2_Stream2 (&mock_dma_rx)
#define DMA2_Stream6 (&mock_dma_tx)
#define DMA2_Stream7 (&mock_dma_tx)
#endif
EOF
cat > "$tmp/stubs/stm32f4xx_rcc.h" << 'EOF'
#pragma once
#include "stm32f4xx.h"
#define RCC_AHB1Periph_GPIOA 1u
#define RCC_AHB1Periph_GPIOB 2u
#define RCC_AHB1Periph_GPIOC 4u
#define RCC_AHB1Periph_GPIOD 8u
#define RCC_AHB1Periph_DMA1 16u
#define RCC_AHB1Periph_DMA2 32u
#define RCC_APB1Periph_USART2 1u
#define RCC_APB1Periph_USART3 2u
#define RCC_APB2Periph_USART1 4u
static inline void RCC_AHB1PeriphClockCmd(uint32_t p, FunctionalState s){(void)p;(void)s;}
static inline void RCC_APB1PeriphClockCmd(uint32_t p, FunctionalState s){(void)p;(void)s;}
static inline void RCC_APB2PeriphClockCmd(uint32_t p, FunctionalState s){(void)p;(void)s;}
EOF
cat > "$tmp/stubs/stm32f4xx_gpio.h" << 'EOF'
#pragma once
#include "stm32f4xx.h"
typedef struct { uint32_t GPIO_Pin, GPIO_Mode, GPIO_Speed, GPIO_OType, GPIO_PuPd; } GPIO_InitTypeDef;
#define GPIO_Pin_2 4u
#define GPIO_Pin_3 8u
#define GPIO_Pin_10 1024u
#define GPIO_Pin_11 2048u
#define GPIO_PinSource2 2u
#define GPIO_PinSource3 3u
#define GPIO_PinSource10 10u
#define GPIO_PinSource11 11u
#define GPIO_AF_USART2 7u
#define GPIO_AF_USART3 7u
#define GPIO_Mode_AF 2u
#define GPIO_Speed_50MHz 2u
#define GPIO_OType_PP 0u
#define GPIO_PuPd_UP 1u
static inline void GPIO_PinAFConfig(GPIO_TypeDef *g, uint16_t s, uint8_t a){(void)g;(void)s;(void)a;}
static inline void GPIO_Init(GPIO_TypeDef *g, GPIO_InitTypeDef *i){(void)g;(void)i;}
EOF
cat > "$tmp/stubs/stm32f4xx_usart.h" << 'EOF'
#pragma once
#include "stm32f4xx.h"
typedef struct { uint32_t USART_BaudRate; uint16_t USART_WordLength, USART_StopBits, USART_Parity, USART_Mode, USART_HardwareFlowControl; } USART_InitTypeDef;
#define USART_WordLength_8b 0u
#define USART_StopBits_1 0u
#define USART_Parity_No 0u
#define USART_HardwareFlowControl_None 0u
#define USART_Mode_Rx 4u
#define USART_Mode_Tx 8u
#define USART_FLAG_TXE 0x80u
#define USART_FLAG_TC 0x40u
#define USART_FLAG_ORE 0x08u
#define USART_FLAG_NE 0x04u
#define USART_FLAG_FE 0x02u
#define USART_FLAG_PE 0x01u
#define USART_DMAReq_Tx 0x80u
#define USART_DMAReq_Rx 0x40u
static inline void USART_StructInit(USART_InitTypeDef *u){u->USART_BaudRate=9600;}
static inline void USART_Init(USART_TypeDef *u, USART_InitTypeDef *i){(void)u;(void)i;}
static inline void USART_Cmd(USART_TypeDef *u, FunctionalState s){(void)u;(void)s;}
static inline FlagStatus USART_GetFlagStatus(USART_TypeDef *u, uint16_t f){(void)u; return (f == USART_FLAG_TXE || f == USART_FLAG_TC) ? SET : RESET;}
static inline void USART_SendData(USART_TypeDef *u, uint16_t d){u->DR=d;}
static inline void USART_DMACmd(USART_TypeDef *u, uint16_t r, FunctionalState s){(void)u;(void)r;(void)s;}
EOF
cat > "$tmp/stubs/stm32f4xx_dma.h" << 'EOF'
#pragma once
#include "stm32f4xx.h"
typedef struct { uint32_t DMA_Channel, DMA_PeripheralBaseAddr, DMA_Memory0BaseAddr, DMA_DIR, DMA_BufferSize, DMA_PeripheralInc, DMA_MemoryInc, DMA_PeripheralDataSize, DMA_MemoryDataSize, DMA_Mode, DMA_Priority, DMA_FIFOMode; } DMA_InitTypeDef;
#define DMA_Channel_4 4u
#define DMA_DIR_PeripheralToMemory 0u
#define DMA_DIR_MemoryToPeripheral 1u
#define DMA_PeripheralInc_Disable 0u
#define DMA_MemoryInc_Enable 1u
#define DMA_PeripheralDataSize_Byte 0u
#define DMA_MemoryDataSize_Byte 0u
#define DMA_Mode_Normal 0u
#define DMA_Mode_Circular 1u
#define DMA_Priority_Medium 1u
#define DMA_Priority_High 2u
#define DMA_FIFOMode_Disable 0u
#define DMA_FLAG_TCIF3 1u
#define DMA_FLAG_TEIF3 2u
#define DMA_FLAG_DMEIF3 4u
#define DMA_FLAG_FEIF3 8u
#define DMA_FLAG_TCIF6 1u
#define DMA_FLAG_TEIF6 2u
#define DMA_FLAG_DMEIF6 4u
#define DMA_FLAG_FEIF6 8u
static inline void DMA_DeInit(DMA_Stream_TypeDef *s){(void)s;}
static inline void DMA_StructInit(DMA_InitTypeDef *d){d->DMA_Channel=0;}
static inline void DMA_Init(DMA_Stream_TypeDef *s, DMA_InitTypeDef *d){(void)s;(void)d;}
static inline void DMA_Cmd(DMA_Stream_TypeDef *s, FunctionalState st){(void)s;(void)st;}
static inline FunctionalState DMA_GetCmdStatus(DMA_Stream_TypeDef *s){(void)s; return DISABLE;}
static inline void DMA_ClearFlag(DMA_Stream_TypeDef *s, uint32_t f){(void)s;(void)f;}
static inline FlagStatus DMA_GetFlagStatus(DMA_Stream_TypeDef *s, uint32_t f){(void)s;(void)f; return RESET;}
static inline uint16_t DMA_GetCurrDataCounter(DMA_Stream_TypeDef *s){return (uint16_t)s->NDTR;}
EOF
cat > "$tmp/stubs/FreeRTOS.h" << 'EOF'
#ifndef FREERTOS_H
#define FREERTOS_H
#include <stdint.h>
typedef long BaseType_t;
typedef uint32_t TickType_t;
#define pdFALSE ((BaseType_t)0)
#define pdPASS ((BaseType_t)1)
#define pdMS_TO_TICKS(ms) ((TickType_t)(ms))
#define portYIELD_FROM_ISR(w) ((void)(w))
#endif
EOF
cat > "$tmp/stubs/task.h" << 'EOF'
#pragma once
#include "FreeRTOS.h"
typedef void *TaskHandle_t;
typedef enum { eSetBits = 1 } eNotifyAction;
static inline BaseType_t xTaskNotify(TaskHandle_t t, uint32_t v, eNotifyAction a){(void)t;(void)v;(void)a; return pdPASS;}
static inline BaseType_t xTaskNotifyFromISR(TaskHandle_t t, uint32_t v, eNotifyAction a, BaseType_t *w){(void)t;(void)v;(void)a; if(w)*w=pdFALSE; return pdPASS;}
static inline BaseType_t xTaskNotifyWait(uint32_t e, uint32_t x, uint32_t *v, TickType_t w){(void)e;(void)x;(void)v;(void)w; return pdPASS;}
EOF
cat > "$tmp/stubs/queue.h" << 'EOF'
#pragma once
#include "FreeRTOS.h"
typedef void *QueueHandle_t;
static inline BaseType_t xQueueSend(QueueHandle_t q, const void *i, TickType_t w){(void)q;(void)i;(void)w; return pdPASS;}
static inline BaseType_t xQueueReceive(QueueHandle_t q, void *i, TickType_t w){(void)q;(void)i;(void)w; return pdFALSE;}
EOF

for target in STM32F401RET6 STM32F407VGT6; do
  cp "$tmp/${target}_bg_embedded.h" "$tmp/stubs/bg_embedded.h"
  cp "$tmp/${target}_usart.h" "$tmp/stubs/bg_usart_spl_ref.h"
  cp "$tmp/${target}_dma.h" "$tmp/stubs/bg_dma_spl_ref.h"
  cp "$tmp/${target}_rtos.h" "$tmp/stubs/bg_freertos_comm_ref.h"
  cat > "$tmp/driver_probe.c" << 'EOF'
#include <assert.h>
#include "bg_usart_spl_ref.h"
#include "bg_dma_spl_ref.h"
#include "bg_freertos_comm_ref.h"
int main(void) {
    bg_usart_spl_init();
    bg_usart_spl_clear_errors();
    uint8_t msg[3] = {1, 2, 3};
    assert(bg_usart_spl_submit(NULL, msg, 3) == 1);
    bg_dma_usart_ctx_t dctx;
    assert(bg_dma_usart_init(&dctx) == 1);
    assert(bg_dma_usart_tx_start(&dctx, msg, 3) == 1);
    assert(bg_dma_usart_tx_start(&dctx, msg, 3) == 0); /* busy rejected */
    bg_rtos_comm_t rctx = { (QueueHandle_t)1, (TaskHandle_t)1, bg_usart_spl_submit, NULL, NULL, 0 };
    assert(bg_rtos_submit(&rctx, msg, 3) == 1);
    bg_rtos_notify_from_isr(&rctx, BG_RTOS_NOTIFY_RX_BIT);
    return 0;
}
EOF
  "${CC:-cc}" -std=c99 -Wall -Wextra -Werror -I"$tmp/stubs" "$tmp/driver_probe.c" -o "$tmp/driver_probe"
  "$tmp/driver_probe"
  echo "$target SPL USART + SPL DMA + FreeRTOS stub C99 compile/run PASS"
done
