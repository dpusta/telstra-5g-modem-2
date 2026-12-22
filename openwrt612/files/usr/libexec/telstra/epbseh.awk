# SPDX-License-Identifier: GPL-2.0-only
# EPBSEH uses little-endian 32-bit words printed as big-endian hex.
function fail() { exit 1 }
function unpack(group, str, caps,   i,j,c,bit,b) {
    for (i=0;i<length(str);i++) {
        c=index(hex,substr(str,i+1,1))-1
        if(c<0) fail()
        for (j=0;j<4;j++) {
            bit=int(i/8)*32+(7-i%8)*4+j
            b=group=="2g"?gsm[bit]:bit+1
            if (b!="") idx[group,b]=bit
            if (int(c/(2^j))%2) {
                if (b=="") fail()
                if (caps) sup[group,b]=1
                else {
                    if (!sup[group,b]) fail()
                    active[group,b]=1
                }
            }
        }
    }
}
function encode(group, width,    i,b,x,s) {
    for(i=0;i<width;i++) {
        x=0
        for(j=0;j<4;j++) {
            b=int(i/8)*32+(7-i%8)*4+j
            if (selected[group,b]) x+=2^j
        }
        s=s substr(hex,x+1,1)
    }
    return s
}
function show(group, suffix,    i,b,s,a) {
    for(i=0;i<96;i++) {
        b=group=="2g"?gsm[i]:i+1
        if(!sup[group,b]) continue
        s=s (s?",":"") "{\"band\":" b "}"
        if(active[group,b]) a=a (a?",":"") b
    }
    if (s!="") printf ",\"supported%s\":[%s],\"enabled%s\":[%s]",suffix,s,suffix,a
}
BEGIN {
    hex="0123456789ABCDEF"
    gsm[1]=900; gsm[3]=1800; gsm[4]=1900; gsm[7]=850
    split("2g 3g lte nsa",groups)
    if(split(ENVIRON["ALL"],all)!=4 || split(ENVIRON["CUR"],cur)!=4) fail()
    for(k=1;k<=4;k++) {
        g=groups[k]; known[g]=k
        unpack(g,all[k],1); unpack(g,cur[k],0)
    }
    if(ENVIRON["VIEW"]=="1") {
        show("2g","2g");show("3g","3g");show("lte","");show("nsa","5gnsa")
        exit
    }
    if(ARGC<2) fail()
    for(arg=1;arg<ARGC;arg++) {
        if(split(ARGV[arg],pair,"=")!=2) fail()
        g=pair[1]; k=known[g]
        if(!k || seen[g]++) fail()
        if(pair[2]=="default") {cur[k]=all[k];continue}
        count=split(pair[2],bands," ")
        if(!count) fail()
        for(i=1;i<=count;i++) {
            b=bands[i]
            if(b !~ /^[1-9][0-9]*$/ || !sup[g,b]) fail()
            selected[g,idx[g,b]]=1
        }
        cur[k]=encode(g,length(all[k]))
    }
    print cur[1],cur[2],cur[3],cur[4]
    exit
}
