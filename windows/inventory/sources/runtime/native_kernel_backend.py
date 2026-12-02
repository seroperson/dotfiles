"""Local fixture-only backend. Connects only to an authenticated WSL guest endpoint."""
from collections import OrderedDict
from storage_dirty_map import DirtyMap
import storage_member as members
import ctypes as c,hashlib,hmac,ipaddress,msvcrt,os,secrets,socket,struct,threading,time
from ctypes import wintypes as w
from pathlib import Path
kernel=c.WinDLL("kernel32",use_last_error=True)
kernel.DeviceIoControl.argtypes=[w.HANDLE,w.DWORD,c.c_void_p,w.DWORD,c.c_void_p,w.DWORD,c.POINTER(w.DWORD),c.c_void_p]
member_size=8<<20
def ioctl(f,op,arg):
    n=w.DWORD()
    if not kernel.DeviceIoControl(msvcrt.get_osfhandle(f.fileno()),op,arg,len(arg),None,0,c.byref(n),None):raise c.WinError(c.get_last_error())
def member(store,i):
    if store.name.startswith("kernel-shards-tib-"):return store/f"{i//256:03x}"/f"{i%256:02x}.bin"
    return store/f"volume-{i:04d}.bin"
def create(store,capacity,seed=None):
    if store.parent!=Path("D:/") or not store.name.startswith("kernel-shards-"):raise ValueError("fixture only")
    for i in range(capacity//member_size):
        dest=member(store,i)
        if i%256==0:dest.parent.mkdir(exist_ok=True)
        with dest.open("x+b",buffering=0) as f:
            ioctl(f,0x900c4,b"")
            size=c.c_longlong(member_size)
            handle=w.HANDLE(msvcrt.get_osfhandle(f.fileno()))
            if not kernel.SetFileInformationByHandle(handle,6,c.byref(size),8):raise c.WinError(c.get_last_error())
            if seed:
                part=seed.read(member_size)
                if len(part)!=member_size:raise ValueError("short seed")
                if any(part) and f.write(part)!=len(part):raise IOError("short seed write")
            ioctl(f,0x9c040,struct.pack("<H",0))
            os.fsync(f.fileno())

class Host:
    def __init__(self,store,capacity,secret,normalize=False,slot_map=None,fanout=None,generation=False,trim_hints=None):
        self.trim_hints=trim_hints
        self.generation=generation;self.transport_epoch=0
        self.fanout=store.name.startswith("kernel-shards-tib-") if fanout is None else fanout
        self.slot_map=slot_map
        if slot_map is not None and len(slot_map.entries)*(1<<20)!=capacity:raise ValueError("mapping capacity")
        self.skipped_discard_bytes=0;self.discard_bytes=0;self.write_bytes=0;self.normalize=normalize;self.io_lock=threading.RLock()
        self.done=threading.Event();self.store=store;self.capacity=capacity;self.secret=secret
        self.errors=[];self.sessions=0;self.trims=0;self.conn=None;self.active=None
        kernel.CreateFileW.argtypes=[w.LPCWSTR,w.DWORD,w.DWORD,c.c_void_p,w.DWORD,w.DWORD,w.HANDLE]
        kernel.CreateFileW.restype=w.HANDLE
        self.lock=kernel.CreateFileW(str(store/".writer.lock"),0xc0000000,0,None,4,0x80,None)
        if self.lock==w.HANDLE(-1).value:raise c.WinError(c.get_last_error())
        self.pending=OrderedDict();self.condition=threading.Condition()
        self.member_locks=[threading.Lock() for _ in range(257)]
        self.journal=DirtyMap(store/"maintenance.bits",capacity//member_size) if normalize else None
        if self.journal:
            for idx in self.journal.active():self.pending[idx]=time.monotonic()
        self.maintenance_done=False;self.normalizing=False
        self.maintenance=threading.Thread(target=self.normalize_members,daemon=True)
        if self.normalize:self.maintenance.start()
        if self.generation:self.publish_generation()
        self.thread=threading.Thread(target=self.run,daemon=True);self.thread.start()
    def stop(self):
        self.done.set()
        if self.conn:
            try:self.conn.shutdown(socket.SHUT_RDWR)
            except OSError:pass
        self.thread.join(timeout=8)
        if self.active:self.active.join(timeout=8)
        if self.thread.is_alive() or self.active and self.active.is_alive():raise RuntimeError("host failed to stop")
        with self.condition:
            self.maintenance_done=True;self.condition.notify_all()
        if self.normalize:
            self.maintenance.join(timeout=120)
            if self.maintenance.is_alive():raise RuntimeError("could not drain pending storage maintenance")
        if self.journal:self.journal.close()
        if self.lock:
            kernel.CloseHandle(w.HANDLE(self.lock));self.lock=None
        if self.errors:raise IOError(self.errors)
    def path(self,idx):
        return self.store/f"{idx//256:03x}"/f"{idx%256:02x}.bin" if self.fanout else self.store/f"volume-{idx:04d}.bin"
    def enqueue(self,idx):
        with self.condition:
            self.pending.setdefault(idx,time.monotonic())
            self.condition.notify()
    def normalize_members(self):
        try:
            while True:
                with self.condition:
                    self.condition.wait_for(lambda:self.pending or self.maintenance_done)
                    if not self.pending:return
                    idx,stamp=next(iter(self.pending.items()))
                    wait=2.0-(time.monotonic()-stamp)
                    if wait>0 and not self.maintenance_done:
                        self.condition.wait(wait);continue
                    self.pending.pop(idx);self.normalizing=True
                with self.member_locks[idx%len(self.member_locks)]:
                    members.normalize(self.path(idx),idx,self.store/"member-staging")
                    self.journal.change(idx,False)
                with self.condition:
                    self.normalizing=False;self.condition.notify_all()
        except Exception as exc:self.errors.append(repr(exc));print("maintenance error",repr(exc),flush=True)
    def settle(self,timeout):
        with self.condition:
            if not self.condition.wait_for(lambda:not self.pending and not self.normalizing,timeout):raise TimeoutError("storage maintenance did not settle")
    def publish_generation(self):
        nonce=secrets.token_hex(16)
        signature=hmac.digest(self.secret,("worker "+nonce).encode(),"sha256").hex()
        temp=self.store/"generation.tmp";temp.write_text(nonce+" "+signature);temp.replace(self.store/"worker-generation")
    def run(self):
        notify=kernel.FindFirstChangeNotificationW
        notify.argtypes=[w.LPCWSTR,w.BOOL,w.DWORD];notify.restype=w.HANDLE
        signal=notify(str(self.store),False,1)
        try:
            if signal==w.HANDLE(-1).value:raise c.WinError(c.get_last_error())
            while not self.done.is_set():
                if self.trim_hints:
                    try:self.trim_hints.poll(self.store,self.secret)
                    except (PermissionError,FileNotFoundError):
                        # DrvFS may briefly retain the guest opener of a control file.
                        self.done.wait(.05)
                req=self.store/"request"
                if not req.exists():
                    status=kernel.WaitForSingleObject(w.HANDLE(signal),1000)
                    if status==0:
                        if not kernel.FindNextChangeNotification(w.HANDLE(signal)):raise c.WinError(c.get_last_error())
                    elif status!=258:raise c.WinError(c.get_last_error())
                    continue
                try:
                    with req.open("rb") as f:msg=f.read(257)
                    if len(msg)>256:raise ValueError("request size")
                    endpoint,nonce,signature=msg.decode("ascii").strip().split()
                    signed=(endpoint+" "+nonce).encode()
                    if not hmac.compare_digest(signature,hmac.digest(self.secret,b"guest "+signed,"sha256").hex()):raise ValueError("invalid request signature")
                    host,port=endpoint.rsplit(":",1);ip=ipaddress.ip_address(host)
                    if ip.version!=4 or not ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_unspecified or not 1024<int(port)<=65535:raise ValueError("invalid endpoint")
                except (PermissionError,FileNotFoundError):
                    self.done.wait(.05);continue
                except (ValueError,UnicodeError):
                    try:req.unlink(missing_ok=True)
                    except PermissionError:self.done.wait(.05)
                    continue
                try:req.unlink()
                except (PermissionError,FileNotFoundError):
                    self.done.wait(.05);continue
                conn=None
                for attempt in range(12):
                    try:
                        conn=socket.create_connection((host,int(port)),timeout=.7)
                        break
                    except (TimeoutError,OSError):
                        if attempt==11:break
                        time.sleep(.12)
                if conn is None:continue
                conn.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
                conn.settimeout(5);inp=conn.makefile("rb")
                challenge=secrets.token_bytes(32)
                proof=signed+b" "+challenge.hex().encode()
                try:
                    conn.sendall(challenge+hmac.digest(self.secret,b"host "+proof,"sha256").hex().encode())
                    expected=hmac.digest(self.secret,b"ready "+proof,"sha256").hex().encode()
                    if not hmac.compare_digest(inp.read(64),expected):raise ValueError("invalid peer")
                except (ValueError,OSError):
                    inp.close();conn.close();continue
                self.transport_epoch+=1
                if self.conn:
                    try:self.conn.shutdown(socket.SHUT_RDWR)
                    except OSError:pass
                if self.active:
                    self.active.join(timeout=10)
                    if self.active.is_alive():raise IOError("old transport did not drain")
                self.conn=conn
                self.sessions+=1;print("native kernel connection",self.sessions,flush=True);conn.settimeout(None)
                def work(session,stream,epoch):
                    with session,stream:
                        try:self.serve(stream,session)
                        except (ConnectionError,EOFError,TimeoutError):pass
                        except Exception as exc:self.errors.append(repr(exc))
                        finally:
                            if self.generation and self.transport_epoch==epoch and not self.done.is_set():self.publish_generation()
                self.active=threading.Thread(target=work,args=(conn,inp,self.transport_epoch),daemon=True);self.active.start()
        except Exception as exc:
            if not self.done.is_set():
                import traceback
                self.errors.append(repr(exc));traceback.print_exc()
        finally:
            if signal!=w.HANDLE(-1).value:kernel.FindCloseChangeNotification(w.HANDLE(signal))
    def serve(self,inp,conn):
        trimmed={}
        try:
            while True:
                raw=inp.read(28)
                if not raw:return
                if len(raw)!=28:raise EOFError("partial request")
                magic,flags,op,key,off,n=struct.unpack('>IHHQQI',raw)
                if magic!=0x25609513 or off+n>self.capacity or (op<=1 and n>32<<20):raise ValueError("invalid storage request")
                if op==2:return
                if op not in (0,1,3,4):raise ValueError(op)
                data=inp.read(n) if op==1 else b""
                if op==1 and len(data)!=n:return
                with self.io_lock:
                    reply=bytearray();done=0
                    while done<n:
                        host_off,limit=(self.slot_map.span(off+done,n-done) if self.slot_map is not None else (off+done,n-done))
                        idx,offset=divmod(host_off,member_size);step=min(member_size-offset,limit)
                        if (offset|step)&4095:raise ValueError("unaligned fixture request")
                        mask=((1<<(step//4096))-1)<<(offset//4096)
                        known=trimmed.get(idx,0)
                        if op==4 and known&mask==mask:
                            self.skipped_discard_bytes+=step
                            done+=step
                            continue
                        with self.member_locks[idx%len(self.member_locks)]:
                            path=self.path(idx)
                            if op==0:
                                with path.open("rb",buffering=0) as f:
                                    reply.extend(members.read(f,members.bitmap(f,idx),offset,step))
                                done+=step
                                continue
                            dirty=False
                            with path.open("r+b",buffering=0) as f:
                                bits=members.bitmap(f,idx)
                                if bits is not None:
                                    stored_mask=bits&mask
                                    if op==4 and not stored_mask:
                                        trimmed[idx]=known|mask
                                        self.skipped_discard_bytes+=step
                                        done+=step
                                        continue
                                    # Present logical sectors are contiguous in packed order.
                                    physical=members.HEADER+(bits&((1<<(offset//4096))-1)).bit_count()*4096
                                else:
                                    physical=offset
                                if op==1 and (bits is None or stored_mask==mask):
                                    piece=memoryview(data)[done:done+step]
                                    if self.trim_hints:self.trim_hints.observe(off+done,piece,f,physical)
                                    f.seek(physical)
                                    if f.write(piece)!=step:raise IOError("short write")
                                    os.fsync(f.fileno())
                                elif op==4:
                                    if bits is None:
                                        if not members.has_allocated_range(f,offset,step):
                                            trimmed[idx]=known|mask
                                            self.skipped_discard_bytes+=step
                                            done+=step
                                            continue
                                        dirty=bool((offset|step)%(members.TILE))
                                        end=offset+step
                                    else:
                                        dirty=True
                                        end=physical+stored_mask.bit_count()*4096
                                    if dirty and self.journal:self.journal.change(idx,True)
                                    ioctl(f,0x980c8,struct.pack("<qq",physical,end))
                                    os.fsync(f.fileno())
                            if op==1:
                                if bits is not None and stored_mask!=mask:
                                    # Materialize once. Ordinary writes leave this member raw.
                                    members.expand(path,idx,self.store/"member-staging")
                                    with path.open("r+b",buffering=0) as f:
                                        piece=memoryview(data)[done:done+step]
                                        if self.trim_hints:self.trim_hints.observe(off+done,piece,f,offset)
                                        f.seek(offset)
                                        if f.write(piece)!=step:raise IOError("short write")
                                        os.fsync(f.fileno())
                                self.write_bytes+=step
                            else:
                                self.trims+=1;self.discard_bytes+=step
                        if op==4:trimmed[idx]=known|mask
                        elif op==1 and known:
                            remaining=known&~mask
                            if remaining:trimmed[idx]=remaining
                            else:trimmed.pop(idx,None)
                        if self.normalize and dirty:self.enqueue(idx)
                        done+=step
                conn.sendall(struct.pack('>IIQ',0x67446698,0,key)+reply)
        except (ConnectionResetError,ConnectionAbortedError,BrokenPipeError):pass


