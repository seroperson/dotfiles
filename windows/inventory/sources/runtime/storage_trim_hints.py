from array import array
from bisect import bisect_left
from collections import OrderedDict
import hashlib,hmac,os,re,threading,time
from pathlib import Path

class TrimHints:
    def __init__(self,bitmap_blocks,group_bytes,capacity):
        if len(bitmap_blocks)!=(capacity+group_bytes-1)//group_bytes or len(set(bitmap_blocks))!=len(bitmap_blocks):
            raise ValueError("incorrect block group table")
        self.owner={block*4096:i for i,block in enumerate(bitmap_blocks)}
        self.offsets=sorted(self.owner)
        if self.offsets[0]<0 or self.offsets[-1]+4096>capacity:raise ValueError("invalid bitmap location")
        self.group_bytes=group_bytes
        self.last_write=0.0
        self.freed=OrderedDict();self.written=OrderedDict();self.lock=threading.Lock()
    def observe(self,logical,buf,f,within):
        n=len(buf);hits=[]
        i=bisect_left(self.offsets,logical)
        while i<len(self.offsets) and self.offsets[i]<logical+n:
            rel=self.offsets[i]-logical
            if rel+4096>n:raise ValueError("partial bitmap record")
            f.seek(within+rel);previous=f.read(4096)
            if len(previous)!=4096:raise IOError("bitmap short read")
            if int.from_bytes(previous,"little")&~int.from_bytes(buf[rel:rel+4096],"little"):
                hits.append(self.owner[logical+rel])
            i+=1
        f.seek(within)
        with self.lock:
            self.last_write=time.monotonic()
            for g in hits:self.freed[g]=None
            for g in range(logical//self.group_bytes,(logical+n-1)//self.group_bytes+1):
                self.written.setdefault(g,None)
    def poll(self,store,key):
        path=store/"trim.poll"
        if not path.exists():return
        try:
            with path.open("rb") as f:fields=f.read(128).decode("ascii").split()
            if len(fields)!=2:raise ValueError("invalid trim poll")
            nonce,signature=fields
            if not re.fullmatch("[0-9a-f]{32}",nonce):raise ValueError("invalid trim nonce")
            if not hmac.compare_digest(signature,hmac.digest(key,("trim "+nonce).encode(),"sha256").hex()):raise ValueError("invalid trim signature")
            with self.lock:
                # Under write load, prioritize observed frees; probing newly written
                # groups can send unrelated fragmented discards through the build queue.
                busy=time.monotonic()-self.last_write<5
                budget=2 if busy else 8
                groups=list(self.freed)[:budget]
                if not busy:
                    groups.extend(g for g in list(self.written)[:budget] if g not in groups)
                    groups=groups[:budget]
                result=nonce+" "+(",".join(map(str,groups)) or "-")
                signature=hmac.digest(key,("ranges "+result).encode(),"sha256").hex()
                tmp=store/"trim.reply.tmp";tmp.write_text(result+" "+signature);tmp.replace(store/"trim.reply")
                for g in groups:self.freed.pop(g,None);self.written.pop(g,None)
        except ValueError:
            pass
        except (PermissionError,FileNotFoundError):
            # Keep a valid poll pending if an open guest handle prevents publishing.
            return
        path.unlink(missing_ok=True)
