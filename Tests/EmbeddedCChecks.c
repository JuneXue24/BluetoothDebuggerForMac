#include <stdio.h>
#include <assert.h>
#include <string.h>
#include <limits.h>
#include "bg_embedded.h"
static void compare(const char *path,const uint8_t *p,size_t n){uint8_t b[4096];FILE *f=fopen(path,"rb");assert(f);size_t m=fread(b,1,sizeof b,f);assert(!ferror(f));fclose(f);assert(n==m&&!memcmp(p,b,n));}
static int submit(void *ctx,const uint8_t *p,size_t n){*(size_t*)ctx=n;return bg_check(p,n);}
int main(int argc,char **argv){assert(argc==3);const uint8_t text[]="123456789";assert(bg_crc8(text,9)==0xf4);assert(bg_crc16(text,9)==0x4b37);assert(bg_crc32(text,9)==0xcbf43926u);uint8_t b[4096],p[]={1,2,3};size_t n=bg_encode(b,sizeof b,p,sizeof p);assert(n==9&&bg_check(b,n));compare(argv[1],b,n);b[4]^=1;assert(!bg_check(b,n));assert(!bg_encode(b,8,p,3));assert(!bg_encode(b,sizeof b,p,4091));size_t submitted=0;assert(bg_send_frame(submit,&submitted,b,sizeof b,p,3)&&submitted==9);uint16_t a[]={0,4095,1,2};n=bg_adc(b,sizeof b,2,1000,7,a,2);assert(n==20);compare(argv[2],b,n);a[1]=4096;assert(!bg_adc(b,sizeof b,2,1000,7,a,2));char out[32];assert(bg_json_value(out,sizeof out,INT32_MIN)==22);assert(!strcmp(out,"{\"value\":-2147483648}\n"));assert(!bg_json_value(out,5,1));assert(bg_json_value(out,sizeof out,0)==12);assert(!strcmp(out,"{\"value\":0}\n"));puts("C99 CRC, binary frame, ADC, NDJSON, callback, bounds and Swift byte-for-byte checks PASS");return 0;}
