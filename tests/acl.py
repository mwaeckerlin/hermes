"""POSIX ACLs of tests/umask.sh, through the extended attributes of the kernel,
because the sandbox image has no getfacl or setfacl.

  python3 acl.py set <path> <access ACL> [<default ACL>]
  python3 acl.py show <path>

An ACL is written as getfacl writes it in short form, such as
u::rwx,u:33:rwx,g::rwx,g:500:rwx,m::rwx,o::---; show prints the access ACL, and
for a folder its default ACL after a space, or - when it has none.
"""
import os
import struct
import sys

ACCESS = "system.posix_acl_access"
DEFAULT = "system.posix_acl_default"
VERSION = 2
UNDEFINED = 0xFFFFFFFF
TAGS = {("u", False): 0x01, ("u", True): 0x02, ("g", False): 0x04, ("g", True): 0x08, ("m", False): 0x10, ("o", False): 0x20}
NAMES = {tag: name for (name, _), tag in TAGS.items()}


def encode(text):
    entries = []
    for entry in text.split(","):
        kind, qualifier, perm = entry.split(":")
        bits = sum(bit for bit, letter in ((4, "r"), (2, "w"), (1, "x")) if letter in perm)
        tag = TAGS[(kind, qualifier != "")]
        entries.append((tag, int(qualifier) if qualifier else UNDEFINED, bits))
    entries.sort()
    return struct.pack("<I", VERSION) + b"".join(struct.pack("<HHI", tag, bits, qualifier) for tag, qualifier, bits in entries)


def decode(data):
    entries = []
    for offset in range(4, len(data), 8):
        tag, bits, qualifier = struct.unpack_from("<HHI", data, offset)
        perm = "".join(letter if bits & bit else "-" for bit, letter in ((4, "r"), (2, "w"), (1, "x")))
        entries.append(f"{NAMES[tag]}:{'' if qualifier == UNDEFINED else qualifier}:{perm}")
    return ",".join(entries)


def read(path, name):
    try:
        return decode(os.getxattr(path, name, follow_symlinks=False))
    except OSError:
        return "-"


if sys.argv[1] == "set":
    os.setxattr(sys.argv[2], ACCESS, encode(sys.argv[3]), follow_symlinks=False)
    if len(sys.argv) > 4:
        os.setxattr(sys.argv[2], DEFAULT, encode(sys.argv[4]), follow_symlinks=False)
elif sys.argv[1] == "show":
    print(read(sys.argv[2], ACCESS), read(sys.argv[2], DEFAULT))
else:
    sys.exit(f"unknown command {sys.argv[1]}: set or show")
