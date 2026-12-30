#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Altare AFK 通用凭证提取器。

用法:
  python3 extract_accounts.py                 # 扫描本机所有浏览器
  python3 extract_accounts.py --browsers      # 同上
  python3 extract_accounts.py --text FILE     # 解析粘贴的文本文件
  python3 extract_accounts.py --stdin         # 从 stdin 读取文本解析

输出: JSON 数组 [{"label":..., "token":..., "tenantId":...}, ...]
tenantId 可能为空，App 会用 GET /api/tenants 自动补全。
"""
import argparse
import glob
import hashlib
import json
import os
import platform
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile

SYSTEM = platform.system().lower()   # darwin / windows / linux

TOKEN_RE = re.compile(
    r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-"
    r"[0-9a-fA-F]{12}\.[0-9a-fA-F]{32,64}"
)
UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
TOKEN_KEYS = ("manhattan_token", "altare_session", "access_token", "token", "session")
TENANT_KEYS = ("altare_selected_tenant_id", "tenant_id", "tenantId", "tenantid")

CHROMIUM_BROWSERS = [
    ("Chrome", "Google/Chrome", "Chrome Safe Storage"),
    ("Edge", "Microsoft Edge", "Microsoft Edge Safe Storage"),
    ("Brave", "BraveSoftware/Brave-Browser", "Brave Safe Storage"),
    ("Chromium", "Chromium", "Chromium Safe Storage"),
    ("Opera", "Opera Software/Opera Stable", "Opera Safe Storage"),
    ("Vivaldi", "Vivaldi", "Vivaldi Safe Storage"),
]


def uniq_append(out, seen, label, token, tenant=""):
    token = (token or "").strip()
    tenant = (tenant or "").strip()
    if not token or token in seen:
        return
    seen.add(token)
    out.append({"label": label, "token": token, "tenantId": tenant})


def read_sqlite(path, sql):
    if not os.path.exists(path):
        return []
    fd, tmp = tempfile.mkstemp()
    os.close(fd)
    try:
        shutil.copyfile(path, tmp)
        con = sqlite3.connect(tmp)
        rows = con.execute(sql).fetchall()
        con.close()
        return rows
    except Exception:
        return []
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def as_text(value):
    if isinstance(value, bytes):
        # Safari 存的是 UTF-16LE，含大量 \x00；优先按此解码
        if b"\x00" in value:
            try:
                return value.decode("utf-16-le").strip("\x00")
            except Exception:
                pass
        try:
            return value.decode("utf-8").strip("\x00")
        except Exception:
            return ""
    return (value or "").strip()


# ---------------- Firefox ----------------

def scan_firefox(out, seen):
    if SYSTEM == "darwin":
        roots = [
            os.path.expanduser("~/Library/Application Support/Firefox/Profiles"),
            os.path.expanduser("~/.mozilla/firefox"),
        ]
    elif SYSTEM == "windows":
        roots = [
            os.path.join(os.getenv("APPDATA", ""), "Mozilla", "Firefox", "Profiles"),
            os.path.expanduser("~/.mozilla/firefox"),
        ]
    else:
        roots = [os.path.expanduser("~/.mozilla/firefox")]
    for root in roots:
        for prof in sorted(glob.glob(os.path.join(root, "*"))):
            if not os.path.isdir(prof):
                continue
            pname = os.path.basename(prof).split(".")[-1]
            token = tenant = ""
            for d in glob.glob(os.path.join(prof, "storage", "default", "*altare*")):
                for key, value in read_sqlite(os.path.join(d, "ls", "data.sqlite"),
                                              "SELECT key,value FROM data"):
                    value = as_text(value)
                    low = key.lower()
                    if low == "manhattan_token":
                        token = value
                    elif low == "altare_selected_tenant_id":
                        tenant = value
            if token and tenant:
                uniq_append(out, seen, "Firefox-" + pname, token, tenant)
            # 容器中的会话 cookie
            for host, name, value, oa in read_sqlite(
                    os.path.join(prof, "cookies.sqlite"),
                    "SELECT host,name,value,originAttributes FROM moz_cookies "
                    "WHERE host LIKE '%altare.gg%' AND name='altare_session'"):
                label = "Firefox-" + pname
                if "userContextId=" in (oa or ""):
                    cid = oa.split("userContextId=")[1].split("&")[0]
                    label += "-容器" + cid
                uniq_append(out, seen, label, value, tenant)


# ---------------- Chromium ----------------

def dpapi_decrypt(data):
    """Windows: 用当前用户的 DPAPI 解密 Chrome/Edge cookie。"""
    try:
        import ctypes
        from ctypes import wintypes

        class Blob(ctypes.Structure):
            _fields_ = [("cbData", wintypes.DWORD),
                        ("pbData", ctypes.POINTER(ctypes.c_byte))]

        buf = ctypes.create_string_buffer(data)
        blob_in = Blob(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_byte)))
        blob_out = Blob()
        ok = ctypes.windll.crypt32.CryptUnprotectData(
            ctypes.byref(blob_in), None, None, None, None, 0, ctypes.byref(blob_out))
        if not ok:
            return b""
        raw = ctypes.string_at(blob_out.pbData, blob_out.cbData)
        ctypes.windll.kernel32.LocalFree(blob_out.pbData)
        return raw
    except Exception:
        return b""


def chromium_key(service):
    """macOS: 从钥匙串取 Safe Storage 并派生 AES 密钥。"""
    if SYSTEM != "darwin":
        return None
    try:
        r = subprocess.run(["security", "find-generic-password", "-wa", service],
                           capture_output=True, timeout=10)
        password = r.stdout.strip()
        if not password:
            return None
        return hashlib.pbkdf2_hmac("sha1", password, b"saltysalt", 1003, 16)
    except Exception:
        return None


def decrypt_chromium(value, key):
    if value[:3] in (b"v10", b"v11"):
        enc = value[3:]
    else:
        return ""
    if SYSTEM == "windows":
        plain = dpapi_decrypt(enc)
        return plain.decode("utf-8", "replace") if plain else ""
    if not key:
        return ""
    iv = b" " * 16
    try:
        r = subprocess.run(
            ["openssl", "enc", "-d", "-aes-128-cbc", "-nopad",
             "-K", key.hex(), "-iv", iv.hex()],
            input=enc, capture_output=True, timeout=10)
        plain = r.stdout
        if plain:
            pad = plain[-1]
            if 0 < pad <= 16:
                plain = plain[:-pad]
        # macOS Chrome 在明文前加了 32 字节域名字典摘要
        if len(plain) > 32:
            plain = plain[32:]
        return plain.decode("utf-8", "replace")
    except Exception:
        return ""


def scan_bytes_for_credentials(data, out, seen, label):
    """在二进制/文本里直接找 token 和 tenant（兼容 LevelDB / UTF-16）。"""
    text = data.decode("utf-8", "replace")
    tokens = TOKEN_RE.findall(text)
    tenants = [u for u in UUID_RE.findall(text)
               if not re.search(re.escape(u) + r"\.[0-9a-fA-F]{32,64}", text)]
    try:
        u16 = data.decode("utf-16-le", "replace")
        tokens += TOKEN_RE.findall(u16)
        tenants += [u for u in UUID_RE.findall(u16)
                    if not re.search(re.escape(u) + r"\.[0-9a-fA-F]{32,64}", u16)]
    except Exception:
        pass
    if not tokens:
        return
    tenant = tenants[0] if tenants else ""
    for tok in tokens:
        uniq_append(out, seen, label, tok, tenant)


def scan_chromium(out, seen):
    app_support = os.path.expanduser("~/Library/Application Support")
    local = os.getenv("LOCALAPPDATA", "")
    win_rel = {
        "Chrome": "Google/Chrome/User Data",
        "Edge": "Microsoft/Edge/User Data",
        "Brave": "BraveSoftware/Brave-Browser/User Data",
        "Chromium": "Chromium/User Data",
        "Opera": "Opera Software/Opera Stable",
        "Vivaldi": "Vivaldi/User Data",
    }
    for name, rel, service in CHROMIUM_BROWSERS:
        if SYSTEM == "windows":
            base = os.path.join(local, *win_rel.get(name, rel).split("/"))
        elif SYSTEM == "linux":
            base = os.path.expanduser("~/.config/" + rel)
        else:
            base = os.path.join(app_support, rel)
        if not os.path.isdir(base):
            continue
        key = chromium_key(service)
        try:
            extra_profiles = sorted(
                p for p in os.listdir(base) if p.startswith("Profile"))
        except Exception:
            # macOS TCC 可能拒绝 App 子进程访问 Chrome/Edge 目录
            extra_profiles = []
        for profile in ["Default"] + extra_profiles:
            pdir = os.path.join(base, profile)
            if not os.path.isdir(pdir):
                continue
            label = "%s-%s" % (name, profile)

            # cookies -> token
            tenant_hint = ""
            ls_dir = os.path.join(pdir, "Local Storage", "leveldb")
            if os.path.isdir(ls_dir):
                try:
                    ls_files = os.listdir(ls_dir)
                except Exception:
                    ls_files = []
                for fn in ls_files:
                    fp = os.path.join(ls_dir, fn)
                    if not os.path.isfile(fp):
                        continue
                    try:
                        data = open(fp, "rb").read()
                    except Exception:
                        continue
                    text = data.decode("utf-8", "replace")
                    m = re.search(r"altare_selected_tenant_id.{0,120}?([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})", text)
                    if m:
                        tenant_hint = m.group(1)
                    scan_bytes_for_credentials(data, out, seen, label)

            for host, cname, value in read_sqlite(
                    os.path.join(pdir, "Cookies"),
                    "SELECT host_key,name,encrypted_value FROM cookies "
                    "WHERE name='altare_session' AND host_key LIKE '%altare%'"):
                tok = decrypt_chromium(value, key) if isinstance(value, bytes) else ""
                if tok:
                    uniq_append(out, seen, label, tok, tenant_hint)


# ---------------- Safari ----------------

def scan_safari(out, seen):
    root = None
    if SYSTEM == "darwin":
        root = os.path.expanduser(
            "~/Library/Containers/com.apple.Safari/Data/Library/WebKit/WebsiteData")

    if root and os.path.isdir(root):
        # 新路径: WebsiteData/Default/<hash>/<hash>/LocalStorage/localstorage.sqlite3
        for db in glob.glob(os.path.join(root, "Default", "*", "*", "LocalStorage",
                                         "localstorage.sqlite3")):
            origin_file = os.path.join(os.path.dirname(os.path.dirname(db)), "origin")
            label = "Safari"
            if os.path.exists(origin_file):
                # origin 是 WebKit 的混合编码二进制，直接按字节比对
                try:
                    raw = open(origin_file, "rb").read()
                except Exception:
                    raw = b""
                if b"altare" not in raw:
                    continue
                label = "Safari-console" if b"console.altare.gg" in raw else "Safari-platform"
            token = tenant = ""
            for key, value in read_sqlite(db, "SELECT key,value FROM ItemTable"):
                k = as_text(key).lower()
                v = as_text(value)
                if k == "manhattan_token" and v:
                    token = v
                elif k == "altare_selected_tenant_id" and v:
                    tenant = v
            if token:
                uniq_append(out, seen, label, token, tenant)

    # 旧路径兜底
    for base in [os.path.expanduser("~/Library/Safari/LocalStorage")]:
        for db in glob.glob(os.path.join(base, "*.localstorage")):
            token = tenant = ""
            for key, value in read_sqlite(db, "SELECT key,value FROM ItemTable"):
                k = as_text(key).lower()
                v = as_text(value)
                if k == "manhattan_token":
                    token = v
                elif k == "altare_selected_tenant_id":
                    tenant = v
            if token:
                uniq_append(out, seen, "Safari", token, tenant)


# ---------------- 粘贴文本 ----------------

def scan_text(text, out, seen):
    # 1) 直接正则找 token / tenant
    tokens = TOKEN_RE.findall(text)
    # UUID_RE 会命中 token 前半段，必须排除“后面紧跟 .hex”的那些
    tenants = [u for u in UUID_RE.findall(text)
               if not re.search(re.escape(u) + r"\.[0-9a-fA-F]{32,64}", text)]
    # 显式写出的 tenant 键优先级最高
    explicit_tenant = ""
    for m in re.finditer(r"(?i)(altare_selected_tenant_id|tenant_id|tenantId)\s*[=:]\s*[\"']?([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})", text):
        explicit_tenant = m.group(2)
        break
    tenant = explicit_tenant or (tenants[0] if tenants else "")
    for tok in tokens:
        uniq_append(out, seen, "粘贴", tok, tenant)

    # 2) JSON / 类 JSON
    try:
        obj = json.loads(text)
        _walk_obj(obj, out, seen, "粘贴")
    except Exception:
        pass

    # 3) key=value / key: value / Cookie 串
    for m in re.finditer(r"(?i)(manhattan_token|altare_session|token|tenant_id|tenantId)\s*[=:]\s*[\"']?([^\s;,\"'}\]]+)", text):
        key, value = m.group(1).lower(), m.group(2).strip()
        if key in TENANT_KEYS:
            continue
        if TOKEN_RE.fullmatch(value) or re.fullmatch(r"[A-Za-z0-9._~+/=-]{20,}", value):
            uniq_append(out, seen, "粘贴", value, tenant)


def _walk_obj(obj, out, seen, label):
    if isinstance(obj, dict):
        token = tenant = ""
        for k, v in obj.items():
            kl = str(k).lower()
            if isinstance(v, str):
                if kl in TOKEN_KEYS:
                    token = v
                elif kl in TENANT_KEYS:
                    tenant = v
            elif isinstance(v, (dict, list)):
                _walk_obj(v, out, seen, label)
        if token:
            uniq_append(out, seen, label, token, tenant)
    elif isinstance(obj, list):
        for item in obj:
            _walk_obj(item, out, seen, label)


UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:145.0) "
      "Gecko/20100101 Firefox/145.0")
API_BASE = "https://console.altare.gg"


def resolve_tenants(token):
    """用 token 反查该账号真实可用的 tenant；失败返回空列表"""
    import urllib.request
    import urllib.error
    req = urllib.request.Request(
        API_BASE + "/api/tenants",
        headers={"Authorization": "Bearer " + token, "User-Agent": UA,
                 "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            data = json.load(r)
        return [i["id"] for i in data.get("items", []) if i.get("id")]
    except Exception:
        return []


def validate_and_dedupe(out):
    """用 API 校验每个账号：替换为真实 tenant，丢掉无效项，按 tenant 去重"""
    resolved = []
    seen_tenants = {}
    for item in out:
        token = item["token"]
        tenants = resolve_tenants(token)
        if not tenants:
            continue
        for tenant in tenants:
            if tenant in seen_tenants:
                continue
            seen_tenants[tenant] = token
            resolved.append({"label": item["label"], "token": token,
                             "tenantId": tenant})
    return resolved


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--browsers", action="store_true")
    ap.add_argument("--text", metavar="FILE")
    ap.add_argument("--stdin", action="store_true")
    ap.add_argument("--resolve", action="store_true",
                    help="用 API 校验凭证并把 tenant 校正为真实值（需联网）")
    args = ap.parse_args()

    out, seen = [], set()
    if args.stdin:
        scan_text(sys.stdin.read(), out, seen)
    elif args.text:
        try:
            scan_text(open(args.text, encoding="utf-8", errors="replace").read(), out, seen)
        except Exception:
            pass
    else:
        scan_firefox(out, seen)
        scan_chromium(out, seen)
        scan_safari(out, seen)

    if args.resolve and not (args.text or args.stdin):
        out = validate_and_dedupe(out)

    payload = json.dumps(out, ensure_ascii=False)
    try:
        sys.stdout.buffer.write(payload.encode("utf-8"))
    except Exception:
        print(payload)


if __name__ == "__main__":
    main()
