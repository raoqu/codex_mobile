"""Check host identity, release revision, authentication and SSE framing."""
import hashlib
import http.client
import json
import pathlib
import ssl
import sys
import time

directory, address, port, expected = sys.argv[1:]
pair = json.loads((pathlib.Path(directory) / "pair.json").read_text())
for _ in range(12):
    try:
        # Self-signed leaf is matched byte-for-byte before sending credentials.
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        conn = http.client.HTTPSConnection(address, int(port), context=ctx, timeout=4)
        conn.connect()
        if hashlib.sha256(conn.sock.getpeercert(True)).hexdigest() != pair["pin"]:
            raise RuntimeError("unexpected certificate")
        conn.request("GET", "/health")
        response = conn.getresponse()
        if response.status != 200 or response.read().decode() != expected:
            raise RuntimeError("wrong version")
        if conn.sock is None:
            raise RuntimeError("unexpected disconnect")
        conn.request("GET", "/v1/stream", headers={"Authorization": "Bearer " + pair["token"]})
        stream = conn.getresponse()
        if stream.status != 200 or "projects" not in json.loads(stream.readline().decode().removeprefix("data: ")):
            raise RuntimeError("invalid SSE stream")
        conn.close()
        print(f"HTTPS + SSE OK {address}:{port} {expected}")
        break
    except OSError:
        time.sleep(0.5)
else:
    raise SystemExit("主机未就绪")
