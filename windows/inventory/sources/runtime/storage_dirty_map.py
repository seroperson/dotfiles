"""Bounded crash-recovery record for pending NTFS recompression, one bit per member."""
import os
from pathlib import Path
from threading import Lock

class DirtyMap:
    def __init__(self,path:Path,count:int):
        self.guard=Lock();self.path=path;self.count=count
        size=(count+7)//8
        if not path.exists():
            with path.open("xb") as stream:
                stream.write(bytes(size));stream.flush();os.fsync(stream.fileno())
        self.stream=path.open("r+b",buffering=0)
        self.bits=bytearray(self.stream.read())
        if len(self.bits)!=size:
            self.stream.close();raise IOError("invalid maintenance bitmap length")
    def active(self):
        return [idx for idx in range(self.count) if self.bits[idx//8] & (1<<(idx%8))]
    def change(self,idx,enabled):
        with self.guard:
            pos,bit=divmod(idx,8);old=self.bits[pos]
            value=old|(1<<bit) if enabled else old&~(1<<bit)
            if value==old:return
            self.stream.seek(pos)
            if self.stream.write(bytes([value]))!=1:raise IOError("short maintenance bitmap update")
            # A missed clear can only schedule an additional recompression.
            if enabled:os.fsync(self.stream.fileno())
            self.bits[pos]=value
    def close(self):
        os.fsync(self.stream.fileno());self.stream.close()
