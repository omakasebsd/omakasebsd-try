"""Answers the OpenBSD installer over a serial console on a Unix socket.

Usage: openbsd-install-driver.py SOCKET LOG TARGET_DISK MEDIA_DISK
"""

import re
import socket
import sys
import time

sock_path, log_path, target, media = sys.argv[1:5]
PASSWORD = "omakase"
PROMPT_TIMEOUT = 600

answers = [
    (r"\(I\)nstall, \(U\)pgrade, \(A\)utoinstall or \(S\)hell\? $", "i"),
    (r"Terminal type\? \[.*\] $", ""),
    (r"Choose your keyboard layout.*\] $", ""),
    (r"System hostname\? .*\] $|System hostname\? \(short form, e\.g\. 'foo'\) $", "omakasebsd"),
    (r"Network interface to configure\? .*\[vio0\] $", "vio0"),
    (r"Network interface to configure\? .*\[done\] $", "done"),
    (r"IPv4 address for vio0\? .*\] $", "autoconf"),
    (r"IPv6 address for vio0\? .*\] $", "none"),
    (r"Default IPv4 route\? .*\] $", ""),
    (r"DNS domain name\? .*\] $", ""),
    (r"DNS nameservers\? .*\] $", ""),
    (r"Password for root account\? \(again\) $", PASSWORD),
    (r"Password for root account\? \(will not echo\) $", PASSWORD),
    (r"Start sshd\(8\) by default\? \[yes\] $", "yes"),
    (r"Do you want the X Window System to be started by xenodm\(1\)\? \[no\] $", "no"),
    (r"Do you expect to run the X Window System\? \[.*\] $", "no"),
    (r"Change the default console to .*\? \[.*\] $", "no"),
    (r"Setup a user\? .*\] $", "omakase"),
    (r"Full name for user omakase\? .*\] $", ""),
    (r"Password for user omakase\? \(again\) $", PASSWORD),
    (r"Password for user omakase\? \(will not echo\) $", PASSWORD),
    (r"Allow root ssh login\? .*\] $", "no"),
    (r"What timezone are you in\? .*\] $", "UTC"),
    (r"Which disk is the root disk\? .*\] $", target),
    (r"Encrypt the root disk with a .*\] $", "no"),
    (r"Use \(W\)hole disk MBR, whole disk \(G\)PT.*\] $", "g"),
    (r"Use \(W\)hole disk.*\] $", "w"),
    (r"Use \(A\)uto layout, \(E\)dit auto layout, or create \(C\)ustom layout\? \[a\] $", "a"),
    (r"Which disk do you wish to initialize\? .*\] $", "done"),
    (r"Location of sets\? .*\[done\] $", "done"),
    (r"Location of sets\? .*\] $", "disk"),
    (r"Is the disk partition already mounted\? \[.*\] $", "no"),
    (r"Which disk contains the install media\? .*\] $", media),
    (r"Which %s partition has the install sets\? .*\] $" % media, "a"),
    (r"Pathname to the sets\? .*\] $", ""),
    (r"Set name\(s\)\? \(or 'abort' or 'done'\) \[done\] $", "done"),
    (r"Directory does not contain SHA256\.sig\. Continue without verification\? \[no\] $", "yes"),
    (r"Continue without verification\? \[no\] $", "yes"),
    (r"Time appears wrong\. Set to .*\? \[yes\] $", "yes"),
    (r"Exit to \(S\)hell, \(H\)alt or \(R\)eboot\? \[.*\] $", "s"),
]
compiled = [(re.compile(pattern), answer) for pattern, answer in answers]

sets_selected = False
set_prompt = re.compile(r"Set name\(s\)\? \(or 'abort' or 'done'\) \[done\] $")
shell_prompt = re.compile(r"# $")
root_disk_prompt = re.compile(r"Which disk is the root disk\? .*\] $")
gpt_written = False

finish = [
    "echo 'set tty fb0' > /mnt/etc/boot.conf",
    "cat /mnt/etc/boot.conf",
    "fdisk %s" % target,
    "ls -l /mnt/bsd*",
    "grep -nE '^(console|ttyC0)' /mnt/etc/ttys",
    "sync",
    "umount -a; sync",
    "echo INSTALL-FINISHED",
    "halt -p",
]

s = socket.socket(socket.AF_UNIX)
for _ in range(100):
    try:
        s.connect(sock_path)
        break
    except OSError:
        time.sleep(0.1)
else:
    sys.exit("could not connect to the serial socket")
s.settimeout(1)
log = open(log_path, "a")
buffer = ""
last_progress = time.monotonic()
in_shell = False
pending = list(finish)


def send(text):
    s.sendall((text + "\r").encode())


while True:
    try:
        data = s.recv(65536)
    except socket.timeout:
        data = b""
    except OSError:
        break
    if data:
        text = data.decode("utf-8", "replace")
        log.write(text)
        log.flush()
        buffer = (buffer + text)[-4096:]
        last_progress = time.monotonic()
        if "INSTALL-FINISHED" in buffer and not pending:
            pass
    else:
        if not data and time.monotonic() - last_progress > PROMPT_TIMEOUT:
            sys.stderr.write("timed out waiting for the installer; last output:\n" + buffer[-1500:] + "\n")
            sys.exit(1)
    if in_shell:
        if shell_prompt.search(buffer):
            if not pending:
                continue
            command = pending.pop(0)
            buffer = ""
            time.sleep(0.2)
            send(command)
            if command.startswith("halt"):
                time.sleep(5)
                sys.exit(0)
        continue
    if root_disk_prompt.search(buffer) and not gpt_written:
        gpt_written = True
        buffer = ""
        time.sleep(0.2)
        send("!cd /dev && sh MAKEDEV %s && cd / && fdisk -gy -b 532480 %s" % (target, target))
        continue
    if set_prompt.search(buffer) and not sets_selected:
        sets_selected = True
        buffer = ""
        time.sleep(0.2)
        send("-x* -game*")
        continue
    for pattern, answer in compiled:
        if pattern.search(buffer):
            buffer = ""
            time.sleep(0.2)
            send(answer)
            if answer == "s" and pattern.pattern.startswith("Exit to"):
                in_shell = True
            break
    if data == b"" and not data:
        if "halted" in buffer.lower() or "rebooting" in buffer.lower():
            sys.exit(0)
