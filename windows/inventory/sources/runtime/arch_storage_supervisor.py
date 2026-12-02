"""Run the per-user storage supervisor with Arch's approved low-space emergency stop."""
import json,logging,os,shutil,subprocess,sys,threading,time
from logging.handlers import RotatingFileHandler
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from wsl_block_service import configuration,supervise

def check(available,listing,terminate):
    if available>1<<30:return False
    if "archlinux" not in listing():return False
    terminate()
    return True

def monitor(store):
    def call(*args):
        return subprocess.check_output([str(Path(os.environ["SystemRoot"])/"System32"/"wsl.exe"),*args],
            env=dict(os.environ,WSL_UTF8="1"),creationflags=subprocess.CREATE_NO_WINDOW,timeout=60,stderr=subprocess.STDOUT)
    def running():
        return call("--list","--running","--quiet").decode("utf-8-sig").replace("\x00","").split()
    while True:
        try:
            if check(shutil.disk_usage(store).free,running,lambda:call("--terminate","archlinux")):
                logging.warning("Stopped Arch at the approved 1 GiB free-space floor")
        except Exception:logging.exception("Low-space check failed")
        time.sleep(10)

if __name__=="__main__":
    path=Path(sys.argv[1]).resolve(strict=True)
    settings,store=configuration(path)
    if store!=Path("D:/WSL/Arch-online-storage") or settings["identity"]!=(store/"migration-id").read_text():
        raise ValueError("unexpected production store")
    logging.basicConfig(level=logging.INFO,format="%(asctime)s %(levelname)s %(message)s",handlers=[
        RotatingFileHandler(path.parent/"supervisor.log",maxBytes=2<<20,backupCount=2,encoding="utf-8")])
    threading.Thread(target=monitor,args=(store,),daemon=True).start()
    supervise(path)
