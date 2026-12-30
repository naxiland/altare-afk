#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Altare AFK 多账号挂机 — Windows / 跨平台 tkinter 版。

功能与 macOS 版对齐：
- 账号头像 / 昵称（接口拉不到时用本地缓存兜底）
- 服务器监控：运行中 / 已停止 / 不可达，一键启动、重启
- 掉线自动重启（可选）
"""
import base64
import io
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import tkinter as tk
from tkinter import messagebox, simpledialog, ttk
import urllib.error
import urllib.parse
import urllib.request

try:
    from PIL import Image, ImageTk
    HAS_PIL = True
except Exception:
    HAS_PIL = False

BASE = "https://console.altare.gg"
UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:145.0) Gecko/20100101 Firefox/145.0"
APPDIR = os.path.join(os.getenv("APPDATA", os.path.expanduser("~")), "AltareAFK")
ACCOUNTS_FILE = os.path.join(APPDIR, "accounts.json")
PROFILES_CACHE_FILE = os.path.join(APPDIR, "profiles-cache.json")
SERVERS_CACHE_FILE = os.path.join(APPDIR, "servers-cache.json")
SETTINGS_FILE = os.path.join(APPDIR, "settings.json")
CORE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "core", "extract_accounts.py")
if not os.path.exists(CORE):
    CORE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "extract_accounts.py")

EXTRACT_FLAG = "--altare-extract"
CONSOLE_SNIPPET = ("copy(JSON.stringify({token:localStorage.getItem('manhattan_token'),"
                   "tenantId:localStorage.getItem('altare_selected_tenant_id')}))")


def api(acc, method, path, body=None, raw=False, timeout=20):
    url = (BASE if raw else BASE + "/api/tenants/" + acc["tenantId"] + "/rewards") + path
    data = None
    headers = {"Authorization": "Bearer " + acc["token"], "User-Agent": UA,
               "Accept": "application/json"}
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            payload = r.read().decode("utf-8", "replace")
            return r.status, (json.loads(payload) if payload else {})
    except urllib.error.HTTPError as e:
        try:
            payload = e.read().decode("utf-8", "replace")
            return e.code, (json.loads(payload) if payload else {})
        except Exception:
            return e.code, {}
    except Exception:
        return 0, {}


def discover_tenants(token):
    fake = {"token": token, "tenantId": ""}
    code, data = api(fake, "GET", "/api/tenants", raw=True)
    if code == 200:
        return [i.get("id") for i in data.get("items", []) if i.get("id")]
    return []


def load_accounts():
    try:
        with open(ACCOUNTS_FILE, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return []


def save_accounts(accounts):
    os.makedirs(APPDIR, exist_ok=True)
    with open(ACCOUNTS_FILE, "w", encoding="utf-8") as f:
        json.dump(accounts, f, ensure_ascii=False, indent=2)


def load_profile_cache():
    """读取上次成功获取的账号资料，接口失败时用来兜底显示。"""
    try:
        with open(PROFILES_CACHE_FILE, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_profile_cache(cache):
    os.makedirs(APPDIR, exist_ok=True)
    try:
        with open(PROFILES_CACHE_FILE, "w", encoding="utf-8") as f:
            json.dump(cache, f, ensure_ascii=False, indent=2)
    except Exception:
        pass


def load_servers_cache():
    """读取上次成功获取的服务器列表，接口 403/超时时用来兜底显示。"""
    try:
        with open(SERVERS_CACHE_FILE, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_servers_cache(cache):
    os.makedirs(APPDIR, exist_ok=True)
    try:
        with open(SERVERS_CACHE_FILE, "w", encoding="utf-8") as f:
            json.dump(cache, f, ensure_ascii=False, indent=2)
    except Exception:
        pass


def has_display_data(profile):
    if not isinstance(profile, dict):
        return False
    return any(str(profile.get(k) or "").strip() for k in ("tag", "username", "avatarUrl"))


def load_settings():
    try:
        with open(SETTINGS_FILE, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def save_settings(settings):
    os.makedirs(APPDIR, exist_ok=True)
    try:
        with open(SETTINGS_FILE, "w", encoding="utf-8") as f:
            json.dump(settings, f, ensure_ascii=False, indent=2)
    except Exception:
        pass


# MARK: - 服务器

def fetch_servers(acc):
    """拉取账号下的服务器列表。Altare 列表接口偶尔很慢，给 60 秒。"""
    code, data = api(acc, "GET", "/api/tenants/%s/servers" % acc["tenantId"],
                     raw=True, timeout=60)
    if code == 200:
        return data.get("items", []) or []
    return None


def fetch_server_details(acc, server_id):
    code, data = api(acc, "GET", "/api/tenants/%s/servers/%s/details" % (acc["tenantId"], server_id),
                     raw=True, timeout=45)
    if code != 200:
        return None
    node = data.get("node") or {}
    host = node.get("fqdn") or ""
    port = 0
    ip = data.get("ip") or ""
    if ":" in ip:
        h, p = ip.rsplit(":", 1)
        host = h
        try:
            port = int(p)
        except Exception:
            port = 0
    return {"host": host, "port": port, "node": node.get("name", "")}


def power_server(acc, server_id, signal):
    code, _ = api(acc, "POST", "/api/tenants/%s/servers/%s/power" % (acc["tenantId"], server_id),
                  {"signal": signal}, raw=True, timeout=30)
    return code == 200


def local_ipv4_addresses():
    """枚举本机 IPv4 地址，排除回环和 fake-ip（198.18.0.0/15）段。

    Clash 等代理开启 TUN 时，默认路由指向虚拟网卡，ICMP 回包会被 TUN 吞掉，
    探测结果全是“超时”。把 socket 绑定到物理网卡的真实地址就能绕过。
    """
    result = []
    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            addr = info[4][0]
            if addr.startswith("127."):
                continue
            if addr.startswith("198.18.") or addr.startswith("198.19."):
                continue
            if addr not in result:
                result.append(addr)
    except Exception:
        pass
    return result


def icmp_reachable(host):
    """用系统 ping 做一次 ICMP 可达性判断。发 3 个包，避免单包丢失误判。"""
    try:
        if os.name == "nt":
            cmd = ["ping", "-n", "3", "-w", "1500", host]
            kw = {"creationflags": subprocess.CREATE_NO_WINDOW}
        else:
            cmd = ["ping", "-c", "3", "-W", "2", host]
            kw = {}
        r = subprocess.run(cmd, capture_output=True, timeout=5, **kw)
        return r.returncode == 0
    except Exception:
        return False


def probe_server(host, port, timeout=3):
    """UDP 探测：收到 ICMP 端口不可达 → 已停止；无回包 → 在听（QUIC 不回垃圾包）。"""
    if not host or not port:
        return "unknown"
    try:
        ip = socket.gethostbyname(host)
    except Exception:
        return "unreachable"

    saw_timeout = False
    for bind_ip in (local_ipv4_addresses() or [None]):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(timeout)
        try:
            if bind_ip:
                s.bind((bind_ip, 0))
            s.connect((ip, port))
            s.send(b"\x00" * 48)
            try:
                s.recv(64)
                return "running"
            except socket.timeout:
                saw_timeout = True
                continue
            except ConnectionResetError:
                return "stopped"
            except OSError as e:
                if getattr(e, "errno", None) in (10054, 61):
                    return "stopped"
                continue
        except Exception:
            continue
        finally:
            s.close()
    if saw_timeout:
        # 超时有两种可能：服务端在听（QUIC 不回垃圾包）或整台主机被墙。
        # 用 ICMP 区分：ping 不通 = 主机不可达；ping 通 = 端口在听。
        return "running" if icmp_reachable(host) else "unreachable"
    return "unreachable"


def decode_avatar(uri, size):
    """把 data:image/...;base64 头像解成 PhotoImage；失败或没装 Pillow 返回 None。"""
    if not uri or not HAS_PIL or "," not in uri:
        return None
    try:
        raw = base64.b64decode(uri.split(",", 1)[1])
        img = Image.open(io.BytesIO(raw)).convert("RGB")
        img = img.resize((size, size))
        return ImageTk.PhotoImage(img)
    except Exception:
        return None


RUNTIME_LABEL = {"running": "运行中", "stopped": "已停止", "unreachable": "不可达",
                 "unknown": "未知", "checking": "探测中"}
RUNTIME_COLOR = {"running": "#2e7d32", "stopped": "#ef6c00", "unreachable": "#c62828",
                 "unknown": "#999999", "checking": "#b8860b"}


class App:
    def __init__(self, root):
        self.root = root
        root.title("Altare AFK")
        root.geometry("820x640")
        self.accounts = load_accounts()
        self.profile_cache = load_profile_cache()
        self.servers_cache = load_servers_cache()
        self.settings = load_settings()
        self.monitor_servers = bool(self.settings.get("monitorServers", True))
        self.auto_restart_servers = bool(self.settings.get("autoRestartServers", False))
        self.state = {}
        self.status = {}
        self.profiles = {}
        self.tenants = {}
        self.events = {}
        self.servers = {}          # acc_id -> [server snapshot]
        self.running = True
        self.paused = False
        self._avatar_refs = []
        self._servers_refreshing = False
        self._busy = False

        top = ttk.Frame(root, padding=10)
        top.pack(fill="x")
        ttk.Label(top, text="Altare AFK", font=("Segoe UI", 15, "bold")).pack(side="left")
        self.summary = ttk.Label(top, text="", foreground="#666")
        self.summary.pack(side="left", padx=12)
        ttk.Button(top, text="设置", command=self.open_settings).pack(side="right")
        self.btn_pause = ttk.Button(top, text="暂停", command=self.toggle_pause)
        self.btn_pause.pack(side="right", padx=4)

        bar = ttk.Frame(root, padding=(10, 0))
        bar.pack(fill="x")
        self.btn_scan = ttk.Button(bar, text="扫描浏览器", command=self.scan_browsers)
        self.btn_scan.pack(side="left", padx=2)
        self.btn_paste = ttk.Button(bar, text="粘贴导入", command=self.paste_import)
        self.btn_paste.pack(side="left", padx=2)
        self.btn_add = ttk.Button(bar, text="添加账号", command=self.add_account)
        self.btn_add.pack(side="left", padx=2)
        self.btn_refresh = ttk.Button(bar, text="刷新", command=self.refresh_all)
        self.btn_refresh.pack(side="left", padx=2)
        self._toolbar_buttons = [self.btn_scan, self.btn_paste, self.btn_add, self.btn_refresh]

        self.canvas = tk.Canvas(root, highlightthickness=0)
        scroll = ttk.Scrollbar(root, orient="vertical", command=self.canvas.yview)
        self.frame = ttk.Frame(self.canvas, padding=10)
        self.frame.bind("<Configure>", lambda e: self.canvas.configure(scrollregion=self.canvas.bbox("all")))
        self.canvas.create_window((0, 0), window=self.frame, anchor="nw")
        self.canvas.configure(yscrollcommand=scroll.set)
        self.canvas.pack(side="left", fill="both", expand=True)
        scroll.pack(side="right", fill="y")

        self.render()
        self.tick()
        for acc in self.accounts:
            if acc.get("enabled", True):
                self.start_loop(acc)
        if self.monitor_servers:
            self.start_server_monitor()

    # MARK: - 渲染

    def _set_busy(self, on):
        self._busy = on
        st = "disabled" if on else "normal"
        for b in getattr(self, "_toolbar_buttons", []):
            b.configure(state=st)
        self.summary.configure(text="处理中…" if on else "%d 个账号启用 · 每 30 秒心跳" % sum(1 for a in self.accounts if a.get("enabled", True)))

    def render(self):
        for w in self.frame.winfo_children():
            w.destroy()
        self._avatar_refs = []

        if not self.accounts:
            ttk.Label(self.frame, text="还没有账号。点“扫描浏览器”或“粘贴导入”。").pack(pady=30)
            return

        # 账号卡片
        acc_card = ttk.Frame(self.frame)
        acc_card.pack(fill="x", pady=(0, 8))
        head = ttk.Frame(acc_card)
        head.pack(fill="x", pady=(0, 4))
        ttk.Label(head, text="账号 %d" % len(self.accounts),
                  font=("Segoe UI", 10, "bold")).pack(side="left")

        for acc in self.accounts:
            self._render_account_row(acc_card, acc)

        # 服务器卡片
        if self.monitor_servers:
            srv_card = ttk.Frame(self.frame)
            srv_card.pack(fill="x", pady=(0, 8))
            total = sum(len(v) for v in self.servers.values())
            up = sum(1 for v in self.servers.values() for s in v if s.get("runtime") == "running")
            shead = ttk.Frame(srv_card)
            shead.pack(fill="x", pady=(0, 4))
            ttk.Label(shead, text="服务器 %d/%d" % (up, total),
                      font=("Segoe UI", 10, "bold")).pack(side="left")
            ttk.Button(shead, text="刷新", width=6,
                       command=self.refresh_servers).pack(side="right")

            any_row = False
            for acc in self.accounts:
                snaps = self.servers.get(acc["id"]) or self.servers_cache.get(acc["id"], [])
                for snap in snaps:
                    any_row = True
                    self._render_server_row(srv_card, acc, snap)
            if not any_row:
                ttk.Label(srv_card, text="正在读取服务器…", foreground="#888").pack(pady=10)

    def _render_account_row(self, parent, acc):
        row = ttk.Frame(parent, padding=(6, 5))
        row.pack(fill="x", pady=2)
        state = self.state.get(acc["id"], "待启动")
        color = {"运行中": "#2e7d32", "凭证失效": "#c62828", "重试中": "#ef6c00", "服务忙重试中": "#ef6c00",
                 "今日已满": "#888", "已暂停": "#ef6c00", "启动中": "#ef6c00"}.get(state, "#999")

        p = self.profiles.get(acc["id"]) or self.profile_cache.get(acc["id"], {})
        name = (p.get("tag") or p.get("username") or p.get("email")
                or acc.get("label") or acc["tenantId"][:8])

        # 头像：有图用图，没图用首字母；右下角状态点
        avatar = tk.Canvas(row, width=38, height=38, highlightthickness=0)
        avatar.pack(side="left", padx=(2, 8))
        photo = decode_avatar(p.get("avatarUrl"), 32)
        if photo is not None:
            self._avatar_refs.append(photo)
            avatar.create_image(19, 19, image=photo)
        else:
            avatar.create_oval(3, 3, 35, 35, fill="#3a3f4b", outline="")
            initial = (name[:1] or "?").upper()
            avatar.create_text(19, 19, text=initial, fill="#e6e6e6",
                               font=("Segoe UI", 12, "bold"))
        avatar.create_oval(25, 25, 37, 37, fill=color, outline="#ffffff", width=2)

        info = ttk.Frame(row)
        info.pack(side="left", fill="x", expand=True)
        ttk.Label(info, text=name, font=("Segoe UI", 10, "bold")).pack(anchor="w")
        detail = []
        st = self.status.get(acc["id"], {})
        t = self.tenants.get(acc["id"], {})
        if t:
            detail.append("余额 %.2f bolts" % (t.get("creditsCents", 0) / 100.0))
        afk = st.get("afk", {}) if st else {}
        if afk:
            detail.append("今日 %.2f / %.2f" % (
                afk.get("earnedTodayCents", 0) / 100.0,
                afk.get("dailyCapCents", 0) / 100.0))
        detail.append(state)
        ttk.Label(info, text="   ".join(detail), foreground="#777").pack(anchor="w")

        ttk.Button(row, text="删除", width=5,
                   command=lambda a=acc: self.remove(a)).pack(side="right", padx=(2, 0))
        ttk.Button(row, text="签到", width=5,
                   command=lambda a=acc: self.claim_now(a)).pack(side="right", padx=2)

    def _render_server_row(self, parent, acc, snap):
        runtime = snap.get("runtime", "unknown")
        color = RUNTIME_COLOR.get(runtime, "#999")
        row = ttk.Frame(parent, padding=(6, 5))
        row.pack(fill="x", pady=2)

        badge = tk.Canvas(row, width=38, height=38, highlightthickness=0)
        badge.pack(side="left", padx=(2, 8))
        badge.create_oval(3, 3, 35, 35, fill="#2a2f3a", outline="")
        badge.create_oval(14, 14, 24, 24, fill=color, outline="")

        info = ttk.Frame(row)
        info.pack(side="left", fill="x", expand=True)
        ttk.Label(info, text=snap.get("name") or "未命名",
                  font=("Segoe UI", 10, "bold")).pack(anchor="w")
        parts = []
        if snap.get("node"):
            parts.append(snap["node"])
        if snap.get("host"):
            parts.append("%s:%s" % (snap["host"], snap.get("port", 0)))
        parts.append(RUNTIME_LABEL.get(runtime, runtime))
        ttk.Label(info, text=" · ".join(parts), foreground="#777").pack(anchor="w")

        if runtime == "running":
            ttk.Button(row, text="重启", width=5,
                       command=lambda a=acc, s=snap: self.power_server_action(a, s, "restart")
                       ).pack(side="right", padx=2)
        else:
            ttk.Button(row, text="启动", width=5,
                       command=lambda a=acc, s=snap: self.power_server_action(a, s, "start")
                       ).pack(side="right", padx=2)

    # MARK: - 服务器操作

    def start_server_monitor(self):
        def loop():
            while self.running:
                try:
                    self.refresh_servers_worker()
                except Exception:
                    pass
                time.sleep(60)
        threading.Thread(target=loop, daemon=True).start()

    def refresh_servers(self):
        threading.Thread(target=self._refresh_then_render, daemon=True).start()

    def _refresh_then_render(self):
        self.refresh_servers_worker()
        self.root.after(0, self.render)

    def refresh_servers_worker(self):
        if self._servers_refreshing:
            return
        self._servers_refreshing = True
        try:
            for acc in list(self.accounts):
                items = fetch_servers(acc)
                if items is None:
                    # 接口失败（403 设备验证 / 超时）：保留上次成功的列表
                    if not self.servers.get(acc["id"]) and self.servers_cache.get(acc["id"]):
                        self.servers[acc["id"]] = self.servers_cache[acc["id"]]
                    continue
                snaps = []
                for item in items:
                    snap = {"id": item.get("id"), "name": item.get("name"),
                            "shortId": item.get("shortId")}
                    details = fetch_server_details(acc, item.get("id"))
                    if details:
                        snap.update(details)
                    else:
                        snap.setdefault("host", "")
                        snap.setdefault("port", 0)
                        snap.setdefault("node", "")
                    runtime = probe_server(snap.get("host", ""), snap.get("port", 0))
                    snap["runtime"] = runtime
                    snaps.append(snap)
                    if self.auto_restart_servers and runtime == "stopped":
                        ok = power_server(acc, item.get("id"), "start")
                        if ok:
                            snap["runtime"] = "checking"
                self.servers[acc["id"]] = snaps
                self.servers_cache[acc["id"]] = snaps
                save_servers_cache(self.servers_cache)
        finally:
            self._servers_refreshing = False

    def power_server_action(self, acc, snap, signal):
        def work():
            ok = power_server(acc, snap.get("id"), signal)
            if ok:
                time.sleep(5)
            self.root.after(0, self.refresh_servers)
        threading.Thread(target=work, daemon=True).start()

    # MARK: - 心跳循环

    def tick(self):
        n = sum(1 for a in self.accounts if a.get("enabled", True))
        if not self._busy:
            if self.paused:
                self.summary.config(text="%d 个账号启用 · 已暂停" % n)
            else:
                self.summary.config(text="%d 个账号启用 · 每 30 秒心跳" % n)
        if hasattr(self, "btn_pause"):
            self.btn_pause.configure(text="继续" if self.paused else "暂停")
        self.root.after(1000, self.tick)

    def start_loop(self, acc):
        if acc["id"] in self.events:
            self.events[acc["id"]].set()
        ev = threading.Event()
        self.events[acc["id"]] = ev

        def worker():
            self.state[acc["id"]] = "启动中"
            if len(self.accounts) > 8:
                try:
                    index = next(i for i, a in enumerate(self.accounts)
                                 if a["id"] == acc["id"])
                    time.sleep(index % 30)
                except StopIteration:
                    pass
            if ev.is_set():
                return
            beats = 0
            # 先发一记心跳拿到运行状态，资料随后补齐，避免界面长时间停在“待启动”
            code0, _ = api(acc, "POST", "/afk/heartbeat")
            if code0 == 200:
                self.state[acc["id"]] = "运行中"
                beats = 1
            elif code0 in (400, 404):
                c2, _ = api(acc, "POST", "/afk/start", {})
                if c2 in (200, 409):
                    self.state[acc["id"]] = "运行中"
                    beats = 1
            elif code0 in (401, 403):
                self.state[acc["id"]] = "凭证失效"
            code, data = api(acc, "GET", "/api/user/me", raw=True)
            if code == 200:
                user = data.get("user", {}) or {}
                self.profiles[acc["id"]] = user
                if has_display_data(user):
                    self.profile_cache[acc["id"]] = user
                    save_profile_cache(self.profile_cache)
            elif self.profile_cache.get(acc["id"]):
                self.profiles[acc["id"]] = self.profile_cache[acc["id"]]
            c, d = api(acc, "GET", "/api/tenants", raw=True)
            if c == 200:
                self.tenants[acc["id"]] = next(
                    (i for i in d.get("items", []) if i.get("id") == acc["tenantId"]), {})
            c, d = api(acc, "GET", "")
            if c == 200:
                self.status[acc["id"]] = d
            self.root.after(0, self.render)
            ticks = 0
            busy_wait = 30
            cap_reached = False
            while not ev.is_set():
                acc_now = next((a for a in self.accounts if a["id"] == acc["id"]), acc)
                if self.paused or not acc_now.get("enabled", True):
                    if self.state.get(acc_now["id"]) != "已暂停":
                        self.state[acc_now["id"]] = "已暂停"
                        self.root.after(0, self.render)
                    time.sleep(5)
                    continue
                ticks += 1

                afk = self.status.get(acc_now["id"], {}).get("afk", {})
                cap = afk.get("dailyCapCents", 0)
                earned = afk.get("earnedTodayCents", 0)
                if cap > 0 and earned >= cap:
                    if not cap_reached:
                        cap_reached = True
                        api(acc_now, "POST", "/afk/stop")
                        self.state[acc_now["id"]] = "今日已满"
                    if ticks % 20 == 0:
                        c, d = api(acc_now, "GET", "")
                        if c == 200:
                            self.status[acc_now["id"]] = d
                    time.sleep(30)
                    continue
                if cap_reached:
                    cap_reached = False
                    c, d = api(acc_now, "GET", "")
                    if c == 200:
                        self.status[acc_now["id"]] = d
                    afk = d.get("afk", {})
                    if afk.get("dailyCapCents", 0) > 0 and afk.get("earnedTodayCents", 0) >= afk["dailyCapCents"]:
                        cap_reached = True
                        self.state[acc_now["id"]] = "今日已满"
                        time.sleep(30)
                        continue
                    api(acc_now, "POST", "/afk/start", {})
                    self.state[acc_now["id"]] = "运行中"

                code, _ = api(acc_now, "POST", "/afk/heartbeat")
                wait = 30
                if code == 200:
                    self.state[acc_now["id"]] = "运行中"
                    beats += 1
                    busy_wait = 30
                elif code == 429:
                    wait = busy_wait
                    busy_wait = min(int(busy_wait * 2), 300)
                    self.state[acc_now["id"]] = "服务忙重试中"
                elif code in (400, 404):
                    c2, _ = api(acc_now, "POST", "/afk/start", {})
                    if c2 == 429:
                        wait = busy_wait
                        busy_wait = min(int(busy_wait * 2), 300)
                        self.state[acc_now["id"]] = "服务忙重试中"
                    else:
                        self.state[acc_now["id"]] = "运行中" if c2 in (200, 409) else "启动失败"
                elif code in (401, 403):
                    self.state[acc_now["id"]] = "凭证失效"
                else:
                    self.state[acc_now["id"]] = "重试中"
                self.root.after(0, self.render)
                if beats % 10 == 0 and beats:
                    c, d = api(acc_now, "GET", "")
                    if c == 200:
                        self.status[acc_now["id"]] = d
                if acc_now.get("autoClaimDaily") and beats % 20 == 0 and beats:
                    c, _ = api(acc_now, "POST", "/claim")
                    if c == 200:
                        messagebox.showinfo("Altare AFK", "已自动领取每日奖励")
                time.sleep(wait)

        threading.Thread(target=worker, daemon=True).start()

    # MARK: - 账号管理

    def apply_found(self, found, source):
        added = 0
        for item in found:
            token = item.get("token", "")
            tenant = item.get("tenantId", "")
            if not token:
                continue
            tenants = [tenant] if tenant else discover_tenants(token)
            for t in tenants:
                if any(a["token"] == token and a["tenantId"] == t for a in self.accounts):
                    continue
                acc = {"id": str(time.time_ns()), "label": item.get("label", ""),
                       "token": token, "tenantId": t, "enabled": True, "autoClaimDaily": False}
                self.accounts.append(acc)
                self.start_loop(acc)
                added += 1
        save_accounts(self.accounts)
        self.render()
        messagebox.showinfo("Altare AFK", "从%s导入 %d 个账号" % (source, added))

    def run_extractor(self, args):
        try:
            if getattr(sys, "frozen", False):
                r = subprocess.run([sys.executable, EXTRACT_FLAG] + args,
                                   capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
            else:
                r = subprocess.run([sys.executable, CORE] + args,
                                   capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
            found = json.loads(r.stdout or "[]")
            if r.returncode != 0:
                print("extractor failed:", r.returncode, (r.stderr or "")[:500])
                return []
            return found if isinstance(found, list) else []
        except Exception as e:
            print("extractor error:", e)
            return []

    def scan_browsers(self):
        if self._busy:
            return
        self._set_busy(True)

        def work():
            found = self.run_extractor(["--browsers"])
            self.root.after(0, lambda: self._finish_import(found, "浏览器扫描"))

        threading.Thread(target=work, daemon=True).start()

    def _finish_import(self, found, source):
        try:
            self.apply_found(found, source)
        finally:
            self._set_busy(False)

    def paste_import(self):
        win = tk.Toplevel(self.root)
        win.title("粘贴导入")
        win.geometry("620x400")
        ttk.Label(win, text="粘贴任意包含 Token / Tenant ID 的文本，自动解析：").pack(pady=6)

        def copy_snippet():
            win.clipboard_clear()
            win.clipboard_append(CONSOLE_SNIPPET)
            win.update()
            messagebox.showinfo("Altare AFK", "控制台命令已复制。去浏览器控制台粘贴回车，再把结果粘回来。", parent=win)

        ttk.Button(win, text="复制控制台命令", command=copy_snippet).pack(pady=2)
        text = tk.Text(win, wrap="word")
        text.pack(fill="both", expand=True, padx=10)

        import_btn = ttk.Button(win, text="一键导入")
        import_btn.pack(pady=8)

        def go():
            if self._busy:
                return
            payload = text.get("1.0", "end")
            win.destroy()
            self._set_busy(True)

            def work():
                with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8") as f:
                    f.write(payload)
                    path = f.name
                try:
                    found = self.run_extractor(["--text", path])
                finally:
                    try:
                        os.unlink(path)
                    except OSError:
                        pass
                self.root.after(0, lambda: self._finish_import(found, "粘贴文本"))

            threading.Thread(target=work, daemon=True).start()

        import_btn.configure(command=go)

    def add_account(self):
        if self._busy:
            return
        token = simpledialog.askstring("添加账号", "Token:", parent=self.root)
        if not token:
            return
        tenant = simpledialog.askstring("添加账号", "Tenant ID（可留空自动反查）:", parent=self.root) or ""
        item = {"label": "", "token": token.strip(), "tenantId": tenant.strip()}
        self._set_busy(True)
        # Tenant 为空时 apply_found 会联网反查，放到后台再回界面线程应用
        def work():
            if not item["tenantId"]:
                item["tenantId"] = (discover_tenants(item["token"]) or [""])[0]
            self.root.after(0, lambda: self._finish_import([item], "手动添加"))
        threading.Thread(target=work, daemon=True).start()

    def remove(self, acc):
        if acc in self.accounts:
            self.accounts.remove(acc)
            if acc["id"] in self.events:
                self.events[acc["id"]].set()
        self.profile_cache.pop(acc.get("id"), None)
        self.servers.pop(acc.get("id"), None)
        self.servers_cache.pop(acc.get("id"), None)
        save_servers_cache(self.servers_cache)
        save_accounts(self.accounts)
        save_profile_cache(self.profile_cache)
        self.render()

    def claim_now(self, acc):
        def work():
            api(acc, "POST", "/claim")
            self.root.after(0, self.refresh_all)
        threading.Thread(target=work, daemon=True).start()

    def refresh_all(self):
        if self._busy:
            return
        self._set_busy(True)
        threading.Thread(target=self._refresh_worker, daemon=True).start()

    def _refresh_worker(self):
        for acc in list(self.accounts):
            c, d = api(acc, "GET", "")
            if c == 200:
                self.status[acc["id"]] = d
            c, d = api(acc, "GET", "/api/user/me", raw=True)
            if c == 200:
                user = d.get("user", {}) or {}
                self.profiles[acc["id"]] = user
                if has_display_data(user):
                    self.profile_cache[acc["id"]] = user
                    save_profile_cache(self.profile_cache)
            elif self.profile_cache.get(acc["id"]):
                self.profiles[acc["id"]] = self.profile_cache[acc["id"]]
            c, d = api(acc, "GET", "/api/tenants", raw=True)
            if c == 200:
                self.tenants[acc["id"]] = next(
                    (i for i in d.get("items", []) if i.get("id") == acc["tenantId"]), {})

        def done():
            self.render()
            self._set_busy(False)

        self.root.after(0, done)

    def toggle_pause(self):
        self.paused = not self.paused
        if hasattr(self, "btn_pause"):
            self.btn_pause.configure(text="继续" if self.paused else "暂停")
        self.tick()
        self.render()

    def open_settings(self):
        win = tk.Toplevel(self.root)
        win.title("设置")
        win.geometry("360x220")
        monitor = tk.BooleanVar(value=self.monitor_servers)
        auto = tk.BooleanVar(value=self.auto_restart_servers)

        ttk.Checkbutton(win, text="监控服务器状态", variable=monitor).pack(anchor="w", padx=14, pady=(14, 4))
        ttk.Checkbutton(win, text="掉线自动重启", variable=auto).pack(anchor="w", padx=14, pady=4)

        def save():
            self.monitor_servers = monitor.get()
            self.auto_restart_servers = auto.get()
            self.settings["monitorServers"] = self.monitor_servers
            self.settings["autoRestartServers"] = self.auto_restart_servers
            save_settings(self.settings)
            win.destroy()
            self.render()

        ttk.Button(win, text="保存", command=save).pack(pady=12)


def _run_embedded_extractor(argv):
    import importlib.util
    base = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
    path = os.path.join(base, "core", "extract_accounts.py")
    if not os.path.exists(path):
        path = os.path.join(base, "extract_accounts.py")
    spec = importlib.util.spec_from_file_location("extract_accounts", path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules["extract_accounts"] = mod
    spec.loader.exec_module(mod)
    old = sys.argv
    sys.argv = argv
    try:
        mod.main()
    finally:
        sys.argv = old


if __name__ == "__main__":
    if getattr(sys, "frozen", False) and len(sys.argv) > 1 and sys.argv[1] == EXTRACT_FLAG:
        _run_embedded_extractor([sys.argv[0]] + sys.argv[2:])
    else:
        root = tk.Tk()
        App(root)
        root.mainloop()
