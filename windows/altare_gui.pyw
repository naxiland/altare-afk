#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Altare AFK 多账号挂机 — Windows / 跨平台 tkinter 版。"""
import json
import os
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

BASE = "https://console.altare.gg"
UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:145.0) Gecko/20100101 Firefox/145.0"
APPDIR = os.path.join(os.getenv("APPDATA", os.path.expanduser("~")), "AltareAFK")
ACCOUNTS_FILE = os.path.join(APPDIR, "accounts.json")
CORE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "core", "extract_accounts.py")
if not os.path.exists(CORE):
    CORE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "extract_accounts.py")


def api(acc, method, path, body=None, raw=False):
    url = (BASE if raw else BASE + "/api/tenants/" + acc["tenantId"] + "/rewards") + path
    data = None
    headers = {"Authorization": "Bearer " + acc["token"], "User-Agent": UA,
               "Accept": "application/json"}
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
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


class App:
    def __init__(self, root):
        self.root = root
        root.title("Altare AFK")
        root.geometry("760x520")
        self.accounts = load_accounts()
        self.state = {}
        self.status = {}
        self.profiles = {}
        self.tenants = {}
        self.events = {}
        self.running = True
        self.paused = False

        top = ttk.Frame(root, padding=10)
        top.pack(fill="x")
        ttk.Label(top, text="Altare AFK", font=("Segoe UI", 15, "bold")).pack(side="left")
        self.summary = ttk.Label(top, text="", foreground="#666")
        self.summary.pack(side="left", padx=12)
        ttk.Button(top, text="暂停/继续", command=self.toggle_pause).pack(side="right")

        bar = ttk.Frame(root, padding=(10, 0))
        bar.pack(fill="x")
        ttk.Button(bar, text="扫描浏览器", command=self.scan_browsers).pack(side="left", padx=2)
        ttk.Button(bar, text="粘贴导入", command=self.paste_import).pack(side="left", padx=2)
        ttk.Button(bar, text="添加账号", command=self.add_account).pack(side="left", padx=2)
        ttk.Button(bar, text="刷新", command=self.refresh_all).pack(side="left", padx=2)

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

    def render(self):
        for w in self.frame.winfo_children():
            w.destroy()
        if not self.accounts:
            ttk.Label(self.frame, text="还没有账号。点“扫描浏览器”或“粘贴导入”。").pack(pady=30)
            return
        for acc in self.accounts:
            row = ttk.Frame(self.frame, padding=6, relief="groove")
            row.pack(fill="x", pady=3)
            state = self.state.get(acc["id"], "待启动")
            color = {"运行中": "#2e7d32", "凭证失效": "#c62828", "重试中": "#ef6c00",
                     "今日已满": "#888"}.get(state, "#999")
            dot = tk.Canvas(row, width=14, height=14, highlightthickness=0)
            dot.create_oval(2, 2, 12, 12, fill=color, outline=color)
            dot.pack(side="left", padx=6)
            info = ttk.Frame(row)
            info.pack(side="left", fill="x", expand=True)
            p = self.profiles.get(acc["id"], {})
            name = (p.get("tag") or p.get("username") or p.get("email")
                    or acc.get("label") or acc["tenantId"][:8])
            ttk.Label(info, text=name, font=("Segoe UI", 10, "bold")).pack(anchor="w")
            detail = []
            if p.get("email"):
                detail.append(p["email"])
            if p.get("discordId"):
                detail.append("Discord: " + p["discordId"])
            st = self.status.get(acc["id"], {})
            t = self.tenants.get(acc["id"], {})
            if t:
                detail.append("余额 %.2f bolts" % (t.get("creditsCents", 0) / 100.0))
            if st:
                detail.append("今日 AFK %.2f / 上限 %.2f" % (
                    st.get("afk", {}).get("earnedTodayCents", 0) / 100.0,
                    st.get("afk", {}).get("dailyCapCents", 0) / 100.0))
            detail.append(state)
            ttk.Label(info, text="  |  ".join(detail), foreground="#666").pack(anchor="w")
            ttk.Button(row, text="删除", width=6,
                       command=lambda a=acc: self.remove(a)).pack(side="right", padx=2)

    def tick(self):
        n = sum(1 for a in self.accounts if a.get("enabled", True))
        self.summary.config(text="%d 个账号启用 · 每 30 秒心跳" % n)
        self.root.after(1000, self.tick)

    def start_loop(self, acc):
        if acc["id"] in self.events:
            self.events[acc["id"]].set()
        ev = threading.Event()
        self.events[acc["id"]] = ev

        def worker():
            self.state[acc["id"]] = "待启动"
            # 账号多时错峰启动，避免同一秒发出上百个请求
            if len(self.accounts) > 8:
                try:
                    index = next(i for i, a in enumerate(self.accounts)
                                 if a["id"] == acc["id"])
                    time.sleep(index % 30)
                except StopIteration:
                    pass
            if ev.is_set():
                return
            code, data = api(acc, "GET", "/api/user/me", raw=True)
            if code == 200:
                self.profiles[acc["id"]] = data.get("user", {})
            c, d = api(acc, "GET", "/api/tenants", raw=True)
            if c == 200:
                self.tenants[acc["id"]] = next(
                    (i for i in d.get("items", []) if i.get("id") == acc["tenantId"]), {})
            beats = 0
            ticks = 0
            cap_reached = False
            while not ev.is_set():
                acc_now = next((a for a in self.accounts if a["id"] == acc["id"]), acc)
                if self.paused or not acc_now.get("enabled", True):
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
                if code == 200:
                    self.state[acc_now["id"]] = "运行中"
                    beats += 1
                elif code in (400, 404):
                    c2, _ = api(acc_now, "POST", "/afk/start", {})
                    self.state[acc_now["id"]] = "运行中" if c2 in (200, 409) else "启动失败"
                elif code in (401, 403):
                    self.state[acc_now["id"]] = "凭证失效"
                else:
                    self.state[acc_now["id"]] = "重试中"
                if beats % 10 == 0 and beats:
                    c, d = api(acc_now, "GET", "")
                    if c == 200:
                        self.status[acc_now["id"]] = d
                if acc_now.get("autoClaimDaily") and beats % 20 == 0 and beats:
                    c, _ = api(acc_now, "POST", "/claim")
                    if c == 200:
                        messagebox.showinfo("Altare AFK", "已自动领取每日奖励")
                time.sleep(30)

        threading.Thread(target=worker, daemon=True).start()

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
            r = subprocess.run([sys.executable, CORE] + args, capture_output=True, text=True, timeout=60)
            return json.loads(r.stdout or "[]")
        except Exception:
            return []

    def scan_browsers(self):
        self.apply_found(self.run_extractor(["--browsers"]), "浏览器扫描")

    def paste_import(self):
        win = tk.Toplevel(self.root)
        win.title("粘贴导入")
        win.geometry("620x400")
        ttk.Label(win, text="粘贴任意包含 Token / Tenant ID 的文本，自动解析：").pack(pady=6)
        text = tk.Text(win, wrap="word")
        text.pack(fill="both", expand=True, padx=10)

        def go():
            with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8") as f:
                f.write(text.get("1.0", "end"))
                path = f.name
            found = self.run_extractor(["--text", path])
            os.unlink(path)
            win.destroy()
            self.apply_found(found, "粘贴文本")

        ttk.Button(win, text="一键导入", command=go).pack(pady=8)

    def add_account(self):
        token = simpledialog.askstring("添加账号", "Token:", parent=self.root)
        if not token:
            return
        tenant = simpledialog.askstring("添加账号", "Tenant ID（可留空自动反查）:", parent=self.root) or ""
        self.apply_found([{"label": "", "token": token.strip(), "tenantId": tenant.strip()}], "手动添加")

    def remove(self, acc):
        if acc in self.accounts:
            self.accounts.remove(acc)
            if acc["id"] in self.events:
                self.events[acc["id"]].set()
        save_accounts(self.accounts)
        self.render()

    def refresh_all(self):
        for acc in self.accounts:
            c, d = api(acc, "GET", "")
            if c == 200:
                self.status[acc["id"]] = d
            c, d = api(acc, "GET", "/api/user/me", raw=True)
            if c == 200:
                self.profiles[acc["id"]] = d.get("user", {})
            c, d = api(acc, "GET", "/api/tenants", raw=True)
            if c == 200:
                self.tenants[acc["id"]] = next(
                    (i for i in d.get("items", []) if i.get("id") == acc["tenantId"]), {})
        self.render()

    def toggle_pause(self):
        self.paused = not self.paused
        messagebox.showinfo("Altare AFK", "已暂停" if self.paused else "已继续")


if __name__ == "__main__":
    root = tk.Tk()
    App(root)
    root.mainloop()
