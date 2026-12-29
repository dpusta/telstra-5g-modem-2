"""Replay sparse RX sequence numbers with the external mt76 helper on the host."""
from pathlib import Path
import subprocess
import tempfile

patch = Path(__file__).with_name('mt76-med.patch').read_text()
start = patch.index('+void mt76_rx_aggr_dedup(')
end = patch.index('\n+}', start) + len('\n+}')
helper = ''.join(line[1:] + '\n' for line in patch[start:end].splitlines())
stub = r"""
#define IEEE80211_QOS_CTL_TID_MASK 0x0f
#define IEEE80211_QOS_CTL_ACK_POLICY_MASK 0x60
#define IEEE80211_QOS_CTL_ACK_POLICY_NOACK 0x20
#include <stdint.h>
#include <stdbool.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
struct mt76_rx_tid { u16 seen[256]; u32 seen_time[256]; bool stopped, translated;};
struct mt76_wcid {struct mt76_rx_tid *aggr[16];};
struct mt76_rx_status { struct mt76_wcid *wcid; u8 qos_ctl; u16 seqno; bool aggr,retry; u32 flag; };
struct sk_buff {struct mt76_rx_status cb[1];};
struct sk_buff_head {int accepted;};
#define RX_FLAG_DUP_VALIDATED 1u
#define BIT(n) (1u<<(n))
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(x[0]))
#define dev_kfree_skb(s) ((void)0)
#define __skb_queue_tail(q,s) ((q)->accepted++)
#define wcid_to_sta(w) (w)
#define spin_lock_bh(p) ((void)0)
#define spin_unlock_bh(p) ((void)0)
#define rcu_dereference(p) (p)
#define time_after32(a,b) ((int32_t)((b)-(a))<0)
static u32 jiffies;
"""
tests = r"""
static struct mt76_rx_tid tid;
static struct mt76_wcid station={.aggr={&tid}};
static int frame(unsigned int seq, u32 tick, bool retry) {
    struct sk_buff_head q={0};
    struct sk_buff skb={.cb={{.wcid=&station,.seqno=seq&4095,.aggr=true, .retry=retry}}};
    jiffies=tick;
    mt76_rx_aggr_dedup(&skb,&q);
    return q.accepted;
}
#define receive(s,t) frame(s,t,false)
int main(void) {
    assert(receive(0,0)); assert(!frame(0,1,true));
    assert(receive(0,2+HZ/20));
    assert(receive(4095,100)); assert(receive(0,100));
    assert(receive(42,UINT32_MAX-1)); assert(!frame(42,1,true));
    puts("PASS immediate retry, expiry, 4095 -> 0, tick rollover");
    memset(&tid,0,sizeof(tid));
    for (int i=0;i<=4096;i++) assert(receive(i,100+i/512));
    puts("PASS full sequence wrap with all frames delivered to host");
    memset(&tid,0,sizeof(tid));
    assert(receive(17,100));
    /* Only these two samples reach Linux. 4095 intermediate SNs went to PPE. */
    int second=receive(17+4096,100+HZ/25);
    assert(second);
    assert(!frame(17,100+HZ/25+1,true));
    memset(&tid,0,sizeof(tid));
    assert(frame(79,20,true));
    assert(!frame(79,20+HZ/20,true));
    assert(frame(79,21+HZ/20,true));
    assert(frame(79,21+HZ/20,false));
    assert(frame(79+64,21+HZ/20,true));
    assert(!frame(79,22+HZ/20,true));
    memset(&tid,0,sizeof(tid));
    for (int i=0;i<256;i++) assert(receive(3800+i,50));
    for (int i=0;i<256;i++) assert(!frame(3800+i,51,true));
    assert(tid.translated);
    tid.stopped=true;
    assert(frame(79+64,21+HZ/20,true));
    puts("PASS retry bit, full hidden wrap, non-refreshing timeout, alias and stopped TID");
    return 0;
}
"""

with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / 'rx'
    for hz in (100, 250, 1000):
        subprocess.run(['cc', f'-DHZ={hz}', '-std=c11', '-Wall', '-Werror', '-x', 'c',
                        '-o', exe, '-'], input=stub + helper + tests, check=True, text=True)
        subprocess.run([exe], check=True)
