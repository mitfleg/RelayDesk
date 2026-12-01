import json
import secrets
import subprocess
import sys

# Arguments are paths to the debug RelayDesk binary and the built local fixture.
app, sshd = sys.argv[1:]
secret = secrets.token_urlsafe(32) + "\n"
with subprocess.Popen([sshd], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as server:
    try:
        server.stdin.write(secret)
        server.stdin.flush()
        endpoint = json.loads(server.stdout.readline())
        subprocess.run([app, "--check-password-fixture", str(endpoint["port"]), endpoint["pin"]],
                       input=secret, text=True, check=True, timeout=18)
        if server.wait(3) != 0:
            raise SystemExit("The SSH fixture did not confirm the test")
    finally:
        if server.poll() is None:
            server.terminate()
