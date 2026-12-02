"""Host representation of an 8 MiB logical member, compacted at 4 KiB resolution."""
import ctypes
import hashlib
import msvcrt
import os
import struct
from pathlib import Path
from ctypes import wintypes

SECTOR = 4096
SIZE = 8 << 20
TILE = 65536
ZERO = bytes(SECTOR)
ZERO_TILE = bytes(TILE)
MAGIC = b"ARCHMAP1"
HEADER = 8 + 4 + 256 + 32
api = ctypes.WinDLL("kernel32", use_last_error=True)
api.MoveFileExW.argtypes = [wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD]
api.DeviceIoControl.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(wintypes.DWORD), ctypes.c_void_p]

def control(f, code, data):
    returned = wintypes.DWORD()
    if not api.DeviceIoControl(msvcrt.get_osfhandle(f.fileno()), code, data, len(data), None, 0, ctypes.byref(returned), None):
        raise ctypes.WinError(ctypes.get_last_error())

def shared_reader(path):
    api.CreateFileW.argtypes = [wintypes.LPCWSTR,wintypes.DWORD,wintypes.DWORD,ctypes.c_void_p,wintypes.DWORD,wintypes.DWORD,wintypes.HANDLE]
    api.CreateFileW.restype = wintypes.HANDLE
    handle = api.CreateFileW(str(path),0x80000000,7,None,3,0x80,None)
    if handle == wintypes.HANDLE(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    return os.fdopen(msvcrt.open_osfhandle(handle,os.O_RDONLY|os.O_BINARY),"rb",buffering=0)

def has_allocated_range(f, offset, length):
    query = struct.pack("<qq", offset, length)
    first = ctypes.create_string_buffer(16)
    returned = wintypes.DWORD()
    handle = wintypes.HANDLE(msvcrt.get_osfhandle(f.fileno()))
    if not api.DeviceIoControl(handle, 0x940cf, query, len(query), first, len(first),
                              ctypes.byref(returned), None):
        error = ctypes.get_last_error()
        if error == 234:  # Additional allocated ranges follow the first.
            return True
        raise ctypes.WinError(error)
    return returned.value != 0

def bitmap(f, idx):
    length = os.fstat(f.fileno()).st_size
    if length == SIZE:
        return None
    f.seek(0)
    head = f.read(HEADER)
    if len(head) != HEADER or head[:12] != MAGIC + struct.pack("<I", idx) or hashlib.sha256(head[:-32]).digest() != head[-32:]:
        raise IOError("invalid packed storage header")
    bits = int.from_bytes(head[12:-32], "little")
    if length != HEADER + bits.bit_count() * SECTOR:
        raise IOError("short packed storage member")
    return bits

def read(f, bits, offset, length):
    if bits is None:
        f.seek(offset)
        data = f.read(length)
        if len(data) != length:
            raise IOError("short raw member")
        return data
    first = offset // SECTOR
    sectors = (offset % SECTOR + length + SECTOR - 1) // SECTOR
    present = (bits >> first) & ((1 << sectors) - 1)
    f.seek(HEADER + (bits & ((1 << first) - 1)).bit_count() * SECTOR)
    size = present.bit_count() * SECTOR
    data = f.read(size)
    if len(data) != size:
        raise IOError("short packed data")
    if present.bit_count() == sectors:
        within = offset % SECTOR
        return data[within:within+length]
    result = bytearray(sectors * SECTOR)
    cursor = 0
    while present:
        lowest = present & -present
        pos = (lowest.bit_length() - 1) * SECTOR
        result[pos:pos + SECTOR] = data[cursor:cursor + SECTOR]
        present ^= lowest
        cursor += SECTOR
    start = offset % SECTOR
    return bytes(memoryview(result)[start:start + length])

def publish(path, idx, payload, bits, staging):
    staging.mkdir(exist_ok=True)
    temp = staging / f"{idx:x}.pending"
    with temp.open("w+b", buffering=0) as out:
        control(out, 0x9c040, b"\0\0")
        if bits is None:
            control(out, 0x900c4, b"")
            # Windows CRT extension writes zero bytes and allocates the entire file.
            end=ctypes.c_longlong(SIZE)
            handle=wintypes.HANDLE(msvcrt.get_osfhandle(out.fileno()))
            if not api.SetFileInformationByHandle(handle,6,ctypes.byref(end),ctypes.sizeof(end)):
                raise ctypes.WinError(ctypes.get_last_error())
            for offset in range(0, SIZE, TILE):
                tile = payload[offset:offset+TILE]
                if tile != ZERO_TILE:
                    out.seek(offset)
                    if out.write(tile) != TILE:
                        raise IOError("short expansion")
        else:
            head = MAGIC + struct.pack("<I", idx) + bits.to_bytes(256, "little")
            blocks = [head, hashlib.sha256(head).digest()]
            remaining = bits
            while remaining:
                lowest = remaining & -remaining
                offset = (lowest.bit_length() - 1) * SECTOR
                blocks.append(memoryview(payload)[offset:offset+SECTOR])
                remaining ^= lowest
            data = b"".join(blocks)
            if out.write(data) != len(data):
                raise IOError("short packed write")
        os.fsync(out.fileno())
        if read(out, bitmap(out, idx), 0, SIZE) != payload:
            raise IOError("atomic storage conversion readback failed")
    if not api.MoveFileExW(str(temp), str(path), 9):
        raise ctypes.WinError(ctypes.get_last_error())

def expand(path, idx, staging):
    with path.open("rb", buffering=0) as f:
        bits = bitmap(f, idx)
        if bits is None:
            return
        payload = read(f, bits, 0, SIZE)
    publish(path, idx, payload, None, staging)

def normalize(path, idx, staging):
    with path.open("r+b", buffering=0) as f:
        original = bitmap(f, idx)
        payload = read(f, original, 0, SIZE)
        bits = 0
        tiles = 0
        zero_start = None
        for off in range(0, SIZE, TILE):
            tile = payload[off:off+TILE]
            if tile == ZERO_TILE:
                if zero_start is None:
                    zero_start = off
                continue
            if zero_start is not None and original is None:
                control(f, 0x980c8, struct.pack("<qq", zero_start, off))
                zero_start = None
            tiles += 1
            for sub in range(0, TILE, SECTOR):
                if tile[sub:sub+SECTOR] != ZERO:
                    bits |= 1 << ((off + sub) // SECTOR)
        if zero_start is not None and original is None:
            control(f, 0x980c8, struct.pack("<qq", zero_start, SIZE))
        os.fsync(f.fileno())
    compact = (1 + bits.bit_count()) * SECTOR < tiles * TILE
    desired = bits if compact else None
    if desired != original:
        publish(path, idx, payload, desired, staging)
