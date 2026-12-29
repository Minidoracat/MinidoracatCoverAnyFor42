"""本 repo 專屬檢查，scripts/verify_mod.py 第 19 項會呼叫；單獨跑 python scripts/verify_local.py。
窺視動畫是最新：scripts/peek_anim.py --check。手改產物、改了產生器沒重跑、遊戲更新改了原版動畫都會不過；這台沒有遊戲就略過。"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.stdout.reconfigure(encoding="utf-8")
LABEL = "窺視動畫和 scripts/peek_anim.py 產生的一樣"
SRC = os.environ.get("PZ_BOB_ANIMS") or os.path.join(os.environ.get("PZ_PATH", "D:/SteamLibrary/steamapps/common/ProjectZomboid"), "media", "anims_X", "Bob")

if not os.path.exists(os.path.join(SRC, "Bob_Idle.x")):
    print(f"  SKIP  {LABEL} — 找不到遊戲的 Bob_Idle.x")
    sys.exit()
r = subprocess.run(["uv", "run", os.path.join(HERE, "peek_anim.py"), "--check", "--src", SRC], capture_output=True, text=True, encoding="utf-8", errors="replace", env={**os.environ, "PYTHONIOENCODING": "utf-8"})
print(f"  {'FAIL' if r.returncode else 'PASS'}  {LABEL}")
if r.returncode:
    print("        " + (r.stdout + r.stderr).strip().replace("\n", "\n        "))
sys.exit(1 if r.returncode else 0)
