"""Windowless per-user supervisor for an enrolled WSL block store."""
from array import array
import argparse
import ctypes
from ctypes import wintypes
import hashlib
import hmac
import json
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
import threading
from uuid import UUID

sys.path.insert(0,str(Path(__file__).resolve().parent))
from native_kernel_backend import Host, member_size
import storage_member as members
from storage_slots import SlotMap, UNIT
from storage_trim_hints import TrimHints

def configuration(path):
    spec=json.loads(path.read_text(encoding="utf-8-sig"))
    capacity=spec["capacity"]
    if spec["version"]!=1 or capacity%member_size or not 192*UNIT<=capacity<=1<<40:
        raise ValueError("unsupported store geometry")
    if not re.fullmatch(r"(arch-store|systemd-lab|reconnect-lab)-[a-f0-9]{32}",spec["identity"]):
        raise ValueError("invalid storage identity")
    store=Path(spec["directory"]).resolve(strict=True)
    if store.drive.upper()!="D:" or getattr(store.stat(follow_symlinks=False),"st_file_attributes",0)&stat.FILE_ATTRIBUTE_REPARSE_POINT:
        raise ValueError("invalid storage directory")
    return spec,store

def verify_inventory(spec,store):
    count=spec["capacity"]//member_size
    for base in range(0,count,256):
        directory=store/f"{base//256:03x}"
        if directory.stat(follow_symlinks=False).st_file_attributes&stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise IOError("unexpected reparse directory")
        required={f"{i:02x}.bin" for i in range(min(256,count-base))}
        with os.scandir(directory) as children:
            for item in children:
                info=item.stat(follow_symlinks=False)
                if item.name not in required or not stat.S_ISREG(info.st_mode) or info.st_file_attributes&stat.FILE_ATTRIBUTE_REPARSE_POINT:
                    raise IOError("unexpected backing member "+item.path)
                if info.st_size!=member_size:
                    with members.shared_reader(item.path) as f:
                        members.bitmap(f,base+int(item.name[:2],16))
                required.remove(item.name)
        if required:raise IOError("missing backing member")

def inventory_binding(path,store):
    info=store.stat()
    return [info.st_dev,info.st_ino,hashlib.sha256((store/"ready.json").read_bytes()).hexdigest(),
            hashlib.sha256(path.read_bytes()).hexdigest(),(store/"worker-generation").read_text()]

def consume_inventory_receipt(path,spec,store):
    receipt=path.parent/"planned-worker-handoff.json"
    try:
        raw=receipt.read_bytes()
        receipt.unlink()
    except FileNotFoundError:
        return False
    try:
        envelope=json.loads(raw)
        body=envelope["body"].encode("ascii")
        key=(path.parent/"control.key").read_bytes()
        if not hmac.compare_digest(hmac.digest(key,b"inventory "+body,"sha256").hex(),envelope["signature"]):
            return False
        value=json.loads(body)
        return (0<=time.monotonic()-value["checked_at"]<=30 and
                value["identity"]==spec["identity"] and value["binding"]==inventory_binding(path,store))
    except (OSError,ValueError,TypeError,KeyError):
        return False

def verify(path,planned=False):
    spec,store=configuration(path)
    seal=json.loads((store/"ready.json").read_text())
    for key in ("version","identity","capacity","geometry_hash","filesystem_uuid"):
        if spec[key]!=seal[key]:raise IOError("incorrect enrollment for "+key)
    table=SlotMap.load(path.parent/"slots.bin",spec["geometry_hash"],spec["capacity"])
    if not (planned and consume_inventory_receipt(path,spec,store)):
        verify_inventory(spec,store)
    slot=table.entries[0];idx,within=divmod(slot,8)
    with members.shared_reader(store/f"{idx//256:03x}"/f"{idx%256:02x}.bin") as f:
        sb=members.read(f,members.bitmap(f,idx),within*UNIT+1024,128)
    if sb[56:58]!=b"\x53\xef" or str(UUID(bytes=sb[104:120]))!=spec["filesystem_uuid"]:
        raise IOError("ext4 identity mismatch")
    secret=(path.parent/"control.key").read_bytes()
    if len(secret)!=32:raise IOError("invalid authentication key")
    hints=None
    if "bitmap_hash" in spec:
        if seal.get("bitmap_hash")!=spec["bitmap_hash"] or seal.get("group_bytes")!=spec.get("group_bytes"):raise IOError("unmatched trim metadata")
        raw=(path.parent/"bitmap.bin").read_bytes()
        if hashlib.sha256(raw).hexdigest()!=spec["bitmap_hash"]:raise IOError("incorrect ext4 bitmap table")
        locations=array("I");locations.frombytes(raw)
        hints=TrimHints(locations,spec["group_bytes"],spec["capacity"])
    return spec,store,table,secret,hints

def worker(path):
    def monitor_supervisor():
        # The parent owns the sole writer end. An orphan releases the disk lock.
        if not sys.stdin.buffer.read(1):os._exit(78)
    threading.Thread(target=monitor_supervisor,daemon=True).start()
    spec,store,table,secret,hints=verify(path,planned=True)
    host=Host(store,spec["capacity"],secret,normalize=True,slot_map=table,fanout=True,generation=True,trim_hints=hints)
    logging.info("Storage worker ready for %s",spec["identity"])
    while host.thread.is_alive() and not host.errors:
        host.thread.join(timeout=1)
    raise RuntimeError("Storage service stopped: "+str(host.errors))

def supervise(path):
    spec,_=configuration(path)
    lock_file=path.parent/"supervisor.lock"
    kernel=ctypes.WinDLL("kernel32",use_last_error=True)
    kernel.CreateFileW.argtypes=[wintypes.LPCWSTR,wintypes.DWORD,wintypes.DWORD,ctypes.c_void_p,wintypes.DWORD,wintypes.DWORD,wintypes.HANDLE]
    kernel.CreateFileW.restype=wintypes.HANDLE
    lock=kernel.CreateFileW(str(lock_file),0xc0000000,0,None,4,0x80,None)
    if lock==wintypes.HANDLE(-1).value:raise ctypes.WinError(ctypes.get_last_error())
    try:
        delay=1
        while True:
            started=time.monotonic()
            child=subprocess.Popen([sys.executable,"-I",str(Path(__file__).resolve()),"--worker",str(path)],
                stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,creationflags=subprocess.CREATE_NO_WINDOW)
            logging.info("Started worker %s for %s",child.pid,spec["identity"])
            code=child.wait();child.stdin.close();logging.error("Worker %s exited %s",child.pid,code)
            if time.monotonic()-started>=60:delay=1
            time.sleep(delay);delay=min(delay*2,15)
    finally:kernel.CloseHandle(wintypes.HANDLE(lock))

if __name__=="__main__":
    parser=argparse.ArgumentParser()
    mode=parser.add_mutually_exclusive_group(required=True)
    for name in ("worker","supervise","check"):mode.add_argument("--"+name,type=Path)
    args=parser.parse_args()
    path=(args.worker or args.supervise or args.check).resolve(strict=True)
    role="worker" if args.worker else "supervisor" if args.supervise else "check"
    logging.basicConfig(level=logging.INFO,format="%(asctime)s %(levelname)s %(message)s",handlers=[
        RotatingFileHandler(path.parent/(role+".log"),maxBytes=2<<20,backupCount=2,encoding="utf-8")])
    try:
        if args.check:verify(path);logging.info("Inventory and root identity verified")
        elif args.worker:worker(path)
        else:supervise(path)
    except Exception:
        logging.exception("Storage runtime stopped")
        raise
