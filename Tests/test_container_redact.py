#!/usr/bin/env python3
"""Clients/harbor-container masks the same forms as the Mac app. Run: python3 Tests/test_container_redact.py"""
import base64, json, os, urllib.parse

path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Clients", "harbor-container")
code = open(path).read().split('\ncommand = (sys.argv')[0]  # everything but the command line at the end
client = {"__name__": "client"}
exec(compile(code, path, "exec"), client)

odd, key = 'p"a/s+s w\\ö&d?', "-----BEGIN DUMMY-----\n" + "QUJD+/x9" * 16 + "\n-----END DUMMY-----\n"
secrets = {"AI-Odd": odd, "AI-Key": key, "AI-A": "abcdef", "AI-B": "defghi"}


def stream(data, size):
    r = client["Redactor"](secrets)
    return b"".join(r.feed(data[i:i + size]) for i in range(0, len(data), size)) + r.feed(b"", at_end=True)


raw = odd.encode()
for form in (odd, base64.b64encode(raw).decode(), base64.urlsafe_b64encode(raw).decode(), raw.hex(), raw.hex().upper(),
             urllib.parse.quote(odd), urllib.parse.quote(odd, safe=""), urllib.parse.quote_plus(odd),
             json.dumps(odd)[1:-1], json.dumps(odd, ensure_ascii=False)[1:-1]):
    for size in (1, 3, 1000):
        assert stream(f"a {form} z\n".encode(), size) == b"a {{AI-Odd}} z\n", (form, size)
for size in (1, 7, 4096):
    assert stream(b"k=" + key.encode(), size) == b"k={{AI-Key}}\n"
    assert stream(b"k=" + key.replace("\n", "\r\n").encode(), size) == b"k={{AI-Key}}\r\n"
    assert len(stream(base64.encodebytes(key.encode()), size)) < 20
    assert stream(b"abcdefghi", size) == b"{{AI-A}}{{AI-B}}"
    assert stream(bytes(range(255, -1, -1)), size) == bytes(range(255, -1, -1))
print("PASS")
