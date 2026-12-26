"""Feed the actual register read function calendar samples and bus faults."""
from pathlib import Path
import tempfile, subprocess
source=(Path(__file__).resolve().parents[1] / 'backport/drivers/soc/mediatek/m2-mt6330-lp.c').read_text()
fn=source[source.index('static int m2_read_time'):source.index('static const struct rtc_class_ops')]
test=r'''
#include <stdint.h>
#include <time.h>
#include <assert.h>
#include <errno.h>
typedef uint8_t u8;
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(x[0]))
#define device dev_stub
#define spmi_device dev_stub
#define to_spmi_device(x) (x)
#define rtc_time tm
struct dev_stub { int tick, fault, calls; u8 reg[7]; };
static int spmi_ext_register_readl(struct dev_stub *d,int a,u8 *v,int n){
 int i=(a-0x592)/2;
 assert(a>=0x592 && a<=0x59e && !(a&1) && n==1);
 d->calls++;
 if (d->fault) return -EIO;
 *v=d->reg[i];
 if (!(d->calls%8) && d->tick>0){ (*v)++; d->tick--; }
 return 0;
}
static time_t rtc_tm_to_time64(struct tm *t){ return timegm(t); }
static void rtc_time64_to_tm(time_t v,struct tm *t){ gmtime_r(&v,t); }
static int rtc_valid_tm(struct tm *t){
 struct tm copy=*t;
 timegm(&copy);
 return copy.tm_mday!=t->tm_mday || copy.tm_mon!=t->tm_mon || copy.tm_sec!=t->tm_sec;
}
'''
main=r'''
int main(void){
 struct dev_stub d={.reg={47,34,18,25,1,12,58}};
 struct tm t={0};
 assert(!m2_read_time(&d,&t));
 assert(t.tm_year==126 && t.tm_mon==11 && t.tm_mday==25 && t.tm_wday==5 && t.tm_sec==47);
 d.tick=1; d.calls=0;
 assert(!m2_read_time(&d,&t) && d.calls==16);
 d.tick=3;
 assert(m2_read_time(&d,&t)==-EAGAIN);
 d.reg[5]=2;d.reg[3]=29;
 assert(m2_read_time(&d,&t)==-EINVAL);
 d.reg[6]=56;
 assert(!m2_read_time(&d,&t));
 d.fault=1;
 assert(m2_read_time(&d,&t)==-EIO);
}
'''
with tempfile.TemporaryDirectory() as d:
 exe=d+'/test'
 subprocess.run(['cc','-x','c','-Wall','-Werror','-o',exe,'-'],input=test+fn+main,text=True,check=True)
 subprocess.run([exe],check=True)
 print('PASS MT6330 sample, weekday, rollover retry, unstable clock, leap day, SPMI fault')
