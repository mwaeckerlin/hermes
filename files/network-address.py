"""Prints the address of this container on the network where a name
resolves: the address the kernel sends from when it reaches that name (what
`ip route get` reports), so a listener bound to it answers on that network
and on no other network of the container. Measured with Compose, where the
name of a container on a network resolves to the container itself on that
network.

Usage: network-address.py <setting> <name>, such as
network-address.py HERMES_API_SERVER_ALIAS hermes-gateway-api

Exit code 1 with a message that names the setting when the name is malformed,
does not resolve, or leads to an address outside the network of the
interface it is sent from."""
import fcntl
import ipaddress
import re
import socket
import struct
import sys
import time

SIOCGIFADDR, SIOCGIFNETMASK = 0x8915, 0x891B

setting, name = sys.argv[1], sys.argv[2]
if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9._-]{0,251}[A-Za-z0-9])?", name):
    sys.exit(f"ERROR: {setting} is '{name}'; it must be a host name the gateway carries on one network alone, such as hermes-gateway-api")
# the name of a running container resolves at once on a compose network; the
# lookup is repeated for at most 60 seconds for a DNS that registers late
for _ in range(60):
    try:
        addresses = sorted({info[4][0] for info in socket.getaddrinfo(name, 9, socket.AF_INET, socket.SOCK_DGRAM)})
        break
    except socket.gaierror as error:
        failure = error
        time.sleep(1)
else:
    sys.exit(f"ERROR: {setting} is '{name}', which does not resolve ({failure}); give the gateway that alias on its network (networks: <network>: aliases)")
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
    # a UDP connect sends nothing, it only chooses the route and its address
    probe.connect((addresses[0], 9))
    local = probe.getsockname()[0]


def interface_network(address):
    """the network of the interface that carries the address"""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as query:
        for _, interface in socket.if_nameindex():
            request = struct.pack("256s", interface.encode()[:15])
            try:
                own = socket.inet_ntoa(fcntl.ioctl(query.fileno(), SIOCGIFADDR, request)[20:24])
                mask = socket.inet_ntoa(fcntl.ioctl(query.fileno(), SIOCGIFNETMASK, request)[20:24])
            except OSError:
                continue
            if own == address:
                return ipaddress.ip_network(f"{own}/{mask}", strict=False)
    return None


network = interface_network(local)
if network is None or ipaddress.ip_address(addresses[0]) not in network or network.prefixlen == 32 or local.startswith("127."):
    sys.exit(f"ERROR: {setting} is '{name}', which resolves to {addresses[0]}; the gateway reaches it from {local} "
             f"on {network or 'no interface'}, which is no network of its own the name stands on; "
             "give the gateway that alias on the network it is meant for")
print(local)
