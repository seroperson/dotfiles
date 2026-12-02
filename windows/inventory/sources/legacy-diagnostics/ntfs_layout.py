import ctypes as c, msvcrt,struct,os,collections
from pathlib import Path
p=Path(r'D:\WSL\archlinux\ext4.vhdx')
M=1<<20
def extents(f):
 k=c.WinDLL('kernel32',use_last_error=True);vcn=0
 while True:
  buf=c.create_string_buffer(8*M);n=c.c_uint32()
  ok=k.DeviceIoControl(c.c_void_p(msvcrt.get_osfhandle(f.fileno())),0x90073,c.byref(c.c_longlong(vcn)),8,buf,len(buf),c.byref(n),None)
  if not ok and c.get_last_error()!=234:raise c.WinError(c.get_last_error())
  count,base=struct.unpack_from('<I4xq',buf)
  for i in range(count):
   end,lcn=struct.unpack_from('<qq',buf,16+16*i)
   yield base,end,lcn
   base=end
  if ok:break
  vcn=base
if __name__=='__main__':
 with p.open('rb') as f:
  e=list(extents(f));print('extents',len(e),'holes',sum(l<0 for a,b,l in e),'clusters',e[-1][1],'bytes per cluster',p.stat().st_size/e[-1][1])
  hist=collections.Counter((b-a).bit_length() for a,b,l in e if l>=0);print(sorted(hist.items()))
