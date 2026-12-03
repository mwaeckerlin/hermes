"""A key pair for one isolation run (tests/run-isolation.sh), made with the
ssh-keygen of the test image, which runs as its unprivileged user hermes: prints
the user id, the public key, a line ====, and the private key."""
import os
import pathlib
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory() as directory:
    key = pathlib.Path(directory) / "k"
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "isolation-test", "-f", str(key)], check=True)
    sys.stdout.write(f"uid {os.getuid()}\n{key.with_name('k.pub').read_text()}====\n{key.read_text()}")
