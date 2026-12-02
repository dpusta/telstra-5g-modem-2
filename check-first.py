# Build-time proof for the "first MiB" order: in [F, CUT) the new image may only hold unused space or ext4 backup superblocks.
import struct,sys,subprocess,re
I,F,CUT=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]); B=1<<20; d=open(I,"rb").read()
U=struct.unpack_from("<Q",d,40)[0]; OFF=(U+65535)//65536*65536; 
sb=d[OFF+1024:OFF+2048]; bc,=struct.unpack_from("<I",sb,4); lbs,=struct.unpack_from("<I",sb,24); bpg,=struct.unpack_from("<I",sb,32); bs=1024<<lbs; first,=struct.unpack_from("<I",sb,20)
ng=(bc-first+bpg-1)//bpg; back={g for g in range(1,ng) if g in(1,) or any(g==b**k for b in(3,5,7) for k in range(1,12))}
rg,=struct.unpack_from("<H",sb,0xce)   # reserved descriptor blocks (for resizing)
allowed=[(OFF+(first+g*bpg)*bs, OFF+(first+g*bpg+2+rg)*bs) for g in back]   # backup superblock, its descriptor block and reserved blocks: only used for repairs
bad=[]
for o in range(F*B,CUT*B,4096):
    blk=d[o:o+4096]
    for q in range(o,o+4096,bs):
        if any(d[q:q+bs]) and not any(a<=q<b for a,b in allowed): bad.append(q)
out=subprocess.run(["sh","-c",f"dd if={I} bs=65536 skip={OFF//65536} 2>/dev/null > /tmp/cf.img; dumpe2fs /tmp/cf.img 2>/dev/null"],capture_output=True,text=True).stdout
meta=[int(x)*bs+OFF for x in re.findall(r"(?:Block bitmap|Inode bitmap) at (\d+)",out)]+[y for a,b in re.findall(r"Inode table at (\d+)-(\d+)",out) for y in(int(a)*bs+OFF,int(b)*bs+OFF)]+[(int(a)*bs+OFF) for a in re.findall(r"Primary superblock at (\d+)",out)]
jr=re.search(r"Journal backup",out); used=[m for m in meta if F*B<=m<CUT*B]; under=[m for m in meta if m<F*B]
if not under: print('control failed: no metadata found below F'); sys.exit(2)
print(f"settings at {OFF}, block size {bs}, groups {ng}; unexpected data in [{F},{CUT}) MiB: {len(bad)} blocks; bitmaps/inode tables inside that range: {len(used)}")
sys.exit(0 if not bad and not used else 1)
