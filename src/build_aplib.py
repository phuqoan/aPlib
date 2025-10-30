import os
import subprocess
import shutil
import sys
import argparse
from pathlib import Path

# ============================================================
# 🧱 Configuration
# ============================================================
ASM_FILES = [
    "APLIB.ASM",
    "SPACK.ASM",
    "SGETSIZE.ASM",
    "SDEPACK.ASM",
    "SCHECK.ASM",
    "DEPACKS.ASM",
    "DEPACKF.ASM",
    "DEPACK.ASM",
    "CRC32.ASM",
]

LIB_NAME = "APLIB.LIB" if os.name == "nt" else "APLIB.a"

# ============================================================
# 🔧 Command-line arguments
# ============================================================
parser = argparse.ArgumentParser(description="Build APLIB library using FASM")
parser.add_argument("--clean", action="store_true", help="Delete all .OBJ and .LIB files, then exit")
parser.add_argument("--verbose", action="store_true", help="Show full assembler and linker output")
args = parser.parse_args()

# ============================================================
# 🔍 Find FASM
# ============================================================
def find_fasm():
    candidates = ["fasm", "fasm.exe"]
    search_paths = os.environ["PATH"].split(os.pathsep)
    search_paths += [
        "C:/fasm",
        "C:/Program Files/FASM",
        "C:/Program Files (x86)/FASM",
    ]

    for p in search_paths:
        for exe in candidates:
            path = Path(p) / exe
            if path.exists():
                return str(path)
    return None


FASM = find_fasm()
if not FASM and not args.clean:
    sys.exit("❌ FASM assembler not found! Please install FASM or add it to PATH.")

# ============================================================
# 🧹 Clean command
# ============================================================
def clean_outputs():
    deleted = 0
    for ext in [".OBJ", ".LIB", ".a"]:
        for f in Path(".").glob(f"*{ext}"):
            try:
                f.unlink()
                deleted += 1
            except Exception:
                pass
    if deleted:
        print(f"🧹 Cleaned {deleted} file(s).")
    else:
        print("🧹 Nothing to clean.")
    sys.exit(0)

if args.clean:
    clean_outputs()

# ============================================================
# 🧹 Remove old LIB
# ============================================================
if os.path.exists(LIB_NAME):
    print(f"🗑️  Removing old {LIB_NAME}")
    os.remove(LIB_NAME)

# ============================================================
# ⚙️ Assemble all .ASM → .OBJ
# ============================================================
objs = []
for asm in ASM_FILES:
    obj = Path(asm).with_suffix(".OBJ")
    print(f"🔧 Assembling {asm} → {obj}")
    try:
        result = subprocess.run(
            [FASM, asm, str(obj)],
            check=True,
            capture_output=not args.verbose,
            text=True,
        )
        if args.verbose and result.stdout:
            print(result.stdout)
        objs.append(str(obj))
    except subprocess.CalledProcessError as e:
        print(f"❌ Assembly failed for {asm}")
        if e.stdout:
            print(e.stdout)
        if e.stderr:
            print(e.stderr)
        sys.exit(1)

# ============================================================
# 📦 Create static library
# ============================================================
if os.name == "nt":
    LIB = shutil.which("lib") or "lib"
    cmd = [LIB, "/OUT:" + LIB_NAME] + objs
else:
    cmd = ["ar", "rcs", LIB_NAME] + objs

print(f"📦 Creating {LIB_NAME}")
try:
    subprocess.run(cmd, check=True, capture_output=not args.verbose, text=True)
    if args.verbose:
        print(" ".join(cmd))
except subprocess.CalledProcessError as e:
    print("❌ Library creation failed!")
    if e.stdout:
        print(e.stdout)
    if e.stderr:
        print(e.stderr)
    sys.exit(1)

# ============================================================
# 🧹 Delete temporary OBJ files
# ============================================================
for obj in objs:
    try:
        os.remove(obj)
    except FileNotFoundError:
        pass

print(f"✅ Build complete! Output: {LIB_NAME}")
