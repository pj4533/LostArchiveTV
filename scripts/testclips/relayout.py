"""Rewrites an MP4 or MOV without touching its pictures: order of index and data, how sound and picture chunks are mixed,
and the kinds of damage that real uploads have.
relayout.py in out [--index front|end|none] [--chunks keep|split|soundfirst|SECONDS]
relayout.py in out --keep-end SHARE     only the last part of the file arrived
relayout.py in out --error-page BYTES   a web page was written over the start
relayout.py in out --length FACTOR      the index states another length than the data holds"""
import sys,struct,array
def boxes(b,o=0,e=None):
    e=len(b) if e is None else e
    while o+8<=e:
        n,k=struct.unpack('>I4s',b[o:o+8]); h=8
        if n==1: n=struct.unpack('>Q',b[o+8:o+16])[0]; h=16
        if n==0: n=e-o
        if n<h: return
        yield k.decode('latin1'),o+h,min(o+n,e),n
        o+=n
def find(b,path,o=0,e=None):
    for k,s,x,_ in boxes(b,o,e):
        if k==path[0]:
            if len(path)==1: return s,x
            r=find(b,path[1:],s,x)
            if r: return r
def u32(b,s,n): a=array.array('I',b[s:s+4*n]); a.byteswap(); return a
def relayout(src,dst,index='front',chunks='keep'):
    b=bytearray(open(src,'rb').read()); top=[(k,s,e,n) for k,s,e,n in boxes(b)]
    ft=next(bytes(b[e-n:e]) for k,s,e,n in top if k=='ftyp'); k,ms,me,mn=next(t for t in top if t[0]=='moov'); moov=bytearray(b[me-mn:me])
    m=find(moov,['moov']); T=[]
    for k,s,e,_ in list(boxes(moov,*m)):
        if k!='trak': continue
        g=lambda *p:find(moov,p,s,e)
        md=g('mdia','mdhd'); ts=struct.unpack('>I',moov[md[0]+(20 if moov[md[0]] else 12):][:4])[0]
        kind=bytes(moov[g('mdia','hdlr')[0]+8:][:4]); st=g('mdia','minf','stbl'); f=lambda k:find(moov,[k],*st)
        x=f('stsz'); fix,n=struct.unpack('>II',moov[x[0]+4:x[0]+12]); z=[fix]*n if fix else list(u32(moov,x[0]+12,n))
        c=f('stco'); nc=struct.unpack('>I',moov[c[0]+4:c[0]+8])[0]; off=u32(moov,c[0]+8,nc)
        sc=f('stsc'); ns=struct.unpack('>I',moov[sc[0]+4:sc[0]+8])[0]; tr=u32(moov,sc[0]+8,ns*3)
        tt=f('stts'); nt=struct.unpack('>I',moov[tt[0]+4:tt[0]+8])[0]; a=u32(moov,tt[0]+8,nt*2); times=[];t=0
        for i in range(nt):
            for _ in range(a[2*i]): times.append(t/ts); t+=a[2*i+1]
        si=j=0;per=0
        for q in range(nc):
            while j<ns and tr[3*j]-1<=q: per=tr[3*j+1]; j+=1
            T.append((times[si],kind,off[q],sum(z[si:si+per]),c[0]+8+4*q)); si+=per
    if chunks=='keep': T.sort(key=lambda t:t[2])
    elif chunks=='split': T.sort(key=lambda t:(t[1]!=b'vide',t[0]))
    elif chunks=='soundfirst': T.sort(key=lambda t:(t[1]==b'vide',t[0]))
    else: T.sort(key=lambda t:(int(t[0]//float(chunks)),t[1]!=b'vide',t[0]))
    base=len(ft)+(len(moov) if index=='front' else 0)+8; data=bytearray()
    for _,_,o,n,p in T:
        struct.pack_into('>I',moov,p,base+len(data)); data+=b[o:o+n]
    mdat=struct.pack('>I4s',len(data)+8,b'mdat')+data
    open(dst,'wb').write(ft+{'front':bytes(moov)+mdat,'end':mdat+bytes(moov),'none':mdat}[index])
def keep_end(src,dst,share):
    """The index is at the end and survives. Its positions still count from the start of the whole file."""
    b=open(src,'rb').read(); index=b.rindex(b'moov')-4; assert b.index(b'mdat')<index
    open(dst,'wb').write(b[int(index*(1-share)):])
def error_page(src,dst,count):
    b=open(src,'rb').read(); assert b.rindex(b'moov')>count
    page=b'<!DOCTYPE HTML PUBLIC "-//IETF//DTD HTML 2.0//EN">\n<html><head><title>503 Service Unavailable</title></head><body>\n'
    open(dst,'wb').write(page.ljust(count,b' ')[:count]+b[count:])
def length(src,dst,factor):
    """Only the headers of the film and of its tracks. The samples and their times stay as they are."""
    b=bytearray(open(src,'rb').read()); m=find(b,['moov'])
    def stretch(s,at32,at64):
        wide=b[s]==1; at=s+(at64 if wide else at32); kind='>Q' if wide else '>I'
        struct.pack_into(kind,b,at,round(struct.unpack_from(kind,b,at)[0]*factor))
    stretch(find(b,['mvhd'],*m)[0],16,24)
    for k,s,e,_ in list(boxes(b,*m)):
        if k!='trak': continue
        stretch(find(b,['tkhd'],s,e)[0],20,28); stretch(find(b,['mdia','mdhd'],s,e)[0],16,24)
        edits=find(b,['edts','elst'],s,e)
        if edits:
            assert b[edits[0]]==0 and struct.unpack_from('>I',b,edits[0]+4)[0]==1
            struct.pack_into('>I',b,edits[0]+8,round(struct.unpack_from('>I',b,edits[0]+8)[0]*factor))
    open(dst,'wb').write(b)
if __name__=='__main__':
    o=dict(zip(sys.argv[3::2],sys.argv[4::2])); src,dst=sys.argv[1],sys.argv[2]
    if '--keep-end' in o: keep_end(src,dst,float(o['--keep-end']))
    elif '--error-page' in o: error_page(src,dst,int(o['--error-page']))
    elif '--length' in o: length(src,dst,float(o['--length']))
    else: relayout(src,dst,o.get('--index','front'),o.get('--chunks','keep'))
