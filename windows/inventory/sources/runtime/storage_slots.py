"""Immutable permutation of logical MiB units for physically sequential migration."""
from array import array
import hashlib,sys
from pathlib import Path
UNIT=1<<20
class SlotMap:
    def __init__(self,logical_to_slot):
        n=len(logical_to_slot)
        if sys.byteorder!="little" or not n or logical_to_slot.typecode!="I" or logical_to_slot.itemsize!=4:raise ValueError("expected little-endian uint32 table")
        seen=bytearray(n)
        for value in logical_to_slot:
            if value>=n or seen[value]:raise ValueError("not a permutation")
            seen[value]=1
        self.entries=logical_to_slot
        self.digest=hashlib.sha256(logical_to_slot).hexdigest()
    @classmethod
    def from_source(cls,physical):
        seq=sorted((p,i) for i,p in enumerate(physical) if p)
        if any(a[0]==b[0] for a,b in zip(seq,seq[1:])):raise ValueError("duplicate source location")
        order=[i for _,i in seq];order.extend(i for i,p in enumerate(physical) if not p)
        entries=array("I",[0])*len(physical)
        for n,i in enumerate(order):entries[i]=n
        return cls(entries)
    @classmethod
    def load(cls,path,expected,capacity):
        raw=Path(path).read_bytes()
        if len(raw)!=4*(capacity//UNIT) or hashlib.sha256(raw).hexdigest()!=expected:raise IOError("mapping checksum or geometry mismatch")
        values=array("I");values.frombytes(raw);return cls(values)
    def span(self,offset,length):
        logical,intra=divmod(offset,UNIT)
        return self.entries[logical]*UNIT+intra,min(length,UNIT-intra)
