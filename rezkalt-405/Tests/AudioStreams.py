"""Reassemble each AAC stream from ISO BMFF offsets and compare with the original fixture packets."""
from pathlib import Path
import hashlib,struct,sys
buf=Path(sys.argv[1]).read_bytes()
def u32(i):return struct.unpack_from('>I',buf,i)[0]
def boxes(start,end):
 while start<end:
  n=u32(start)
  assert 8<=n<=end-start
  yield buf[start+4:start+8],start+8,start+n
  start+=n
def child(parent,kind):
 return next(a for a in boxes(parent[1],parent[2]) if a[0]==kind)
audio=[]
for t in boxes(*child((None,0,len(buf)),b'moov')[1:]):
 if t[0]!=b'trak':continue
 media=child(t,b'mdia')
 handler=child(media,b'hdlr')[1]
 if buf[handler+8:handler+12]!=b'soun':continue
 table=child(child(media,b'minf'),b'stbl')
 offset=child(table,b'co64')[1]
 runs=child(table,b'stsc')[1]
 chunks={u32(runs+8+j*12):u32(runs+12+j*12) for j in range(u32(runs+4))}
 sizes=child(table,b'stsz')[1]
 assert u32(sizes+4)==0
 digest=hashlib.sha256()
 count=0
 per=0
 for i in range(u32(offset+4)):
  pos=struct.unpack_from('>Q',buf,offset+8+i*8)[0]
  per=chunks.get(i+1,per)
  for _ in range(per):
   n=u32(sizes+12+count*4)
   assert n>0 and pos+n<=len(buf)
   digest.update(buf[pos:pos+n])
   count+=1
   pos+=n
 assert count==u32(sizes+8) and count>0
 audio.append(digest.hexdigest())
expected=Path("Tests/Media/audio.sha256").read_text().split()
assert len(audio)==2 and len(set(audio))==2 and audio==expected,(audio,expected)
print("PASS Both output AAC streams match independent source packets byte for byte")
