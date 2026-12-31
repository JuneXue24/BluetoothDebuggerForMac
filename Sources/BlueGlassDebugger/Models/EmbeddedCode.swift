import Foundation

// A new reference protocol, NOT a claim about existing SmartLock firmware.
// Total length (LE16), CRC16/MODBUS (LE) over header, length and payload.
enum EmbeddedCode {
    static func config()->BinaryFrameConfig {var c=BinaryFrameConfig();c.dynamic=true;c.lengthOffset=2;c.lengthWidth=2;c.crc = .modbus16;return c}
    static func frame(_ payload:[UInt8])->[UInt8]?{guard payload.count<=4090 else{return nil};let n=payload.count+6;var b:[UInt8]=[0xa5,0x5a,UInt8(n&255),UInt8(n>>8)];b+=payload;let crc=AnalysisCRC.modbus16.checksum(b);b += [UInt8(crc&255),UInt8(crc>>8)];return b}
    static func header(target:STM32Target,usart:String)throws->String{
        guard target.usarts.contains(usart) else{throw EmbeddedError.invalid("目标芯片没有该 USART/UART")}
        return "/* Generated reference only: \(target.rawValue), \(usart). No pin/clock/DMA initialization. */\n" + #"""
#ifndef BG_EMBEDDED_H
#define BG_EMBEDDED_H
#include <stdint.h>
#include <stddef.h>
#define BG_MAX_PAYLOAD 4090u
static inline uint8_t bg_crc8(const uint8_t *p,size_t n){uint8_t r=0;while(n--){r^=*p++;for(unsigned i=0;i<8;i++)r=(uint8_t)((r&128u)?((unsigned)r<<1)^7u:(unsigned)r<<1);}return r;}
static inline uint16_t bg_crc16(const uint8_t *p,size_t n){uint16_t r=0xffffu;while(n--){r^=*p++;for(unsigned i=0;i<8;i++)r=(uint16_t)((r&1u)?(r>>1)^0xa001u:r>>1);}return r;}
static inline uint32_t bg_crc32(const uint8_t *p,size_t n){uint32_t r=0xffffffffu;while(n--){r^=*p++;for(unsigned i=0;i<8;i++)r=(r&1u)?(r>>1)^0xedb88320u:r>>1;}return r^0xffffffffu;}
static inline void bg_u16(uint8_t *p,uint16_t x){p[0]=(uint8_t)x;p[1]=(uint8_t)(x>>8);}
static inline void bg_u32(uint8_t *p,uint32_t x){for(unsigned i=0;i<4;i++)p[i]=(uint8_t)(x>>(8*i));}
/* Non-overlapping buffers. Returns complete frame length, zero on error. */
static inline size_t bg_encode(uint8_t *out,size_t cap,const uint8_t *payload,size_t len){if(!out||(!payload&&len)||len>BG_MAX_PAYLOAD||cap<len+6)return 0;out[0]=0xa5;out[1]=0x5a;bg_u16(out+2,(uint16_t)(len+6));for(size_t i=0;i<len;i++)out[4+i]=payload[i];bg_u16(out+4+len,bg_crc16(out,4+len));return len+6;}
static inline int bg_check(const uint8_t *b,size_t n){return b&&n>=6&&n<=4096&&b[0]==0xa5&&b[1]==0x5a&&((size_t)b[2]+256u*b[3])==n&&bg_crc16(b,n-2)==((uint16_t)b[n-2]|(uint16_t)b[n-1]<<8);}
/* ADC payload: type 0x01, channel count, LE32 sample rate Hz, LE32 sequence,
   LE16 frames (sequence increments once per packet), interleaved LE16 raw ADC counts (0..4095). No voltage claim. */
static inline size_t bg_adc(uint8_t *out,size_t cap,uint8_t channels,uint32_t rate,uint32_t seq,const uint16_t *values,uint16_t frames){if(!out||!values||channels<1||channels>8||!rate||!frames||frames>2039u/channels)return 0;size_t n=(size_t)channels*frames;if(cap<12+2*n)return 0;for(size_t i=0;i<n;i++)if(values[i]>4095)return 0;out[0]=1;out[1]=channels;bg_u32(out+2,rate);bg_u32(out+6,seq);bg_u16(out+10,frames);for(size_t i=0;i<n;i++)bg_u16(out+12+2*i,values[i]);return 12+2*n;}
/* NDJSON numeric telemetry: {"value":-123}\n. No dynamic keys or heap. */
static inline size_t bg_json_value(char *out,size_t cap,int32_t value){char rev[10];size_t n=0,i=0;uint32_t x=value<0?0u-(uint32_t)value:(uint32_t)value;do{rev[n++]=(char)('0'+x%10);x/=10;}while(x);size_t len=9+n+(value<0?1u:0u)+2;if(!out||cap<=len)return 0;const char prefix[]="{\"value\":";for(size_t k=0;k<9;k++)out[i++]=prefix[k];if(value<0)out[i++]='-';while(n)out[i++]=rev[--n];out[i++]='}';out[i++]='\n';out[i]=0;return i;}
/* Board supplies a bounded copy/enqueue function; no hardware registers guessed.
   Driver must retain its own bytes until DMA TC/USART TC and enforce timeout. */
typedef int (*bg_submit_fn)(void *ctx,const uint8_t *bytes,size_t count);
static inline int bg_send_frame(bg_submit_fn submit,void *ctx,uint8_t *scratch,size_t cap,const uint8_t *payload,size_t len){if(!submit)return 0;size_t n=bg_encode(scratch,cap,payload,len);return n?submit(ctx,scratch,n):0;}
#endif
"""# + "\n"
    }
    static func boardGuide(target:STM32Target,usart:String)throws->String{guard target.usarts.contains(usart) else{throw EmbeddedError.invalid("USART 不存在")};return """
# \(target.rawValue) / \(usart) integration checklist
Reference \(target.reference); verify package pinout and board schematic first.
- SPL polling TX: configure RCC, GPIO AF and USART_Init in board BSP; wait for USART_FLAG_TXE with a bounded timeout before USART_SendData; wait for TC before disabling or changing lines. Never block inside ISR.
- DMA TX/RX: select Stream/Channel from the exact target reference manual, not from another STM32. Disable stream and wait until EN clears before reconfiguration; clear flags; set PAR to USART DR, M0AR to a stable buffer, NDTR to byte count; MemoryInc enabled, byte widths; enable USART DMA request. Handle TC/TE/DME/FE, cancel and timeout. DMA TC is not USART TC. RX circular buffer requires producer index and overrun handling; do not read overwritten bytes.
- F407 CCM is not DMA-accessible. F401RE has no CCM. Never assume pin mappings or board clocks.
- FreeRTOS: one transport owner task, bounded queue of copied messages, finite waits, ISR FromISR notification; validate queue results and keep the buffer alive until driver completion. Do not use a blocking UART write in an ISR. Configure priorities per the actual FreeRTOS port.
- `bg_submit_fn` is an application-owned copy/enqueue callback; no BSP or RTOS APIs are synthesized or tested here.
- ADC payload is a NEW reference format, not an existing board protocol. Use exact timer-derived sample rate; counts 0..4095, no assumed Vref.\n
"""}
}
struct ADCReferenceFrame:Equatable {
    let rate:UInt32;let sequence:UInt32;let channels:Int;let frames:Int;let samples:[UInt16]
    static func decode(_ payload:[UInt8])->Self?{guard payload.count>=12,payload[0]==1,(1...8).contains(payload[1]),let rate=ProtocolNumber.unsigned(payload,offset:2,width:4,order:.little),rate>0,let seq=ProtocolNumber.unsigned(payload,offset:6,width:4,order:.little),let frames=ProtocolNumber.unsigned(payload,offset:10,width:2,order:.little),frames>0,frames<=2039/UInt64(payload[1]),payload.count==12+2*Int(frames)*Int(payload[1])else{return nil};let samples=stride(from:12,to:payload.count,by:2).map{UInt16(payload[$0])|UInt16(payload[$0+1])<<8};guard samples.allSatisfy({$0<=4095}) else{return nil};return Self(rate:UInt32(rate),sequence:UInt32(seq),channels:Int(payload[1]),frames:Int(frames),samples:samples)}
}
