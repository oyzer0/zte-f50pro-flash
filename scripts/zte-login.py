#!/usr/bin/env python3
"""Log into the ZTE F50 Pro web UI, and optionally reboot it into BootROM range.

Two hard-won details:

1. The password is encoded as SHA256(SHA256(password) + LD) in **uppercase** hex.
   The JS on the device sets `p=1` in its SHA256, so the output is upper case;
   lower case always fails with {"result":3} and looks like a wrong password.

2. The request must carry a browser-like `User-Agent` **and**
   `X-Requested-With: XMLHttpRequest`. Without them the server also answers
   {"result":3}, which sends you chasing a password bug that doesn't exist.

Usage:
    ./zte-login.py [host] <password> [--reboot]

Why `--reboot`: triggering REBOOT_DEVICE while `spd_dump --kick --wait` is
running is the reliable way into BootROM. A physical replug almost always boots
Android and misses the window.
"""
import hashlib
import json
import sys
import time
import urllib.parse
import urllib.request

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")


def H(s):
    return hashlib.sha256(s.encode()).hexdigest().upper()


class Client:
    def __init__(self, host, iface=None):
        self.host = host.rstrip("/")
        self.iface = iface
        self.cookie = ""

    def _open(self, path, data=None):
        url = self.host + path
        body = urllib.parse.urlencode(data).encode() if data else None
        req = urllib.request.Request(url, data=body)
        req.add_header("User-Agent", UA)
        req.add_header("Referer", self.host + "/")
        req.add_header("X-Requested-With", "XMLHttpRequest")
        req.add_header("Accept", "application/json, text/javascript, */*; q=0.01")
        if self.cookie:
            req.add_header("Cookie", self.cookie)
        if body:
            req.add_header("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
        resp = urllib.request.urlopen(req, timeout=15)
        sc = resp.headers.get("Set-Cookie")
        if sc:
            self.cookie = sc.split(";")[0]
        return resp.read().decode("utf8", "replace")

    def get(self, cmds):
        return self._open("/goform/goform_get_cmd_process?isTest=false&cmd="
                          + urllib.parse.quote(cmds) + "&multi_data=1")

    def set(self, **kw):
        return self._open("/goform/goform_set_cmd_process", kw)

    def login(self, password):
        self._open("/")                                  # establish JSESSIONID
        j = json.loads(self.get("LD,wa_inner_version,cr_version"))
        ld = j.get("LD", "")
        enc = H(H(password) + ld)
        r = self.set(isTest="false", goformId="LOGIN", password=enc)
        ok = '"result":0' in r or "success" in r
        print(f"login: {r.strip()}", file=sys.stderr)
        return ok

    def reboot(self):
        r = self.set(isTest="false", goformId="REBOOT_DEVICE")
        print(f"reboot: {r.strip()}", file=sys.stderr)
        return "success" in r


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = [a for a in sys.argv[1:] if a.startswith("--")]

    if not args:
        raise SystemExit(__doc__)

    if len(args) >= 2:
        host, password = args[0], args[1]
        if not host.startswith("http"):
            host = "http://" + host
    else:
        host, password = "http://192.168.0.1", args[0]

    c = Client(host)
    if not c.login(password):
        print("login failed - check password, and that UA/XHR headers were sent",
              file=sys.stderr)
        return 1

    if "--reboot" in flags:
        time.sleep(0.5)
        c.reboot()
    return 0


if __name__ == "__main__":
    sys.exit(main())
